module bootstrap.combine;
import blink.windows.memory;
import bootstrap.native_select_types;
import bootstrap.coff_write;
import bootstrap.coff_format;
import bootstrap.coff;
import bootstrap.bindings;
import bootstrap.host_file;



struct CombineInput {
    address objects;u64 object_count;address sections;u64 section_count;
    address symbols;u64 symbol_count;address relocations;u64 relocation_count;
    address frames;address order;address groups;
};

CombineObject object_at(address objects,u64 i) on cpu {return unsafe_position<CombineObject>(unsafe_address(address_bits(objects)+i*size_of<CombineObject>()));}
CombineSection section_at(address sections,u64 i) on cpu {return unsafe_position<CombineSection>(unsafe_address(address_bits(sections)+i*size_of<CombineSection>()));}
void section_put(CombineInput input,u64 i,CombineSection value) on cpu {unsafe_position<CombineSection>(unsafe_address(address_bits(input.sections)+i*size_of<CombineSection>()))=value;}
CombineGroup group_at(address groups,u64 i) on cpu {
    return unsafe_position<CombineGroup>(unsafe_address(address_bits(groups)+i*size_of<CombineGroup>()));
}
void group_put(address groups,u64 i,CombineGroup value) on cpu {
    unsafe_position<CombineGroup>(unsafe_address(address_bits(groups)+i*size_of<CombineGroup>()))=value;
}
CombineSymbol symbol_at(CombineInput input,u64 i) on cpu {return unsafe_position<CombineSymbol>(unsafe_address(address_bits(input.symbols)+i*size_of<CombineSymbol>()));}
void symbol_put(CombineInput input,u64 i,CombineSymbol value) on cpu {unsafe_position<CombineSymbol>(unsafe_address(address_bits(input.symbols)+i*size_of<CombineSymbol>()))=value;}
CombineRelocation relocation_at(CombineInput input,u64 i) on cpu {return unsafe_position<CombineRelocation>(unsafe_address(address_bits(input.relocations)+i*size_of<CombineRelocation>()));}
void relocation_put(CombineInput input,u64 i,CombineRelocation value) on cpu {unsafe_position<CombineRelocation>(unsafe_address(address_bits(input.relocations)+i*size_of<CombineRelocation>()))=value;}
CombineFrame frame_at(CombineInput input,u64 i) on cpu {return unsafe_position<CombineFrame>(unsafe_address(address_bits(input.frames)+i*size_of<CombineFrame>()));}
void frame_put(CombineInput input,u64 i,CombineFrame value) on cpu {unsafe_position<CombineFrame>(unsafe_address(address_bits(input.frames)+i*size_of<CombineFrame>()))=value;}
u64 order_at(CombineInput input,u64 i) on cpu {return unsafe_position<u64>(unsafe_address(address_bits(input.order)+i*8u64));}
void order_put(CombineInput input,u64 i,u64 value) on cpu {unsafe_position<u64>(unsafe_address(address_bits(input.order)+i*8u64))=value;}
u8 byte_at(address data,u64 i) on cpu {return unsafe_position<u8>(unsafe_address(address_bits(data)+i));}
void byte_put(address data,u64 i,u8 value) on cpu {unsafe_position<u8>(unsafe_address(address_bits(data)+i))=value;}

void copy_words(address dst, address src, u64 byte_count) on cpu {
    if (byte_count == 0u64 || src == address()) { return; }
    u64 offset = 0u64;
    while (offset + 8u64 <= byte_count) {
        unsafe_position<u64>(unsafe_address(address_bits(dst) + offset)) =
            unsafe_position<u64>(unsafe_address(address_bits(src) + offset));
        offset += 8u64;
    }
    while (offset < byte_count) {
        byte_put(dst, offset, byte_at(src, offset));
        offset += 1u64;
    }
}

