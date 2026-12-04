module bootstrap.coff_write;
import bootstrap.bindings;
import bootstrap.coff_format;
import bootstrap.archive;
import bootstrap.metadata;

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

struct EntryWriter {CoffPlan plan;address name;address bytes;bool listed;};

extern "C" ArchiveEntry entry_member(address context,address writer) on cpu {
    if(unsafe_position<EntryWriter>(context).listed){return ArchiveEntry(address(),0u64,0u64,0);}
    unsafe_position<EntryWriter>(context).listed=true;
    let input=unsafe_position<EntryWriter>(context).plan.input;
    u64 index=0u64;
    while(index<input.symbol_count){
        let symbol=symbol_at(input,index);
        if(symbol.external!=0u64 && symbol.section!=0u64){
            declare_symbol(writer,symbol.name,symbol.name_length);
        }
        index+=1u64;
    }
    return ArchiveEntry(unsafe_position<EntryWriter>(context).name,9u64,
        unsafe_position<EntryWriter>(context).plan.layout.length,1);
}

extern "C" address entry_archive_storage(address context,u64 length) on cpu {
    let bytes=HeapAlloc(GetProcessHeap(),0,length);
    unsafe_position<EntryWriter>(context).bytes=bytes;
    return bytes;
}

extern "C" void entry_archive_body(address context,address output) on cpu {
    write_native_sections(unsafe_position<EntryWriter>(context).plan,output);
}

extern "C" EntryArchive write_entry_archive(CoffPlan plan) on cpu {
    array<u8,9> member="entry.obj";
    EntryWriter writer=EntryWriter(plan,address_of(member[0]),address(),false);
    let result=write_archive(address_of(writer),c_function(entry_member),
        c_function(entry_archive_storage),c_function(entry_archive_body));
    return EntryArchive(writer.bytes,result.length,result.error);
}

extern "C" void write(read CoffPlan plan,address output,MetadataObjectHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.name) {
    write_layout(plan,output);
    let input=plan.input;
    u64 i=0u64;
    while(i<input.section_count){
        CoffSection section=section_at(input.sections,i);
        if(section.offset!=0u64){
            address destination=unsafe_address(address_bits(output)+section.offset);
            if(section.body_kind==1u64){
                bootstrap.metadata::encode(unsafe_position<MetadataInput>(section.body),destination,host);
            }else{
                write_section_bytes(section,output);
            }
        }
        i+=1u64;
    }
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
