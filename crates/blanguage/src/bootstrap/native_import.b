module bootstrap.native_import;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.names;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address memory,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

struct ImportRows {u64 count;u64 capacity;};

u64 key_bytes(u64 capacity) on cpu {return size_of<ImportRows>()+capacity*size_of<BindingKey>();}
address key_rows(address storage) on cpu {return unsafe_address(address_bits(storage)+size_of<ImportRows>());}

extern "C" bool collect_import(address owner,BindingKey key) on cpu {
    address storage=unsafe_position<address>(owner);
    if(storage==address()){
        storage=HeapAlloc(GetProcessHeap(),0,key_bytes(16u64));
        if(storage==address()){return false;}
        unsafe_position<ImportRows>(storage)=ImportRows(0u64,16u64);
        unsafe_position<address>(owner)=storage;
    }
    ImportRows rows=unsafe_position<ImportRows>(storage);
    if(rows.count==rows.capacity){
        u64 capacity=2u64*rows.capacity;
        address next=HeapReAlloc(GetProcessHeap(),0,storage,key_bytes(capacity));
        if(next==address()){return false;}
        storage=next;
        rows.capacity=capacity;
        unsafe_position<address>(owner)=storage;
    }
    address at=unsafe_address(address_bits(key_rows(storage))+rows.count*size_of<BindingKey>());
    unsafe_position<BindingKey>(at)=key;
    rows.count+=1u64;
    unsafe_position<ImportRows>(storage)=rows;
    return true;
}

extern "C" void release_imports(address storage) on cpu {
    if(storage!=address()){HeapFree(GetProcessHeap(),0,storage);}
}

struct NativeImportOutput {
    address sections;
    address relocations;
    address associated;
    address names;
    u64 name_length;
    address body;
};

u8 byte_at(address bytes,u64 i) on cpu {return unsafe_position<u8>(unsafe_address(address_bits(bytes)+i));}
void put(address bytes,u64 i,u8 value) on cpu {unsafe_position<u8>(unsafe_address(address_bits(bytes)+i))=value;}
bool equal(BindingBytes a,BindingBytes b) on cpu {
    if(a.length!=b.length){return false;}u64 i=0u64;while(i<a.length){if(byte_at(a.bytes,i)!=byte_at(b.bytes,i)){return false;}i+=1u64;}return true;
}
void copy(address output,u64 at,BindingBytes bytes) on cpu {u64 i=0u64;while(i<bytes.length){put(output,at+i,byte_at(bytes.bytes,i));i+=1u64;}}
void literal(address output,u64 at,u64 value,u64 length) on cpu {u64 i=0u64;while(i<length){put(output,at+i,u8(value>>(i*8u64)));i+=1u64;}}
void section_put(NativeImportOutput output,u64 index,u64 name_index,u64 length,u64 flags,
    u64 first,u64 count,u64 associated_count) on cpu {
    address name = unsafe_address(address_bits(output.names)+name_index*output.name_length);
    address relocations = unsafe_address(address_bits(output.relocations)+first*size_of<BindingRelocation>());
    address row = unsafe_address(address_bits(output.sections)+index*size_of<CoffSection>());
    unsafe_position<CoffSection>(row) = CoffSection(name,output.name_length,length,flags,
        count,0u64,0u64,0u64,relocations,output.associated,associated_count,0u64,0u64,
        output.body,2u64);
}

void relocation_put(NativeImportOutput output,u64 index,BindingRelocation relocation) on cpu {
    address row = unsafe_address(address_bits(output.relocations)+index*size_of<BindingRelocation>());
    unsafe_position<BindingRelocation>(row) = relocation;
}

void relative_relocation(NativeImportOutput output,u64 index,u64 offset,u64 target) on cpu {
    BindingBytes empty = BindingBytes(unsafe_address(0u64),0u64);
    relocation_put(output,index,BindingRelocation(offset,u16(3),u16(0),0,target,empty,empty));
}