i32 compare(address a,u64 na,address b,u64 nb) on cpu {
    u64 i=0u64;while(i<na&&i<nb){u8 x=byte_at(a,i);u8 y=byte_at(b,i);if(x<y){return -1;}if(x>y){return i32(1);}i+=1u64;}
    if(na<nb){return -1;}if(na>nb){return i32(1);}return i32(0);
}
bool less(CombineInput input,u64 a,u64 b,bool symbols) on cpu {
    if(symbols){
        CombineSymbol x=symbol_at(input,a);CombineSymbol y=symbol_at(input,b);i32 name=compare(x.name,x.name_length,y.name,y.name_length);
        if(name!=0){return name<0;}
    }else{
        CombineSection x=section_at(input.sections,a);CombineSection y=section_at(input.sections,b);i32 name=compare(x.name,x.name_length,y.name,y.name_length);
        if(name!=0){return name<0;}if(x.flags!=y.flags){return x.flags<y.flags;}
    }
    return a<b;
}
void sift(CombineInput input,u64 start,u64 end,bool symbols) on cpu {
    u64 root=start;while(root<end/2u64){
        u64 child=root*2u64+1u64;
        if(child+1u64<end&&less(input,order_at(input,child),order_at(input,child+1u64),symbols)){child+=1u64;}
        u64 a=order_at(input,root);u64 b=order_at(input,child);if(!less(input,a,b,symbols)){return;}
        order_put(input,root,b);order_put(input,child,a);root=child;
    }
}
void sort(CombineInput input,u64 count,bool symbols) on cpu {
    u64 i=0u64;while(i<count){order_put(input,i,i);i+=1u64;}
    u64 root=count/2u64;while(root>0u64){root-=1u64;sift(input,root,count,symbols);}
    u64 end=count;while(end>1u64){end-=1u64;u64 a=order_at(input,0u64);u64 b=order_at(input,end);order_put(input,0u64,b);order_put(input,end,a);sift(input,0u64,end,symbols);}
}
bool same_section(CombineSection a,CombineSection b) on cpu {return a.flags==b.flags&&compare(a.name,a.name_length,b.name,b.name_length)==0;}
CombinePlan invalid(u64 error,u64 at) on cpu {return CombinePlan(0u64,0u64,0u64,error,at);}
CombinePlan layout(CombineInput input, address local, u64 local_count, bool pe) on cpu {
    CombinePlan result=invalid(0u64,0u64);u64 i=0u64;
    while(i<input.section_count){CombineSection row=section_at(input.sections,i);row.flags=row.flags&4278185983u64;section_put(input,i,row);i+=1u64;}
    sort(input,input.section_count,false);i=0u64;u64 owner=0u64;
    while(i<input.section_count){
        u64 index=order_at(input,i);CombineSection row=section_at(input.sections,index);
        if(i==0u64||!same_section(section_at(input.sections,order_at(input,i-1u64)),row)){owner=index;}
        row.group=owner;section_put(input,index,row);i+=1u64;
    }
    u64 o=0u64;
    while(o<input.object_count){
        CombineObject object=object_at(input.objects,o);
        i=object.section_start;
        while(i<object.section_start+object.section_count){
            CombineSection row=section_at(input.sections,i);
            u64 first=row.group;
            u64 group=result.groups;
            CombineGroup layout=CombineGroup(first,0u64,0u64,0u64);
            if(first==i){
                result.groups+=1u64;
            }else{
                group=section_at(input.sections,first).group;
                layout=group_at(input.groups,group);
            }
            u64 exponent=(row.flags>>20u64)&15u64;if(exponent>0u64){exponent-=1u64;}u64 alignment=1u64<<exponent;
            u64 begin=(layout.size+alignment-1u64)&(0u64-alignment);if(begin>4294967295u64){return invalid(1u64,i);}
            row.group=group;row.begin=begin;row.padding=begin-layout.size;
            row.relocation_base=layout.relocation_count;
            layout.size=begin+row.byte_length;
            u64 relocation_end=input.relocation_count;
            if(i+1u64<input.section_count){relocation_end=section_at(input.sections,i+1u64).relocation_start;}
            u64 relocation_count=relocation_end-row.relocation_start;
            layout.relocation_count+=relocation_count;
            // PE stores the section when its input, NOP padding or relocations supply bytes.
            if(pe&&(relocation_count!=0u64||(row.byte_length!=0u64&&address_bits(row.bytes)!=0u64)||(row.padding!=0u64&&is_text(row)))){
                layout.file_required=1u64;
            }
            group_put(input.groups,group,layout);
            section_put(input,i,row);i+=1u64;
        }
        i=object.symbol_start;
        while(i<object.symbol_start+object.symbol_count){
            CombineSymbol row=symbol_at(input,i);CombineSection section=section_at(input.sections,object.section_start+row.section);
            row.section=section.group;row.value+=section.begin;if(row.value>4294967295u64){return invalid(2u64,i);}symbol_put(input,i,row);i+=1u64;
        }
        i=object.frame_start;
        while(i<object.frame_start+object.frame_count){
            CombineFrame row=frame_at(input,i);
            if(row.present!=0u64){
                CombineSection section=section_at(input.sections,object.section_start+row.section);row.section=section.group;row.start+=section.begin;
                row.relocation_start=section.relocation_start;
                if(row.start>4294967295u64){return invalid(3u64,i);}
                frame_put(input,i,row);
            }
            i+=1u64;
        }
        o+=1u64;
    }
    // Link selection has already registered these definitions by unique name.
    sort(input,input.symbol_count,true);
    i=0u64;
    while(i<input.relocation_count){
        CombineRelocation row=relocation_at(input,i);CombineSection source=section_at(input.sections,row.source);row.offset+=source.begin;
        if(row.target_kind==0u64){
            CombineObject object=object_at(input.objects,source.object);CombineSection target=section_at(input.sections,object.section_start+row.section);
            row.section=target.group;row.value+=target.begin;if(row.value>4294967295u64){return invalid(4u64,i);}
        }else if(row.target_kind==2u64){
            u64 lo=0u64;
            u64 hi=input.symbol_count;
            while(lo<hi){
                u64 mid=lo+(hi-lo)/2u64;
                CombineSymbol symbol=symbol_at(input,order_at(input,mid));
                i32 relation=compare(symbol.name,symbol.name_length,row.name,row.name_length);
                if(relation==0){
                    row.target_kind=0u64;row.section=symbol.section;row.value=symbol.value;
                    break;
                }
                if(relation<0){lo=mid+1u64;}else{hi=mid;}
            }
            if(row.target_kind==2u64){return invalid(5u64,i);}
        }
        if (pe) {
            result.imports += (row.target_kind == 1u64) ? 1u64 : 0u64;
            result.absolutes += (row.kind == 1u64) ? 1u64 : 0u64;
        }
        row.source=source.group;row.slot+=source.relocation_base;
        relocation_put(input,i,row);i+=1u64;
    }
    // The selected names and the root definitions are both in byte order.
    u64 selected = 0u64;
    u64 root = 0u64;
    while (selected < input.symbol_count && root < local_count) {
        u64 index = order_at(input, selected);
        CombineSymbol symbol = symbol_at(input, index);
        CombineName name = unsafe_position<CombineName>(
            unsafe_address(address_bits(local) + root * size_of<CombineName>()));
        i32 relation = compare(symbol.name, symbol.name_length, name.name, name.length);
        if (relation == 0) { return invalid(6u64, index); }
        if (relation < 0) { selected += 1u64; }
        else { root += 1u64; }
    }
    return result;
}
bool is_text(CombineSection row) on cpu {return row.name_length==5u64&&byte_at(row.name,0u64)==u8(46)&&byte_at(row.name,1u64)==u8(116)&&byte_at(row.name,2u64)==u8(101)&&byte_at(row.name,3u64)==u8(120)&&byte_at(row.name,4u64)==u8(116);}
void encode_section(CombineSection row,address output) on cpu {
    u8 padding=u8(0);if(is_text(row)){padding=u8(144);}u64 j=row.begin-row.padding;
    while(j<row.begin){byte_put(output,j,padding);j+=1u64;}
    j=0u64;
    if(address_bits(row.bytes)!=0u64){
        while(j<row.byte_length){byte_put(output,row.begin+j,byte_at(row.bytes,j));j+=1u64;}
    }else{
        while(j<row.byte_length){byte_put(output,row.begin+j,u8(0));j+=1u64;}
    }
}

