module bootstrap.native_select;
import bootstrap.bindings;
import bootstrap.build_digest;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct SelectBuffer {address data;u64 capacity;};
struct SelectCapacity {
    u64 objects;u64 sections;u64 relocations;u64 symbols;
    u64 imports;u64 exports;u64 code;u64 frames;u64 runtime;
};
struct SelectState {
    SelectView view;
    SelectCapacity capacity;
    BindingForest forest;
    SelectBuffer nodes;
    SelectBuffer pending;
    SelectBuffer locals;
    u64 head;
    u64 tail;
    u64 local_count;
    u64 entry;
    bool runtime_import;
};
struct SelectTarget {u64 object;u64 section;SelectResult result;};
BindingBytes empty() on cpu {return BindingBytes(unsafe_address(0u64),0u64);}
SelectResult result(u64 error,BindingBytes name,BindingBytes owner,u64 entry) on cpu {return SelectResult(error,name,owner,entry,EntryPlan(EntryProduct::None,0,0u64),SelectSlots(address(),0u64));}
SelectResult success(u64 entry) on cpu {return result(0u64,empty(),empty(),entry);}
SelectObject object_at(SelectView view,u64 i) on cpu {return unsafe_position<SelectObject>(unsafe_address(address_bits(view.objects)+i*OBJECT_BYTES));}
void object_put(SelectView view,u64 i,SelectObject row) on cpu {unsafe_position<SelectObject>(unsafe_address(address_bits(view.objects)+i*OBJECT_BYTES))=row;}
address section_address(SelectView view,u64 index) on cpu {
    return unsafe_address(address_bits(view.sections)+index*SECTION_BYTES);
}
SelectSection section_at(SelectView view,u64 i) on cpu {return unsafe_position<SelectSection>(section_address(view,i));}
SelectRelocation relocation_at(SelectView view,u64 i) on cpu {return unsafe_position<SelectRelocation>(unsafe_address(address_bits(view.relocations)+i*RELOCATION_BYTES));}
void relocation_put(SelectView view,u64 i,SelectRelocation row) on cpu {unsafe_position<SelectRelocation>(unsafe_address(address_bits(view.relocations)+i*RELOCATION_BYTES))=row;}
address symbol_address(SelectView view,u64 index) on cpu {
    return unsafe_address(address_bits(view.symbols)+index*SYMBOL_BYTES);
}
SelectSymbol symbol_at(SelectView view,u64 i) on cpu {return unsafe_position<SelectSymbol>(symbol_address(view,i));}
SelectImport import_row(SelectView view,u64 i) on cpu {return unsafe_position<SelectImport>(unsafe_address(address_bits(view.imports)+i*IMPORT_BYTES));}
address export_address(SelectView view,u64 index) on cpu {
    return unsafe_address(address_bits(view.exports)+index*EXPORT_BYTES);
}
address frame_address(SelectView view,u64 index) on cpu {
    return unsafe_address(address_bits(view.frames)+index*FRAME_BYTES);
}
SelectLocal local_at(address rows,u64 index) on cpu {
    return unsafe_position<SelectLocal>(unsafe_address(address_bits(rows)+index*LOCAL_BYTES));
}
void local_put(address rows,u64 index,SelectLocal row) on cpu {
    unsafe_position<SelectLocal>(unsafe_address(address_bits(rows)+index*LOCAL_BYTES))=row;
}
bool reserve(inout address data,inout u64 current,u64 count,u64 stride) on cpu requires nonzero(stride) {
    if(count<=current){return true;}
    u64 capacity=count;
    if(current<=9223372036854775807u64&&current*2u64>count){
        capacity=current*2u64;
    }
    if(capacity>18446744073709551615u64/stride){return false;}
    handle heap=GetProcessHeap();
    address grown=address();
    if(current==0u64){grown=HeapAlloc(heap,0,capacity*stride);}
    else{grown=HeapReAlloc(heap,0,data,capacity*stride);}
    if(address_bits(grown)==0u64){return false;}
    data=grown;
    current=capacity;
    return true;
}
void release(address data) on cpu {
    if(address_bits(data)!=0u64){HeapFree(GetProcessHeap(),0,data);}
}
void release_slots(SelectSlots slots) on cpu {
    u64 index=0u64;
    while(index<slots.count){release(local_at(slots.rows,index).slot.bytes);index+=1u64;}
    release(slots.rows);
}
extern "C" void release_selection(read SelectProduct product) on cpu {
    let view=product.view;
    release(view.objects);
    release(view.sections);
    release(view.relocations);
    release(view.symbols);
    release(view.imports);
    release(view.exports);
    release(view.code);
    release(view.frames);
    release(view.runtime);
    release_slots(product.result.slots);
}