// Physical DLL section order. The IAT slot owns the other sections.
const u64 DLL_IAT = 0u64;
const u64 DLL_TERMINATOR = 1u64;
const u64 DLL_LOOKUP = 2u64;
const u64 DLL_DESCRIPTOR = 3u64;
const u64 DLL_NAMES = 4u64;
const u64 DLL_SECTIONS = 5u64;

NativeImportPlan plan_import(NativeImportInput input) on cpu {
    bool frame = equal(input.dll,input.runtime);
    u64 slot_start = 15u64; // "@blink.imports@"
    u64 slot_end = slot_start+import_name_size(input.dll,input.name);
    u64 hint = frame ? 0u64 : (input.dll.length+2u64)&(0u64-2u64);
    u64 names = frame ? 0u64 : hint+3u64+input.name.length;
    u64 error = names>4294967295u64 || slot_end+4u64>4294967295u64 ? 1u64 : 0u64;
    return NativeImportPlan(slot_start,slot_end,slot_end+4u64,hint,frame ? 1u64 : DLL_SECTIONS,error);
}

void write_sections(NativeImportInput input,NativeImportPlan plan,NativeImportOutput output) on cpu {
    if(plan.sections==1u64){
        section_put(output,0u64,0u64,8u64,0x40401040u64,0u64,1u64,0u64);
        BindingBytes empty = BindingBytes(unsafe_address(0u64),0u64);
        relocation_put(output,0u64,BindingRelocation(0u64,u16(1),u16(1),0,0u64,input.name,empty));
        return;
    }

    u64 index=1u64;
    while(index<DLL_SECTIONS){
        address entry = unsafe_address(address_bits(output.associated)+(index-1u64)*8u64);
        unsafe_position<u64>(entry)=index;
        index+=1u64;
    }
    section_put(output,DLL_IAT,3u64,16u64,0xc0401040u64,0u64,1u64,DLL_SECTIONS-1u64);
    section_put(output,DLL_TERMINATOR,1u64,20u64,0xc0301040u64,1u64,0u64,0u64);
    section_put(output,DLL_LOOKUP,2u64,16u64,0xc0401040u64,1u64,1u64,0u64);
    section_put(output,DLL_DESCRIPTOR,0u64,20u64,0xc0301040u64,2u64,3u64,0u64);
    u64 names=plan.hint+3u64+input.name.length;
    section_put(output,DLL_NAMES,4u64,names,0xc0201040u64,5u64,0u64,0u64);
    relative_relocation(output,0u64,0u64,DLL_NAMES);
    relative_relocation(output,1u64,0u64,DLL_NAMES);
    relative_relocation(output,2u64,0u64,DLL_LOOKUP);
    relative_relocation(output,3u64,12u64,DLL_NAMES);
    relative_relocation(output,4u64,16u64,DLL_IAT);
}

void encode_member_name(NativeImportInput input,NativeImportPlan plan,address output) on cpu {
    literal(output,0u64,7579113344870408768u64,8u64);
    literal(output,8u64,18141342482788461u64,7u64);
    import_name(input.dll,input.name,unsafe_address(address_bits(output)+plan.slot_start));
    literal(output,plan.slot_end,1784835886u64,4u64); // ".obj"
}