extern "C" CombineWorkspace prepare(CombineSource source,address local,u64 local_count,u32 pe) on cpu {
    u64 sections = source.object_count*size_of<CombineObject>();
    u64 symbols = sections+source.section_count*size_of<CombineSection>();
    u64 relocations = symbols+source.symbol_count*size_of<CombineSymbol>();
    u64 frames = relocations+source.relocation_count*size_of<CombineRelocation>();
    u64 groups = frames+source.frame_count*size_of<CombineFrame>();
    u64 order = groups+source.section_count*size_of<CombineGroup>();
    u64 size = order+max(source.section_count,source.symbol_count)*size_of<u64>();
    address storage = HeapAlloc(GetProcessHeap(),0,size == 0u64 ? 1u64 : size);
    if (storage == address()) {
        return CombineWorkspace(address(),address(),0u64,address(),address(),0u64,
            address(),0u64,address(),0u64,address(),invalid(7u64,0u64));
    }
    u64 start = address_bits(storage);
    CombineInput input = CombineInput(storage,source.object_count,unsafe_address(start+sections),source.section_count,
        unsafe_address(start+symbols),source.symbol_count,unsafe_address(start+relocations),source.relocation_count,
        unsafe_address(start+frames),unsafe_address(start+order),unsafe_address(start+groups));
    copy_words(storage, source.objects, source.object_count * size_of<CombineObject>());
    copy_words(input.sections, source.sections, source.section_count * size_of<CombineSection>());
    copy_words(input.symbols, source.symbols, source.symbol_count * size_of<CombineSymbol>());
    copy_words(input.relocations, source.relocations, source.relocation_count * size_of<CombineRelocation>());
    copy_words(input.frames, source.frames, source.frame_count * size_of<CombineFrame>());
    CombinePlan plan = layout(input,local,local_count,pe != 0);
    return CombineWorkspace(storage,input.sections,input.section_count,input.groups,
        input.symbols,input.symbol_count,input.relocations,input.relocation_count,
        input.frames,source.frame_count,input.order,plan);
}

