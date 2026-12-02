module bootstrap.combine;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address memory) on cpu from "KERNEL32.dll";

const u64 OBJECT_BYTES=48u64;
const u64 SYMBOL_BYTES=32u64;
struct CombineObject {
    u64 section_start;u64 section_count;u64 symbol_start;u64 symbol_count;
    u64 frame_start;u64 frame_count;
};
struct CombineInput {
    address objects;u64 object_count;address sections;u64 section_count;
    address symbols;u64 symbol_count;address relocations;u64 relocation_count;
    address frames;address order;address groups;
};

CombineObject object_at(address objects,u64 i) on cpu {return unsafe_position<CombineObject>(unsafe_address(address_bits(objects)+i*OBJECT_BYTES));}
CombineSection section_at(address sections,u64 i) on cpu {return unsafe_position<CombineSection>(unsafe_address(address_bits(sections)+i*size_of<CombineSection>()));}
void section_put(CombineInput input,u64 i,CombineSection value) on cpu {unsafe_position<CombineSection>(unsafe_address(address_bits(input.sections)+i*size_of<CombineSection>()))=value;}
CombineGroup group_at(address groups,u64 i) on cpu {
    return unsafe_position<CombineGroup>(unsafe_address(address_bits(groups)+i*size_of<CombineGroup>()));
}
void group_put(address groups,u64 i,CombineGroup value) on cpu {
    unsafe_position<CombineGroup>(unsafe_address(address_bits(groups)+i*size_of<CombineGroup>()))=value;
}
CombineSymbol symbol_at(CombineInput input,u64 i) on cpu {return unsafe_position<CombineSymbol>(unsafe_address(address_bits(input.symbols)+i*SYMBOL_BYTES));}
void symbol_put(CombineInput input,u64 i,CombineSymbol value) on cpu {unsafe_position<CombineSymbol>(unsafe_address(address_bits(input.symbols)+i*SYMBOL_BYTES))=value;}
CombineRelocation relocation_at(CombineInput input,u64 i) on cpu {return unsafe_position<CombineRelocation>(unsafe_address(address_bits(input.relocations)+i*size_of<CombineRelocation>()));}
void relocation_put(CombineInput input,u64 i,CombineRelocation value) on cpu {unsafe_position<CombineRelocation>(unsafe_address(address_bits(input.relocations)+i*size_of<CombineRelocation>()))=value;}
CombineFrame frame_at(CombineInput input,u64 i) on cpu {return unsafe_position<CombineFrame>(unsafe_address(address_bits(input.frames)+i*size_of<CombineFrame>()));}
void frame_put(CombineInput input,u64 i,CombineFrame value) on cpu {unsafe_position<CombineFrame>(unsafe_address(address_bits(input.frames)+i*size_of<CombineFrame>()))=value;}
u64 order_at(CombineInput input,u64 i) on cpu {return unsafe_position<u64>(unsafe_address(address_bits(input.order)+i*8u64));}
void order_put(CombineInput input,u64 i,u64 value) on cpu {unsafe_position<u64>(unsafe_address(address_bits(input.order)+i*8u64))=value;}
u8 byte_at(address data,u64 i) on cpu {return unsafe_position<u8>(unsafe_address(address_bits(data)+i));}
void byte_put(address data,u64 i,u8 value) on cpu {unsafe_position<u8>(unsafe_address(address_bits(data)+i))=value;}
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
struct CombineCounts { u64 sections; u64 symbols; u64 relocations; u64 frames; };

CombineCounts measure(CombineSource source) on cpu
    requires nonzero(source.object) requires nonzero(source.relocation_count) {
    CombineCounts counts = CombineCounts(0u64,0u64,0u64,0u64);
    u64 index = 0u64;
    while (index < source.count) {
        CombineSourceObject input = source.object(source.context,index);
        counts.sections += input.section_count;
        counts.symbols += input.symbol_count;
        counts.frames += input.frame_count;
        u64 item = 0u64;
        while (item < input.section_count) {
            counts.relocations += source.relocation_count(input.sections,item);
            item += 1u64;
        }
        index += 1u64;
    }
    return counts;
}

void populate(CombineInput input,CombineSource source) on cpu
    requires nonzero(source.object) requires nonzero(source.section)
    requires nonzero(source.symbol) requires nonzero(source.relocation) requires nonzero(source.frame) {
    u64 section = 0u64;
    u64 symbol = 0u64;
    u64 relocation = 0u64;
    u64 frame = 0u64;
    u64 index = 0u64;
    while (index < source.count) {
        CombineSourceObject object = source.object(source.context,index);
        address range = unsafe_address(address_bits(input.objects)+index*OBJECT_BYTES);
        unsafe_position<CombineObject>(range) = CombineObject(section,object.section_count,
            symbol,object.symbol_count,frame,object.frame_count);
        u64 item = 0u64;
        while (item < object.section_count) {
            CombineSourceSection entry = source.section(source.context,object.sections,item);
            section_put(input,section,CombineSection(entry.name,entry.name_length,entry.bytes,
                entry.byte_length,entry.flags,index,0u64,0u64,0u64,relocation,0u64));
            u64 slot = 0u64;
            while (slot < entry.relocation_count) {
                CombineRelocation row = source.relocation(entry.relocations,slot);
                row.source = section;
                row.slot = slot;
                relocation_put(input,relocation,row);
                relocation += 1u64;
                slot += 1u64;
            }
            section += 1u64;
            item += 1u64;
        }
        item = 0u64;
        while (item < object.symbol_count) {
            symbol_put(input,symbol,source.symbol(object.symbols,item));
            symbol += 1u64;
            item += 1u64;
        }
        item = 0u64;
        while (item < object.frame_count) {
            frame_put(input,frame,source.frame(object.frames,item));
            frame += 1u64;
            item += 1u64;
        }
        index += 1u64;
    }
}