u64 emit_member(NativeImportInput input,NativeImportPlan plan,address member,address context,
    cfn<bool,address,NativeImportView> emit) on cpu requires nonzero(emit) {
    handle heap=GetProcessHeap();
    u64 section_bytes=plan.sections*size_of<CoffSection>();
    u64 relocation_count=plan.sections==1u64 ? 1u64 : 5u64;
    u64 relocation_bytes=relocation_count*size_of<BindingRelocation>();
    u64 association_bytes=(plan.sections-1u64)*size_of<u64>();
    u64 name_length=plan.sections==1u64 ? 6u64 : 8u64;
    u64 names_bytes=plan.sections*name_length;
    address sections=HeapAlloc(heap,0,section_bytes+relocation_bytes+association_bytes+
        size_of<NativeImportBody>()+names_bytes);
    if(address_bits(sections)==0u64){return 2u64;}

    address relocations=unsafe_address(address_bits(sections)+section_bytes);
    address associated=unsafe_address(address_bits(relocations)+relocation_bytes);
    address body=unsafe_address(address_bits(associated)+association_bytes);
    address names=unsafe_address(address_bits(body)+size_of<NativeImportBody>());
    unsafe_position<NativeImportBody>(body)=NativeImportBody(input,plan);
    if(plan.sections==1u64){
        literal(names,0u64,107152478073390u64,6u64); // ".rdata"
    }else{
        u64 index=0u64;
        while(index<DLL_SECTIONS){
            literal(names,index*8u64,10240251639654702u64,7u64); // ".idata$"
            put(names,index*8u64+7u64,u8(50u64+index));
            index+=1u64;
        }
    }
    write_sections(input,plan,NativeImportOutput(sections,relocations,associated,names,name_length,body));
    encode_member_name(input,plan,member);
    BindingBytes symbol=BindingBytes(unsafe_address(address_bits(member)+plan.slot_start),plan.slot_end-plan.slot_start);
    NativeImportMemberName name=NativeImportMemberName(member,plan.member,plan.slot_start,plan.slot_end);
    NativeImportView view=NativeImportView(name,sections,plan.sections,
        BindingBytes(member,plan.slot_end),BindingDefinition(symbol,0u64,0u64,0u64));
    bool accepted=emit(context,view);
    HeapFree(heap,0,sections);
    return accepted ? 0u64 : 3u64;
}

u64 build_member(NativeImportInput input,address context,cfn<bool,address,NativeImportView> emit) on cpu
    requires nonzero(emit) {
    NativeImportPlan plan=plan_import(input);
    if(plan.error!=0u64){return plan.error;}
    handle heap=GetProcessHeap();
    address member=HeapAlloc(heap,0,plan.member);
    if(member==address()){return 2u64;}
    u64 error=emit_member(input,plan,member,context,emit);
    if(error!=0u64){HeapFree(heap,0,member);}
    return error;
}

extern "C" u64 build_members(address storage,BindingBytes runtime,address context,
    cfn<bool,address,NativeImportView> emit) on cpu requires nonzero(emit) {
    if(storage==address()){return 0u64;}
    address rows=key_rows(storage);
    u64 count=order_name_pairs(rows,unsafe_position<ImportRows>(storage).count);
    u64 index=0u64;
    while(index<count){
        address at=unsafe_address(address_bits(rows)+index*size_of<BindingKey>());
        BindingKey key=unsafe_position<BindingKey>(at);
        u64 error=build_member(NativeImportInput(key.first,key.second,runtime),context,emit);
        if(error!=0u64){return error;}
        index+=1u64;
    }
    return 0u64;
}

extern "C" void release_member(address bytes) on cpu {
    HeapFree(GetProcessHeap(),0,bytes);
}

extern "C" void encode_section(NativeImportInput input,NativeImportPlan plan,u64 section,u64 length,address output) on cpu {
    u64 begin=0u64;
    u64 end=length;
    if(plan.sections==DLL_SECTIONS){
        if(section==DLL_NAMES){
            u64 symbol=plan.hint+2u64;
            copy(output,0u64,input.dll);
            copy(output,symbol,input.name);
            put(output,symbol+input.name.length,u8(0));
            // DLL terminator, alignment and the two-byte hint.
            begin=input.dll.length;
            end=symbol;
        }else if(section==DLL_LOOKUP || section==DLL_IAT){
            literal(output,0u64,plan.hint,8u64);
            begin=8u64;
        }
    }

    while(begin<end){
        put(output,begin,u8(0));
        begin+=1u64;
    }
}