bool append_object(inout SelectState state,address context,SelectHost host) on cpu
    requires nonzero(host.object) requires nonzero(host.rows) {
    let index=state.view.object_count;
    SelectObject row=host.object(context,index);
    row.section_start=state.view.section_count;
    row.symbol_start=state.view.symbol_count;
    if(index!=0u64){
        let last=object_at(state.view,index-1u64);
        row.relocation_start=last.relocation_start+last.relocation_count;
        row.import_start=last.import_start+last.import_count;
        row.export_start=last.export_start+last.export_count;
        row.code_start=last.code_start+last.code_count;
        row.frame_start=last.frame_start+last.frame_count;
    }
    let sections=row.section_start+row.section_count;
    let symbols=row.symbol_start+row.symbol_count;
    if(!reserve(state.view.objects,state.capacity.objects,index+1u64,OBJECT_BYTES)
        ||!reserve(state.view.sections,state.capacity.sections,sections,SECTION_BYTES)
        ||!reserve(state.view.relocations,state.capacity.relocations,row.relocation_start+row.relocation_count,RELOCATION_BYTES)
        ||!reserve(state.view.symbols,state.capacity.symbols,symbols,SYMBOL_BYTES)
        ||!reserve(state.view.imports,state.capacity.imports,row.import_start+row.import_count,IMPORT_BYTES)
        ||!reserve(state.view.exports,state.capacity.exports,row.export_start+row.export_count,EXPORT_BYTES)
        ||!reserve(state.view.code,state.capacity.code,row.code_start+row.code_count,size_of<BindingBytes>())
        ||!reserve(state.view.frames,state.capacity.frames,row.frame_start+row.frame_count,FRAME_BYTES)){return false;}
    object_put(state.view,index,row);
    host.rows(context,index,address_of(row),address_of(state.view));
    state.view.object_count=index+1u64;
    state.view.section_count=sections;
    state.view.symbol_count=symbols;
    return true;
}

bool populate(inout SelectState state,SelectInput input,address context,SelectHost host) on cpu
    requires nonzero(host.object) requires nonzero(host.rows) requires nonzero(host.runtime) {
    if(!reserve(state.view.runtime,state.capacity.runtime,input.runtime,size_of<SelectRuntime>())){return false;}
    u64 index=0u64;
    while(index<input.runtime){
        unsafe_position<SelectRuntime>(unsafe_address(address_bits(state.view.runtime)+index*size_of<SelectRuntime>()))=
            SelectRuntime(host.runtime(context,index),0u64);
        index+=1u64;
    }
    state.view.runtime_count=input.runtime;
    while(state.view.object_count<input.objects){
        if(!append_object(state,context,host)){return false;}
    }
    return true;
}

bool reserve_nodes(inout SelectState state,u64 count) on cpu {
    if(!reserve(state.nodes.data,state.nodes.capacity,count,NODE_BYTES)){return false;}
    state.forest.nodes=state.nodes.data;
    return true;
}
bool grow(inout SelectState state) on cpu {
    return reserve_nodes(state,state.view.symbol_count+state.local_count)
        &&reserve(state.pending.data,state.pending.capacity,state.view.section_count,8u64);
}
bool register_slot(inout SelectState state,BindingBytes dll,BindingBytes name) on cpu {
    u64 index=state.local_count;
    if(!reserve(state.locals.data,state.locals.capacity,index+1u64,LOCAL_BYTES)
        ||!reserve_nodes(state,state.view.symbol_count+index+1u64)){return false;}
    u64 length=import_name_size(dll,name);
    address bytes=HeapAlloc(GetProcessHeap(),0,length);
    if(address_bits(bytes)==0u64){return false;}
    import_name(dll,name,bytes);
    BindingBytes symbol=BindingBytes(bytes,length);
    local_put(state.locals.data,index,SelectLocal(symbol,name));
    state.local_count+=1u64;
    BindingInsert item=insert_binding(state.forest,state.forest.imports,BindingKey(symbol,empty()),index+1u64,false);
    state.forest.imports=item.root;
    return true;
}
u64 index_at(address data,u64 i) on cpu {return unsafe_position<u64>(unsafe_address(address_bits(data)+i*8u64));}
void index_put(address data,u64 i,u64 value) on cpu {unsafe_position<u64>(unsafe_address(address_bits(data)+i*8u64))=value;}
BindingBytes name_at(address data,u64 i) on cpu {return unsafe_position<BindingBytes>(unsafe_address(address_bits(data)+i*16u64));}
address root_address(address roots, u64 index) on cpu {
    return unsafe_address(address_bits(roots) + index * size_of<SelectRoot>());
}
SelectRoot root_at(SelectParams params,u64 i) on cpu {return unsafe_position<SelectRoot>(root_address(params.roots,i));}