extern "C" void release(address storage) on cpu {
    if (storage != address()) { HeapFree(GetProcessHeap(),0,storage); }
}

CombineIssue combine_issue(CombineWorkspace workspace) on cpu {
    CombineName name=CombineName(address(),0u64);
    if (workspace.plan.error==5u64) {
        let row=unsafe_position<CombineRelocation>(unsafe_address(
            address_bits(workspace.relocations)+workspace.plan.at*size_of<CombineRelocation>()));
        name=CombineName(row.name,row.name_length);
    } else if (workspace.plan.error==6u64) {
        let row=unsafe_position<CombineSymbol>(unsafe_address(
            address_bits(workspace.symbols)+workspace.plan.at*size_of<CombineSymbol>()));
        name=CombineName(row.name,row.name_length);
    }
    return CombineIssue(workspace.plan.error,name);
}

CombinedModule empty_module(CombineIssue issue) on cpu {
    return CombinedModule(issue,address(),address(),address(),0u64,address(),address(),0u64,address(),0u64);
}

extern "C" CombinedModule module_image(CombineSource source,address local,u64 local_count) on cpu {
    let workspace=prepare(source,local,local_count,0);
    let issue=combine_issue(workspace);
    if(issue.error!=0u64){
        release(workspace.storage);
        return empty_module(issue);
    }
    u64 total_bytes=0u64;
    u64 index=0u64;
    while(index<workspace.plan.groups){
        total_bytes+=group_at(workspace.groups,index).size;
        index+=1u64;
    }
    u64 header_bytes=workspace.plan.groups*size_of<CombinedModuleSection>();
    u64 pool_bytes=header_bytes+total_bytes;
    address pool=HeapAlloc(GetProcessHeap(),0,pool_bytes==0u64 ? 1u64 : pool_bytes);
    if(pool==address()){
        release(workspace.storage);
        return empty_module(CombineIssue(7u64,CombineName(address(),0u64)));
    }
    u64 offset=0u64;
    index=0u64;
    while(index<workspace.plan.groups){
        let group=group_at(workspace.groups,index);
        let first=section_at(workspace.sections,group.first);
        let slot=unsafe_address(address_bits(pool)+index*size_of<CombinedModuleSection>());
        unsafe_position<CombinedModuleSection>(slot)=CombinedModuleSection(
            CombineName(first.name,first.name_length),offset,group.size,group.relocation_count,first.flags);
        offset+=group.size;
        index+=1u64;
    }
    address byte_base=unsafe_address(address_bits(pool)+header_bytes);
    index=0u64;
    while(index<workspace.section_count){
        let row=section_at(workspace.sections,index);
        let meta=unsafe_position<CombinedModuleSection>(
            unsafe_address(address_bits(pool)+row.group*size_of<CombinedModuleSection>()));
        encode_section(row,unsafe_address(address_bits(byte_base)+meta.byte_offset));
        index+=1u64;
    }
    return CombinedModule(issue,workspace.storage,pool,pool,workspace.plan.groups,byte_base,
        workspace.symbols,workspace.symbol_count,workspace.relocations,workspace.relocation_count);
}

