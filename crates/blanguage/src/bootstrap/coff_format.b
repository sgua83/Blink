module bootstrap.coff_format;
import bootstrap.bindings;

CoffSection section_at(address sections,u64 index) on cpu {
    return unsafe_position<CoffSection>(unsafe_address(address_bits(sections)+index*size_of<CoffSection>()));
}
void section_put(address sections,u64 index,CoffSection value) on cpu {
    unsafe_position<CoffSection>(unsafe_address(address_bits(sections)+index*size_of<CoffSection>()))=value;
}
CoffSymbol symbol_at(CoffInput input,u64 index) on cpu {
    return unsafe_position<CoffSymbol>(unsafe_address(address_bits(input.symbols)+index*SYMBOL_BYTES));
}
CoffLayout invalid(u32 code) on cpu {return CoffLayout(0u64,0u64,0u64,0u64,code);}

CoffLayout layout(CoffInput input) on cpu {
    if(input.section_count>65535u64){return invalid(1);}
    u64 at=20u64+40u64*input.section_count;
    u64 strings=4u64;
    u64 i=0u64;
    while(i<input.section_count){
        CoffSection section=section_at(input.sections,i);
        if(section.byte_length>4294967295u64){return invalid(2);}
        if(at>4294967295u64){return invalid(3);}
        if(section.name_length>8u64){
            // A section's slash-prefixed offset occupies at most seven decimal digits.
            if(strings>=10000000u64||section.name_length>=4294967295u64){return invalid(6);}
            strings+=section.name_length+1u64;
            if(strings>4294967295u64){return invalid(6);}
        }
        if(section.uninitialized!=0u64){
            section.offset=0u64;
            section.relocation_offset=0u64;
        }else{
            section.offset=at;at+=section.byte_length;
            if(at>4294967295u64){return invalid(3);}
            section.relocation_offset=at;
        }
        if(section.relocation_count>=4294967295u64){return invalid(4);}
        if(section.relocation_count>=65535u64){
            section.flags=section.flags|16777216u64;
            at+=COFF_RELOCATION_RECORD_BYTES;
        }
        at+=COFF_RELOCATION_RECORD_BYTES*section.relocation_count;
        section_put(input.sections,i,section);i+=1u64;
    }
    if(at>4294967295u64){return invalid(3);}
    u64 count=0u64;i=0u64;
    while(i<input.symbol_count){
        CoffSymbol symbol=symbol_at(input,i);
        count+=1u64+symbol.auxiliary;
        if(count>4294967295u64){return invalid(5);}
        if(symbol.name_length>8u64){
            if(symbol.name_length>4294967295u64){return invalid(6);}
            strings+=symbol.name_length+1u64;
            if(strings>4294967295u64){return invalid(6);}
        }
        i+=1u64;
    }
    u64 names=at+18u64*count;
    return CoffLayout(names+strings,at,names,count,0);
}
void put(address output,u64 at,u32 value) on cpu {
    unsafe_position<u8>(unsafe_address(address_bits(output)+at))=u8(value);
}
void le16(address output,u64 at,u64 value) on cpu {
    put(output,at,u32(value)&255);put(output,at+1u64,u32(value>>8u64)&255);
}
void le32(address output,u64 at,u64 value) on cpu {
    u64 i=0u64;
    while(i<4u64){put(output,at+i,u32(value>>(i*8u64))&255);i+=1u64;}
}
void zero(address output,u64 at,u64 length) on cpu {
    u64 i=0u64;
    while(i<length){unsafe_position<u8>(unsafe_address(address_bits(output)+at+i))=u8(0);i+=1u64;}
}
void copy(address output,u64 at,address bytes,u64 length) on cpu {
    u64 i=0u64;
    while(i<length){
        unsafe_position<u8>(unsafe_address(address_bits(output)+at+i))=unsafe_position<u8>(unsafe_address(address_bits(bytes)+i));
        i+=1u64;
    }
}
u8 name_byte(address name,u64 index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(name)+index));
}
extern "C" u32 needs_body(u64 flags,u64 relocation_count) on cpu {
    return u32((flags&128u64)!=0u64 && relocation_count!=0u64);
}

BindingRelocation relocation_at(cfn<BindingRelocation,address,u64> read_relocation,address relocations,u64 index) on cpu {
    if(read_relocation!=cfn<BindingRelocation,address,u64>()){
        return read_relocation(relocations,index);
    }
    address record=unsafe_address(address_bits(relocations)+index*size_of<BindingRelocation>());
    BindingRelocation value=unsafe_position<BindingRelocation>(record);
    if(value.target==u16(0)){
        value.name=BindingBytes(address_of(unsafe_position<BindingRelocation>(record).section),size_of<u64>());
        value.dll=BindingBytes(address_of(unsafe_position<BindingRelocation>(record).value),size_of<u32>());
    }
    return value;
}
BindingKey reference_key(BindingRelocation value) on cpu {
    if(value.target==u16(0)){return BindingKey(value.name,value.dll);}
    return BindingKey(value.name,BindingBytes(unsafe_address(0u64),0u64));
}

u64 bound_symbol(BindingForest forest,address sections,BindingRelocation value) on cpu {
    if(value.target==u16(0) && value.value==0){
        return section_at(sections,value.section).symbol;
    }
    if(value.target==u16(2)){
        return node_at(forest,find(forest,forest.imports,BindingKey(value.dll,value.name))).value;
    }
    return node_at(forest,find(forest,forest.names,reference_key(value))).value;
}

extern "C" u64 relocation_symbol(read CoffBindingSource binding,u64 index,u64 relocation) on cpu {
    BindingForest forest=BindingForest(binding.nodes,0u64,binding.names_root,binding.imports_root);
    CoffSection section=section_at(binding.sections,index);
    return bound_symbol(forest,binding.sections,relocation_at(binding.read_relocation,section.relocations,relocation));
}