extern "C" RootBinding bind_root_contracts(address names,u64 count,address context,
    cfn<BindingBytes,address,BindingBytes> lookup) on cpu requires nonzero(lookup) {
    SelectBuffer roots=SelectBuffer(address(),0u64);
    if(!reserve(roots.data,roots.capacity,count,size_of<SelectRoot>())){abort();}
    u64 index=0u64;
    while(index<count) {
        let name=name_at(names,index);
        let contract=lookup(context,name);
        if(contract.bytes==address()){
            release(roots.data);
            return RootBinding(SelectRoots(address(),0u64),name);
        }
        unsafe_position<SelectRoot>(root_address(roots.data,index))=SelectRoot(name,contract);
        index+=1u64;
    }
    return RootBinding(SelectRoots(roots.data,count),empty());
}

extern "C" void release_root_contracts(address rows) on cpu {
    release(rows);
}
u8 byte_at(BindingBytes name,u64 i) on cpu {return unsafe_position<u8>(unsafe_address(address_bits(name.bytes)+i));}
bool equal(BindingBytes a,BindingBytes b) on cpu {return bytes_compare(a,b)==0;}
u64 ordered(u64 i,u64 entry) on cpu {if(i==0u64){return entry;}if(i==entry){return 0u64;}return i;}
bool suffixed(BindingBytes name,BindingBytes prefix,u64 low,u64 high,u64 length) on cpu {
    if(name.length!=prefix.length+length){return false;}
    u64 i=0u64;while(i<prefix.length){if(byte_at(name,i)!=byte_at(prefix,i)){return false;}i+=1u64;}
    i=0u64;while(i<length){u64 value=low;u64 shift=i*8u64;if(i>=8u64){value=high;shift=(i-8u64)*8u64;}
        if(byte_at(name,prefix.length+i)!=u8(value>>shift)){return false;}i+=1u64;}return true;
}
bool select_runtime(SelectView view,BindingBytes name,bool collect) on cpu {
    u64 i=0u64;
    while(i<view.runtime_count){
        address at=unsafe_address(address_bits(view.runtime)+i*size_of<SelectRuntime>());
        SelectRuntime symbol=unsafe_position<SelectRuntime>(at);
        if(equal(name,symbol.name)){
            if(collect&&symbol.used==0u64){
                symbol.used=1u64;
                unsafe_position<SelectRuntime>(at)=symbol;
            }
            return true;
        }
        i+=1u64;
    }
    return false;
}
bool match_export(SelectView view,SelectObject object,BindingBytes name,bool retain) on cpu {
    u64 index=object.export_start;
    while(index<object.export_start+object.export_count){
        address at=export_address(view,index);
        SelectExport row=unsafe_position<SelectExport>(at);
        if(equal(row.name,name)){
            if(retain&&row.keep==0u64){unsafe_position<SelectExport>(at).keep=1u64;}
            return true;
        }
        index+=1u64;
    }
    return false;
}
SelectResult define(inout SelectState state,u64 object_index) on cpu {
    SelectObject object=object_at(state.view,object_index);u64 i=object.symbol_start;
    while(i<object.symbol_start+object.symbol_count){SelectSymbol symbol=symbol_at(state.view,i);BindingKey key=BindingKey(symbol.name,empty());
        BindingInsert insertion=insert_binding(state.forest,state.forest.names,key,i+1u64,false);
        if(!insertion.inserted){return result(2u64,symbol.name,empty(),state.entry);}
        state.forest.names=insertion.root;i+=1u64;}
    return success(state.entry);
}
void enqueue(inout SelectState state,u64 section_index) on cpu {
    address at=section_address(state.view,section_index);
    if(unsafe_position<SelectSection>(at).live==0u64){
        unsafe_position<SelectSection>(at).live=1u64;
        index_put(state.pending.data,state.tail,section_index);
        state.tail+=1u64;
    }
}
void include(inout SelectState state,u64 object_index,u64 section) on cpu {
    SelectObject object=object_at(state.view,object_index);
    if(object.selected==0u64){object.selected=1u64;object_put(state.view,object_index,object);u64 i=object.section_start;
        while(i<object.section_start+object.section_count){if((section_at(state.view,i).flags&4096u64)==0u64){enqueue(state,i);}i+=1u64;}}
    enqueue(state,object.section_start+section);
}
bool is_digest_reference(BindingBytes value) on cpu {
    if(value.length!=40u64){return false;}
    u64 i=0u64;
    while(i<8u64){
        if(byte_at(value,i)!=u8(255)){return false;}
        i+=1u64;
    }
    return true;
}
bool digest_matches(BindingBytes contract,BindingBytes reference) on cpu {
    array<u8,32> digest=array<u8,32>(u8(0));
    sha256(contract.bytes,contract.length,address_of(digest[0]));
    return equal(BindingBytes(address_of(digest[0]),32u64),
        BindingBytes(unsafe_address(address_bits(reference.bytes)+8u64),32u64));
}
bool contract_matches(BindingBytes actual,BindingBytes expected) on cpu {
    bool actual_digest=is_digest_reference(actual);
    bool expected_digest=is_digest_reference(expected);
    if(actual_digest==expected_digest){return equal(actual,expected);}
    if(expected_digest){return actual.length!=0u64&&digest_matches(actual,expected);}
    return expected.length!=0u64&&digest_matches(expected,actual);
}
SelectTarget resolve(inout SelectState state,u64 definition,BindingBytes name,BindingBytes contract,address context,SelectHost host) on cpu
    requires nonzero(host.object) requires nonzero(host.rows) requires nonzero(host.extract) {
    u64 at=definition;
    if(at==0u64){
        u64 library=0u64;u64 object_index=0u64;bool found=false;
        while(library<state.view.library_count){
            SelectAppend appended=host.extract(context,library,name);
            if(appended==SelectAppend::Failed){return SelectTarget(0u64,0u64,result(7u64,name,empty(),state.entry));}
            if(appended==SelectAppend::Appended){
                if(!append_object(state,context,host)||!grow(state)){return SelectTarget(0u64,0u64,result(9u64,empty(),empty(),state.entry));}
                object_index=state.view.object_count-1u64;
                found=true;
                break;
            }
            library+=1u64;
        }
        if(!found){return SelectTarget(0u64,0u64,result(3u64,name,empty(),state.entry));}
        SelectResult defined=define(state,object_index);if(defined.error!=0u64){return SelectTarget(0u64,0u64,defined);}
        at=find(state.forest,state.forest.names,BindingKey(name,empty()));
        if(at==0u64){return SelectTarget(0u64,0u64,result(5u64,name,object_at(state.view,object_index).name,state.entry));}
    }
    SelectSymbol symbol=symbol_at(state.view,node_at(state.forest,at).value-1u64);
    if(!contract_matches(symbol.contract,contract)){return SelectTarget(0u64,0u64,result(4u64,name,empty(),state.entry));}
    return SelectTarget(symbol.owner,symbol.section,success(state.entry));
}
bool defer_unbound(read SelectState state,BindingBytes name,bool runtime) on cpu {
    if(find(state.forest,state.forest.imports,BindingKey(name,empty()))!=0u64||runtime){return true;}
    u64 i=0u64;while(i<state.view.object_count){SelectObject object=object_at(state.view,i);
        if(object.has_resources!=0u64&&(suffixed(name,object.prefix,7017276058679997535u64,25971u64,10u64)||suffixed(name,object.prefix,7881706611452047455u64,435727458911u64,13u64))){return true;}i+=1u64;}return false;
}
SelectImport required_import(SelectView view,SelectObject object,BindingBytes name) on cpu {
    u64 begin=object.import_start;u64 end=begin+object.import_count;while(begin<end){u64 middle=begin+(end-begin)/2u64;
        SelectImport row=import_row(view,middle);i32 order=bytes_compare(row.name,name);if(order==0){return row;}if(order<0){begin=middle+1u64;}else{end=middle;}}
    return SelectImport(empty(),empty());
}
bool includes_native_runtime(SelectView view,u64 entry,bool runtime_import) on cpu {
    if(runtime_import||object_at(view,entry).kind==2u64){return true;}
    u64 at=0u64;
    while(at<view.object_count){
        let object=object_at(view,at);
        if(object.selected!=0u64&&object.archive!=0u64&&object.has_resources!=0u64){return true;}
        at+=1u64;
    }
    return false;
}