extern "C" void release_module_image(address storage,address pool) on cpu {
    release(pool);
    release(storage);
}

address selected_row<T>(address rows,u64 index) on cpu {
    return unsafe_address(address_bits(rows)+index*size_of<T>());
}
SelectObject selected_object(SelectView view,u64 index) on cpu {
    return unsafe_position<SelectObject>(selected_row<SelectObject>(view.objects,index));
}
SelectSection selected_section(SelectView view,u64 index) on cpu {
    return unsafe_position<SelectSection>(selected_row<SelectSection>(view.sections,index));
}

// Preserve selection order, including the entry already placed first by choose.
extern "C" u64 retain_selection(address product) on cpu {
    SelectView view=unsafe_position<SelectProduct>(product).view;
    u64 input=0u64;u64 output=0u64;
    while(input<view.object_count){
        let object=selected_object(view,input);
        input+=1u64;
        if(object.selected==0u64){continue;}
        u64 retained=0u64;
        if(object.keep_archive!=0u64){
            u64 index=0u64;
            while(index<object.export_count){
                let row=unsafe_position<SelectExport>(selected_row<SelectExport>(view.exports,object.export_start+index));
                if(row.keep!=0u64){
                    unsafe_position<SelectExport>(selected_row<SelectExport>(view.exports,object.export_start+retained))=row;
                    retained+=1u64;
                }
                index+=1u64;
            }
        }
        object.export_count=retained;
        unsafe_position<SelectObject>(selected_row<SelectObject>(view.objects,output))=object;
        output+=1u64;
    }
    view.object_count=output;
    unsafe_position<SelectProduct>(product).view=view;
    return output;
}

struct ProjectionCounts {u64 sections;u64 symbols;u64 relocations;u64 frames;u64 associations;};

ProjectionCounts projection_counts(SelectView view,SelectObject object) on cpu {
    ProjectionCounts counts=ProjectionCounts(0u64,0u64,0u64,0u64,0u64);
    u64 at=0u64;
    while(at<object.section_count){
        let section=selected_section(view,object.section_start+at);
        if(section.live!=0u64){
            counts.sections+=1u64;
            counts.relocations+=section.relocation_count;
            counts.associations+=section.associated_count;
        }
        at+=1u64;
    }
    at=0u64;
    while(at<object.symbol_count){
        counts.symbols+=unsafe_position<SelectSymbol>(selected_row<SelectSymbol>(view.symbols,object.symbol_start+at)).keep;
        at+=1u64;
    }
    at=0u64;
    while(at<object.frame_count){
        counts.frames+=unsafe_position<SelectFrame>(selected_row<SelectFrame>(view.frames,object.frame_start+at)).keep;
        at+=1u64;
    }
    return counts;
}

