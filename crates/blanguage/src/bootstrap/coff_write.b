module bootstrap.coff_write;
import bootstrap.bindings;
import bootstrap.coff_format;
import bootstrap.coff;
import bootstrap.host_file;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 length) on cpu from "KERNEL32.dll";

void write_section_relocations(read CoffBindingSource binding,u64 index,address output) on cpu {
    BindingForest forest=BindingForest(binding.nodes,0u64,binding.names_root,binding.imports_root);
    CoffSection section=section_at(binding.sections,index);
    u64 i=0u64;
    while(i<section.relocation_count){
        BindingRelocation value=relocation_at(binding.read_relocation,section.relocations,i);
        u64 target=bound_symbol(forest,binding.sections,value);
        u64 at=i*COFF_RELOCATION_RECORD_BYTES;
        le32(output,at,value.offset);le32(output,at+4u64,target);le16(output,at+8u64,u64(value.kind));
        i+=1u64;
    }
}

extern "C" void write_generated_name(read CoffBindingSource binding,u64 kind,u64 source,address output) on cpu {
    if(kind==1u64){
        section_symbol_name(BindingBytes(binding.module_name,binding.module_name_length),source,output);
    }else{
        BindingForest forest=BindingForest(binding.nodes,0u64,0u64,0u64);
        BindingKey key=node_at(forest,source).key;
        import_name(key.first,key.second,output);
    }
}

void write_layout(read CoffPlan plan,address output) on cpu {
    CoffInput input=plan.input;
    CoffLayout layout=plan.layout;
    CoffBindingSource binding=plan.binding;
    zero(output,0u64,20u64+40u64*input.section_count);
    le16(output,0u64,34404u64);le16(output,2u64,input.section_count);
    le32(output,8u64,layout.symbols);le32(output,12u64,layout.symbol_count);
    u64 strings=4u64;
    u64 i=0u64;
    while(i<input.section_count){
        CoffSection section=section_at(input.sections,i);
        u64 h=20u64+40u64*i;
        if(section.name_length<=8u64){
            copy(output,h,section.name,section.name_length);
        }else{
            put(output,h,47);
            u64 digit=h+1u64;
            u64 remaining=strings;
            while(remaining>=10u64){digit+=1u64;remaining/=10u64;}
            remaining=strings;
            while(digit>h){
                put(output,digit,u32(remaining%10u64)+48);
                digit-=1u64;remaining/=10u64;
            }
            copy(output,layout.strings+strings,section.name,section.name_length);
            strings+=section.name_length;
            put(output,layout.strings+strings,0);
            strings+=1u64;
        }
        le32(output,h+16u64,section.byte_length);le32(output,h+20u64,section.offset);
        le32(output,h+24u64,section.relocation_offset);
        u64 count=section.relocation_count;
        u64 at=section.relocation_offset;
        if(count>=65535u64){
            count=65535u64;
            le32(output,at,section.relocation_count+1u64);zero(output,at+4u64,6u64);at+=COFF_RELOCATION_RECORD_BYTES;
        }
        le16(output,h+32u64,count);le32(output,h+36u64,section.flags);
        if(section.relocation_count!=0u64){
            address destination=unsafe_address(address_bits(output)+at);
            write_section_relocations(binding,i,destination);
        }
        i+=1u64;
    }
    u64 at=layout.symbols;i=0u64;
    le32(output,layout.strings,layout.length-layout.strings);
    while(i<input.symbol_count){
        CoffSymbol symbol=symbol_at(input,i);
        zero(output,at,18u64);
        u64 name_offset=at;
        if(symbol.name_length>8u64){
            le32(output,at+4u64,strings);
            name_offset=layout.strings+strings;
            strings+=symbol.name_length;
            put(output,layout.strings+strings,0);
            strings+=1u64;
        }
        if(symbol.generated==0u64){
            copy(output,name_offset,symbol.name,symbol.name_length);
        }else{
            address destination=unsafe_address(address_bits(output)+name_offset);
            write_generated_name(binding,symbol.generated,symbol.source,destination);
        }
        le32(output,at+8u64,symbol.value);le16(output,at+12u64,symbol.section);
        if(symbol.function!=0u64){le16(output,at+14u64,32u64);}
        u32 storage=3;if(symbol.external!=0u64){storage=2;}put(output,at+16u64,storage);
        put(output,at+17u64,u32(symbol.auxiliary));at+=18u64;
        if(symbol.auxiliary!=0u64){
            CoffSection section=section_at(input.sections,symbol.section-1u64);
            zero(output,at,18u64);le32(output,at,section.byte_length);
            u64 count=section.relocation_count;if(count>65535u64){count=65535u64;}
            le16(output,at+4u64,count);le16(output,at+12u64,symbol.owner);
            u32 selection=1;if(symbol.owner!=0u64){selection=5;}put(output,at+14u64,selection);
            at+=18u64;
        }
        i+=1u64;
    }
}

void write_section_bytes(CoffSection section,address output) on cpu {
    if(section.body==address()){
        zero(output,section.offset,section.byte_length);
    }else{
        copy(output,section.offset,section.body,section.byte_length);
    }
}