EntryPlan finish(SelectView view,bool native_mode,u64 entry,bool runtime_import) on cpu {
    let keep_native_modules=!native_mode&&includes_native_runtime(view,entry,runtime_import);
    bool retained_archive=false;
    bool uses_runtime=runtime_import;
    u64 stack_bytes=0u64;
    u64 o=0u64;while(o<view.object_count){SelectObject object=object_at(view,o);
        if(object.selected!=0u64){
            u64 mapping=0u64;u64 i=object.section_start;
            while(i<object.section_start+object.section_count){
                address at=section_address(view,i);
                // The native linker consumes the selected module as one COFF member.
                if(keep_native_modules&&object.kind==0u64&&object.archive==0u64&&object.borrowed==0u64){
                    unsafe_position<SelectSection>(at).live=1u64;
                }
                if(unsafe_position<SelectSection>(at).live!=0u64){
                    unsafe_position<SelectSection>(at).mapping=mapping;
                    mapping+=1u64;
                }
                i+=1u64;
            }
            object.keep_archive=object.archive;if(native_mode||object.borrowed!=0u64){object.keep_archive=0u64;}
            if(object.kind==0u64&&object.keep_archive!=0u64){
                bool used=false;
                i=object.export_start;
                while(i<object.export_start+object.export_count){
                    address at=export_address(view,i);
                    SelectExport row=unsafe_position<SelectExport>(at);
                    if(row.keep!=0u64){used=true;}
                    else if(object.has_resources!=0u64&&suffixed(row.name,object.prefix,7165919078637728351u64,29541u64,10u64)){
                        unsafe_position<SelectExport>(at).keep=1u64;
                    }
                    i+=1u64;
                }
                if(!used){object.keep_archive=0u64;}
            }
            retained_archive=retained_archive||object.keep_archive!=0u64;
            uses_runtime=uses_runtime||(object.keep_archive!=0u64&&object.has_resources!=0u64);
            if(object.kind!=2u64&&object.stack_bytes>stack_bytes){stack_bytes=object.stack_bytes;}
            i=object.section_start;while(i<object.section_start+object.section_count){SelectSection section=section_at(view,i);if(section.live!=0u64){
                u64 r=section.relocation_start;while(r<section.relocation_start+section.relocation_count){SelectRelocation row=relocation_at(view,r);
                    if(row.kind==0u64){row.section=section_at(view,object.section_start+row.section).mapping;relocation_put(view,r,row);}r+=1u64;}}
                i+=1u64;
            }
            i=object.symbol_start;
            while(i<object.symbol_start+object.symbol_count){
                address at=symbol_address(view,i);
                u64 input_section=unsafe_position<SelectSymbol>(at).section;
                SelectSection section=section_at(view,object.section_start+input_section);
                if(section.live!=0u64){
                    unsafe_position<SelectSymbol>(at).section=section.mapping;
                    unsafe_position<SelectSymbol>(at).keep=1u64;
                }
                i+=1u64;
            }
            if(object.borrowed==0u64){
                i=object.frame_start;
                while(i<object.frame_start+object.frame_count){
                    address at=frame_address(view,i);
                    SelectFrame frame=unsafe_position<SelectFrame>(at);
                    if(frame.present==0u64){
                        if(object.keep_archive!=0u64){unsafe_position<SelectFrame>(at).keep=1u64;}
                    }else{
                        SelectSection section=section_at(view,object.section_start+frame.section);
                        if(section.live!=0u64){
                            unsafe_position<SelectFrame>(at).mapping=section.mapping;
                            unsafe_position<SelectFrame>(at).keep=1u64;
                        }
                    }
                    i+=1u64;
                }
            }
            object_put(view,o,object);
        }o+=1u64;
    }
    if(native_mode){return EntryPlan(EntryProduct::None,0,0u64);}
    if(object_at(view,entry).kind==2u64){
        if(retained_archive){return EntryPlan(EntryProduct::Dll,1,0u64);}
        return EntryPlan(EntryProduct::DllWithoutArchive,1,0u64);
    }
    u64 stack=u64(u32(stack_bytes))+1048576u64;
    u64 reserve=((stack+65535u64)/65536u64)*65536u64;
    u32 runtime=uses_runtime ? 1 : 0;
    if(retained_archive){return EntryPlan(EntryProduct::HostApplication,runtime,reserve);}
    return EntryPlan(EntryProduct::Pe,runtime,reserve);
}
SelectResult select(inout SelectState state,SelectParams params,address context,SelectHost host) on cpu
    requires nonzero(host.object) requires nonzero(host.rows) requires nonzero(host.extract)
    requires nonzero(host.archive) requires nonzero(host.resources) {
    if(params.native_mode==0u64){u64 count=0u64;u64 i=0u64;while(i<state.view.object_count){if(object_at(state.view,i).kind!=0u64){state.entry=i;count+=1u64;}i+=1u64;}
        if(count!=1u64){return result(1u64,empty(),empty(),0u64);}}
    u64 o=0u64;while(o<state.view.object_count){SelectResult defined=define(state,ordered(o,state.entry));if(defined.error!=0u64){return defined;}o+=1u64;}
    if(params.native_mode==0u64){SelectObject entry=object_at(state.view,state.entry);
        if(entry.kind==2u64){entry.selected=1u64;object_put(state.view,state.entry,entry);u64 i=entry.section_start;while(i<entry.section_start+entry.section_count){enqueue(state,i);i+=1u64;}}
        else{include(state,state.entry,0u64);}
    }else{
        u64 i=0u64;
        while(i<params.root_count){
            SelectRoot root=root_at(params,i);
            u64 definition=find(state.forest,state.forest.names,BindingKey(root.name,empty()));
            SelectTarget target=resolve(state,definition,root.name,root.contract,context,host);
            if(target.result.error!=0u64){return target.result;}
            include(state,target.object,target.section);
            i+=1u64;
        }
    }
    bool bind=params.native_mode!=0u64;
    bool has_active_resources=false;
    while(true){
        while(state.head<state.tail){u64 section_index=index_at(state.pending.data,state.head);state.head+=1u64;SelectSection section=section_at(state.view,section_index);u64 object_index=section.owner;SelectObject object=object_at(state.view,object_index);
            u64 a=0u64;
            while(a<section.associated_count){
                include(state,object_index,index_at(section.associated,a));
                a+=1u64;
            }
            bool retain_exports=params.native_mode==0u64&&object.kind==0u64&&object.borrowed==0u64;
            u64 r=section.relocation_start;
            while(r<section.relocation_start+section.relocation_count){
                SelectRelocation relocation=relocation_at(state.view,r);
                bool runtime_import=relocation.kind==2u64&&equal(relocation.dll,params.runtime_library);
                state.runtime_import=state.runtime_import||runtime_import;
                if(runtime_import&&object.archive!=0u64&&match_export(state.view,object,relocation.name,retain_exports)){
                    u64 c=object.code_start;while(c<object.code_start+object.code_count){BindingBytes name=name_at(state.view.code,c);u64 at=find(state.forest,state.forest.names,BindingKey(name,empty()));
                        if(at==0u64){return result(6u64,name,empty(),state.entry);}SelectSymbol symbol=symbol_at(state.view,node_at(state.forest,at).value-1u64);
                        if(symbol.owner!=object_index){return result(6u64,name,empty(),state.entry);}include(state,object_index,symbol.section);c+=1u64;}
                    if(params.native_mode!=0u64){
                        if(object.active_archive==0u64){
                            u64 library_count=host.archive(context,object_index);
                            if(library_count==0u64){return result(7u64,empty(),empty(),state.entry);}
                            state.view.library_count=library_count;
                            object.active_archive=1u64;
                            object_put(state.view,object_index,object);
                            has_active_resources=has_active_resources||object.has_resources!=0u64;
                        }
                        u64 definition=find(state.forest,state.forest.names,BindingKey(relocation.name,empty()));
                        SelectTarget target=resolve(state,definition,relocation.name,empty(),context,host);if(target.result.error!=0u64){return target.result;}include(state,target.object,target.section);
                        // All local slots use the same runtime DLL prefix, so name and slot order agree.
                        u64 local=state.forest.imports;u64 found=0u64;
                        while(local!=0u64){BindingNode node=node_at(state.forest,local);SelectLocal row=local_at(state.locals.data,node.value-1u64);i32 order=bytes_compare(relocation.name,row.name);if(order==0){found=local;break;}if(order<0){local=node.left;}else{local=node.right;}}
                        u64 index=state.local_count;
                        if(found==0u64){
                            if(!register_slot(state,params.runtime_library,relocation.name)){
                                return result(9u64,empty(),empty(),state.entry);
                            }
                        }else{index=node_at(state.forest,found).value-1u64;}
                        relocation.rewrite=index+1u64;relocation_put(state.view,r,relocation);
                    }
                }
                if(relocation.kind==0u64){include(state,object_index,relocation.section);}
                else if(relocation.kind==1u64){
                    bool runtime=params.native_mode!=0u64&&select_runtime(state.view,relocation.name,bind);
                    u64 definition=find(state.forest,state.forest.names,BindingKey(relocation.name,empty()));
                    if(definition!=0u64||params.native_mode==0u64||!defer_unbound(state,relocation.name,runtime)){
                        SelectImport imported=required_import(state.view,object,relocation.name);
                        if(imported.name.length==0u64){return result(8u64,relocation.name,object.name,state.entry);}
                        SelectTarget target=resolve(state,definition,relocation.name,imported.contract,context,host);
                        if(target.result.error!=0u64){return target.result;}
                        include(state,target.object,target.section);
                    }
                }
                r+=1u64;
            }
        }
        if(!bind||!has_active_resources){break;}bind=false;
        SelectResource request=SelectResource(state.view.runtime,state.view.runtime_count,state.locals.data,state.local_count,params.types,params.programs);
        SelectAppend appended=host.resources(context,address_of(state.view),request);
        if(appended==SelectAppend::Failed){return result(7u64,empty(),empty(),state.entry);}
        if(appended==SelectAppend::Appended){
            if(!append_object(state,context,host)||!grow(state)){return result(9u64,empty(),empty(),state.entry);}
            u64 index=state.view.object_count-1u64;
            SelectResult defined=define(state,index);
            if(defined.error!=0u64){return defined;}
            SelectObject object=object_at(state.view,index);
            object.selected=1u64;
            object_put(state.view,index,object);
            u64 s=object.section_start;
            while(s<object.section_start+object.section_count){enqueue(state,s);s+=1u64;}
        }
    }
    EntryPlan plan=finish(state.view,params.native_mode!=0u64,state.entry,state.runtime_import);
    return SelectResult(0u64,empty(),empty(),state.entry,plan,SelectSlots(state.locals.data,state.local_count));
}
extern "C" SelectProduct choose(SelectInput input,SelectParams params,address context,SelectHost host) on cpu
    requires nonzero(host.object) requires nonzero(host.rows) requires nonzero(host.runtime)
    requires nonzero(host.extract) requires nonzero(host.archive) requires nonzero(host.resources) {
    SelectBuffer available=SelectBuffer(address(),0u64);
    SelectCapacity capacity=SelectCapacity(0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64);
    SelectView view=SelectView(address(),0u64,address(),0u64,address(),address(),0u64,
        address(),address(),address(),address(),address(),0u64,input.libraries);
    SelectState state=SelectState(view,capacity,BindingForest(address(),0u64,0u64,0u64),available,available,available,
        0u64,0u64,0u64,0u64,false);
    SelectResult output=result(9u64,empty(),empty(),0u64);
    if(populate(state,input,context,host)&&grow(state)){
        output=select(state,params,context,host);
    }
    release(state.nodes.data);
    release(state.pending.data);
    if(output.error!=0u64){
        release_slots(SelectSlots(state.locals.data,state.local_count));
    }else if(params.native_mode==0u64){
        let first=object_at(state.view,0u64);
        let entry=object_at(state.view,output.entry);
        object_put(state.view,0u64,entry);
        object_put(state.view,output.entry,first);
    }
    return SelectProduct(output,state.view);
}