void project_object(SelectView view,SelectObject object,SelectSlots slots,u64 owner,inout CombineSource out) on cpu {
    let projected=CombineObject(out.section_count,0u64,out.symbol_count,0u64,out.frame_count,0u64);
    u64 index=0u64;
    while(index<object.section_count){
        let row=selected_section(view,object.section_start+index);
        index+=1u64;
        if(row.live==0u64){continue;}
        let section=CombineSection(row.name.bytes,row.name.length,row.body,row.length,row.flags,owner,
            0u64,0u64,0u64,out.relocation_count,0u64);
        unsafe_position<CombineSection>(selected_row<CombineSection>(out.sections,out.section_count))=section;
        u64 slot=0u64;
        while(slot<row.relocation_count){
            let source=unsafe_position<SelectRelocation>(selected_row<SelectRelocation>(view.relocations,row.relocation_start+slot));
            BindingBytes name=source.name;
            u64 kind=source.kind==1u64 ? 2u64 : (source.kind==2u64 ? 1u64 : 0u64);
            if(source.rewrite!=0u64){
                name=unsafe_position<SelectLocal>(selected_row<SelectLocal>(slots.rows,source.rewrite-1u64)).slot;
                kind=2u64;
            }
            BindingBytes dll=kind==1u64 ? source.dll : BindingBytes(address(),0u64);
            unsafe_position<CombineRelocation>(selected_row<CombineRelocation>(out.relocations,out.relocation_count))=
                CombineRelocation(out.section_count,slot,source.offset,kind,source.section,source.value,
                    name.bytes,name.length,source.coff_kind,dll.bytes,dll.length);
            out.relocation_count+=1u64;
            slot+=1u64;
        }
        out.section_count+=1u64;
    }
    index=0u64;
    while(index<object.symbol_count){
        let row=unsafe_position<SelectSymbol>(selected_row<SelectSymbol>(view.symbols,object.symbol_start+index));
        if(row.keep!=0u64){
            unsafe_position<CombineSymbol>(selected_row<CombineSymbol>(out.symbols,out.symbol_count))=
                CombineSymbol(row.name.bytes,row.name.length,row.section,row.value);
            out.symbol_count+=1u64;
        }
        index+=1u64;
    }
    index=0u64;
    while(index<object.frame_count){
        let row=unsafe_position<SelectFrame>(selected_row<SelectFrame>(view.frames,object.frame_start+index));
        if(row.keep!=0u64){
            u64 relocation=0u64;
            if(row.present!=0u64){relocation=section_at(out.sections,projected.section_start+row.mapping).relocation_start;}
            unsafe_position<CombineFrame>(selected_row<CombineFrame>(out.frames,out.frame_count))=
                CombineFrame(row.mapping,row.start,row.present,relocation,row.original);
            out.frame_count+=1u64;
        }
        index+=1u64;
    }
    projected.section_count=out.section_count-projected.section_start;
    projected.symbol_count=out.symbol_count-projected.symbol_start;
    projected.frame_count=out.frame_count-projected.frame_start;
    unsafe_position<CombineObject>(selected_row<CombineObject>(out.objects,owner))=projected;
}