extern "C" CombineWorkspace prepare(CombineSource source,address local,u64 local_count,u32 pe) on cpu
    requires nonzero(source.object) requires nonzero(source.relocation_count)
    requires nonzero(source.section) requires nonzero(source.symbol)
    requires nonzero(source.relocation) requires nonzero(source.frame) {
    CombineCounts counts = measure(source);
    u64 sections = source.count*OBJECT_BYTES;
    u64 symbols = sections+counts.sections*size_of<CombineSection>();
    u64 relocations = symbols+counts.symbols*SYMBOL_BYTES;
    u64 frames = relocations+counts.relocations*size_of<CombineRelocation>();
    u64 groups = frames+counts.frames*size_of<CombineFrame>();
    u64 order = groups+counts.sections*size_of<CombineGroup>();
    u64 size = order+max(counts.sections,counts.symbols)*size_of<u64>();
    address storage = HeapAlloc(GetProcessHeap(),0,size);
    if (storage == address()) {
        return CombineWorkspace(address(),address(),0u64,address(),address(),0u64,
            address(),0u64,address(),0u64,address(),invalid(7u64,0u64));
    }
    u64 start = address_bits(storage);
    CombineInput input = CombineInput(storage,source.count,unsafe_address(start+sections),counts.sections,
        unsafe_address(start+symbols),counts.symbols,unsafe_address(start+relocations),counts.relocations,
        unsafe_address(start+frames),unsafe_address(start+order),unsafe_address(start+groups));
    populate(input,source);
    CombinePlan plan = layout(input,local,local_count,pe != 0);
    return CombineWorkspace(storage,input.sections,input.section_count,input.groups,
        input.symbols,input.symbol_count,input.relocations,input.relocation_count,
        input.frames,counts.frames,input.order,plan);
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

void write_module_sections(CombineWorkspace workspace,CombineModuleOutput output) on cpu
    requires nonzero(output.section) requires nonzero(output.initialized) {
    // Layout has consumed the permutation. The same storage now lends the final byte buffers.
    u64 index=0u64;
    while(index<workspace.plan.groups){
        let group=group_at(workspace.groups,index);
        let first=section_at(workspace.sections,group.first);
        let slot=unsafe_address(address_bits(workspace.order)+index*size_of<address>());
        unsafe_position<address>(slot)=output.section(output.context,CombineName(first.name,first.name_length),
            group.size,group.relocation_count,u32(first.flags));
        index+=1u64;
    }
    index=0u64;
    while(index<workspace.section_count){
        let row=section_at(workspace.sections,index);
        let slot=unsafe_address(address_bits(workspace.order)+row.group*size_of<address>());
        encode_section(row,unsafe_position<address>(slot));
        index+=1u64;
    }
    index=0u64;
    while(index<workspace.plan.groups){
        output.initialized(output.context,index,group_at(workspace.groups,index).size);
        index+=1u64;
    }
}

void write_module_records(CombineWorkspace workspace,u64 objects,CombineModuleOutput output) on cpu
    requires nonzero(output.symbol) requires nonzero(output.relocation) {
    u64 object=0u64;
    while(object<objects){
        let range=object_at(workspace.storage,object);
        u64 index=0u64;
        while(index<range.symbol_count){
            let slot=unsafe_address(address_bits(workspace.symbols)+(range.symbol_start+index)*size_of<CombineSymbol>());
            let row=unsafe_position<CombineSymbol>(slot);
            output.symbol(output.context,object,index,row.section,u32(row.value));
            index+=1u64;
        }
        index=0u64;
        while(index<range.section_count){
            let section=range.section_start+index;
            let row=section_at(workspace.sections,section);
            let end=section+1u64<workspace.section_count
                ? section_at(workspace.sections,section+1u64).relocation_start : workspace.relocation_count;
            u64 slot=row.relocation_start;
            while(slot<end){
                let relocation=unsafe_address(address_bits(workspace.relocations)+slot*size_of<CombineRelocation>());
                output.relocation(output.context,object,index,slot-row.relocation_start,unsafe_position<CombineRelocation>(relocation));
                slot+=1u64;
            }
            index+=1u64;
        }
        object+=1u64;
    }
}

extern "C" CombineIssue module_image(CombineSource source,address local,u64 local_count,CombineModuleOutput output) on cpu
    requires nonzero(source.object) requires nonzero(source.relocation_count)
    requires nonzero(source.section) requires nonzero(source.symbol)
    requires nonzero(source.relocation) requires nonzero(source.frame)
    requires nonzero(output.section) requires nonzero(output.initialized)
    requires nonzero(output.symbol) requires nonzero(output.relocation) {
    let workspace=prepare(source,local,local_count,0);
    let issue=combine_issue(workspace);
    if(issue.error==0u64){
        write_module_sections(workspace,output);
        write_module_records(workspace,source.count,output);
    }
    release(workspace.storage);
    return issue;
}