extern "C" void write_native_sections(read CoffPlan plan,address output) on cpu {
    write_layout(plan,output);
    let input=plan.input;
    u64 i=0u64;
    while(i<input.section_count){
        let section=section_at(input.sections,i);
        if(section.offset!=0u64){write_section_bytes(section,output);}
        i+=1u64;
    }
}

extern "C" EntryObject write_entry_object(CoffPlan plan) on cpu {
    let length=plan.layout.length;
    let bytes=HeapAlloc(GetProcessHeap(),0,length);
    if(bytes==address()){return EntryObject(address(),0u64,6);}
    write_native_sections(plan,bytes);
    return EntryObject(bytes,length,0);
}

struct FlatCoffState {
    address definitions;
    u64 next_definition;
    HostBytes output;
    u32 alloc_failed;
};

extern "C" BindingDefinition flat_coff_definition(address ctx) on cpu {
    u64 index=unsafe_position<FlatCoffState>(ctx).next_definition;
    unsafe_position<FlatCoffState>(ctx).next_definition=index+1u64;
    return unsafe_position<BindingDefinition>(unsafe_address(
        address_bits(unsafe_position<FlatCoffState>(ctx).definitions)+index*size_of<BindingDefinition>()));
}

extern "C" void flat_coff_write(address ctx,CoffPlan plan) on cpu {
    let length=plan.layout.length;
    let bytes=HeapAlloc(GetProcessHeap(),0,length);
    if(bytes==address()){
        unsafe_position<FlatCoffState>(ctx).alloc_failed=1;
        return;
    }
    write_native_sections(plan,bytes);
    unsafe_position<FlatCoffState>(ctx).output=HostBytes(bytes,length,HostReadError(0,0));
}

extern "C" CoffEncoded encode_coff_bytes(BindingBytes name,address sections,u64 section_count,u64 bound_count,
    address definitions,u64 definition_count,cfn<BindingRelocation,address,u64> read_relocation,address imports) on cpu {
    FlatCoffState state=FlatCoffState(definitions,0u64,HostBytes(address(),0u64,HostReadError(0,0)),0);
    CoffSource source=CoffSource(name,sections,section_count,bound_count,definition_count,
        cfn<CoffSection,address>(),c_function(flat_coff_definition),read_relocation);
    CoffWork work=CoffWork(address_of(state),c_function(flat_coff_write),imports);
    u32 error=with_output(source,work);
    if(error!=0){return CoffEncoded(HostBytes(address(),0u64,HostReadError(0,0)),error);}
    if(state.alloc_failed!=0){return CoffEncoded(HostBytes(address(),0u64,HostReadError(0,0)),9);}
    return CoffEncoded(state.output,0);
}

struct FlatPlanState {
    address definitions;
    u64 next_definition;
    address context;
    cfn<void,address,address> consume;
};

extern "C" BindingDefinition flat_plan_definition(address ctx) on cpu {
    u64 index=unsafe_position<FlatPlanState>(ctx).next_definition;
    unsafe_position<FlatPlanState>(ctx).next_definition=index+1u64;
    return unsafe_position<BindingDefinition>(unsafe_address(
        address_bits(unsafe_position<FlatPlanState>(ctx).definitions)+index*size_of<BindingDefinition>()));
}

extern "C" void flat_plan_consume(address ctx,CoffPlan plan) on cpu {
    FlatPlanState state=unsafe_position<FlatPlanState>(ctx);
    if(state.consume!=cfn<void,address,address>()){
        state.consume(state.context,address_of(plan));
    }
}

extern "C" u32 with_flat_coff_plan(BindingBytes name,address sections,u64 section_count,u64 bound_count,
    address definitions,u64 definition_count,cfn<BindingRelocation,address,u64> read_relocation,
    address context,cfn<void,address,address> consume) on cpu requires nonzero(consume) {
    FlatPlanState state=FlatPlanState(definitions,0u64,context,consume);
    CoffSource source=CoffSource(name,sections,section_count,bound_count,definition_count,
        cfn<CoffSection,address>(),c_function(flat_plan_definition),read_relocation);
    CoffWork work=CoffWork(address_of(state),c_function(flat_plan_consume),address());
    return with_output(source,work);
}

extern "C" void host_headers(address output, u64 sections, u64 symbols, u64 cache_end, u64 cache_length) on cpu {
    le16(output, 2u64, sections);
    le32(output, 8u64, symbols);
    u64 section = 0u64;
    while (section < sections) {
        u64 field = 20u64 + 40u64 * section + 20u64;
        u64 end = field + 12u64;
        while (field < end) {
            u64 original = 0u64;
            u64 byte = 0u64;
            while (byte < 4u64) {
                original |= u64(unsafe_position<u8>(unsafe_address(address_bits(output) + field + byte))) << (byte * 8u64);
                byte += 1u64;
            }
            if (original != 0u64) {
                u64 removed = 40u64;
                if (original >= cache_end) { removed += cache_length; }
                le32(output, field, original - removed);
            }
            field += 4u64;
        }
        section += 1u64;
    }
}