extern "C" LinkProjection project_selection(read SelectProduct product) on cpu {
    let view=product.view;
    let out=CombineSource(address(),view.object_count,address(),0u64,address(),0u64,address(),0u64,address(),0u64);
    if(view.object_count==0u64){return LinkProjection(address(),out);}
    u64 object_bytes=view.object_count*size_of<CombineObject>();
    u64 section_bytes=0u64;u64 symbol_bytes=0u64;u64 relocation_bytes=0u64;u64 frame_bytes=0u64;
    u64 index=0u64;
    while(index<view.object_count){
        let counts=projection_counts(view,selected_object(view,index));
        section_bytes+=counts.sections*size_of<CombineSection>();
        symbol_bytes+=counts.symbols*size_of<CombineSymbol>();
        relocation_bytes+=counts.relocations*size_of<CombineRelocation>();
        frame_bytes+=counts.frames*size_of<CombineFrame>();
        index+=1u64;
    }
    let storage=HeapAlloc(GetProcessHeap(),0,object_bytes+section_bytes+symbol_bytes+relocation_bytes+frame_bytes);
    if(storage==address()){return LinkProjection(storage,out);}
    out.objects=storage;
    out.sections=unsafe_address(address_bits(storage)+object_bytes);
    out.symbols=unsafe_address(address_bits(out.sections)+section_bytes);
    out.relocations=unsafe_address(address_bits(out.symbols)+symbol_bytes);
    out.frames=unsafe_address(address_bits(out.relocations)+relocation_bytes);
    index=0u64;
    while(index<view.object_count){
        project_object(view,selected_object(view,index),product.result.slots,index,out);
        index+=1u64;
    }
    return LinkProjection(storage,out);
}

extern "C" BindingRelocation selected_coff_relocation(address rows,u64 index) on cpu {
    let row=unsafe_position<SelectRelocation>(selected_row<SelectRelocation>(rows,index));
    return BindingRelocation(row.offset,u16(row.coff_kind),u16(row.kind),u32(row.value),row.section,row.name,row.dll);
}

extern "C" LinkProjection project_selection_handle(address product,inout u32 failed) on cpu {
    SelectProduct stored=unsafe_position<SelectProduct>(product);
    LinkProjection projection=project_selection(stored);
    failed=u32(projection.storage==address() && stored.view.object_count!=0u64);
    return projection;
}

extern "C" CoffEncoded encode_selected_coff(read SelectView view,u64 index,address imports) on cpu {
    let object=selected_object(view,index);
    let counts=projection_counts(view,object);
    u64 section_bytes=counts.sections*size_of<CoffSection>();
    u64 definition_bytes=counts.symbols*size_of<BindingDefinition>();
    let storage=HeapAlloc(GetProcessHeap(),0,section_bytes+definition_bytes+counts.associations*size_of<u64>());
    if(storage==address()){return CoffEncoded(HostBytes(address(),0u64,HostReadError(0,0)),9);}
    let definitions=unsafe_address(address_bits(storage)+section_bytes);
    u64 association=address_bits(definitions)+definition_bytes;
    u64 at=0u64;
    while(at<object.section_count){
        let section=selected_section(view,object.section_start+at);
        at+=1u64;
        if(section.live==0u64){continue;}
        let edges=unsafe_address(association);
        u64 edge=0u64;
        while(edge<section.associated_count){
            let source=unsafe_position<u64>(selected_row<u64>(section.associated,edge));
            unsafe_position<u64>(selected_row<u64>(edges,edge))=selected_section(view,object.section_start+source).mapping;
            edge+=1u64;
        }
        association+=section.associated_count*size_of<u64>();
        let relocations=selected_row<SelectRelocation>(view.relocations,section.relocation_start);
        unsafe_position<CoffSection>(selected_row<CoffSection>(storage,section.mapping))=
            CoffSection(section.name.bytes,section.name.length,section.length,section.flags,
                section.relocation_count,section.zero_fill,0u64,0u64,relocations,edges,section.associated_count,
                0u64,0u64,section.body,0u64);
    }
    u64 kept=0u64;
    at=0u64;
    while(at<object.symbol_count){
        let row=unsafe_position<SelectSymbol>(selected_row<SelectSymbol>(view.symbols,object.symbol_start+at));
        if(row.keep!=0u64){
            unsafe_position<BindingDefinition>(selected_row<BindingDefinition>(definitions,kept))=
                BindingDefinition(row.name,row.section,row.value,row.function);
            kept+=1u64;
        }
        at+=1u64;
    }
    let encoded=encode_coff_bytes(object.name,storage,counts.sections,counts.sections,definitions,counts.symbols,
        c_function(selected_coff_relocation),imports);
    release(storage);
    return encoded;
}
