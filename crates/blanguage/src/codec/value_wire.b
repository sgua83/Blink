module codec.value_wire;

void byte(u8 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
 append(output,address_of(value),1u64);
}

void word(u32 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
 array<u8,4> bytes;
 bytes[0]=u8(value);bytes[1]=u8(value>>8);bytes[2]=u8(value>>16);bytes[3]=u8(value>>24);
 append(output,address_of(bytes[0]),4u64);
}

void wide(u64 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
 array<u8,8> bytes;
 bytes[0]=u8(value);bytes[1]=u8(value>>8);bytes[2]=u8(value>>16);bytes[3]=u8(value>>24);
 bytes[4]=u8(value>>32);bytes[5]=u8(value>>40);bytes[6]=u8(value>>48);bytes[7]=u8(value>>56);
 append(output,address_of(bytes[0]),8u64);
}

ReadBytes take_bytes(Bytes input,inout u64 position,u64 size) on cpu {
 if(size>0xffffffffffffffffu64-position){return ReadBytes(Bytes(address(),0u64),ReadStatus::Overflow);}
 u64 end=position+size;
 if(end>input.count){return ReadBytes(Bytes(address(),0u64),ReadStatus::Truncated);}
 Bytes value=Bytes(unsafe_address(address_bits(input.data)+position),size);position=end;
 return ReadBytes(value,ReadStatus::Success);
}

ReadValue fixed_value(Bytes input,inout u64 position,u32 bytes) on cpu requires range(bytes,1,8) {
 ReadBytes part=take_bytes(input,position,u64(bytes));
 if(part.status!=ReadStatus::Success){return ReadValue(0u64,part.status);}
 u64 value=0u64;u32 index=0;
 while(index<bytes){value|=u64(unsafe_position<u8>(unsafe_address(address_bits(part.value.data)+u64(index))))<<(u64(index)*8u64);index+=1;}
 return ReadValue(value,ReadStatus::Success);
}

ReadValue read_boolean(Bytes input,inout u64 position) on cpu {
 ReadValue value=fixed_value(input,position,1);
 if(value.status!=ReadStatus::Success){return value;}
 if(value.value>1u64){return ReadValue(0u64,ReadStatus::Boolean);}
 return value;
}

ReadBytes counted_bytes(Bytes input,inout u64 position) on cpu {
 ReadValue size=fixed_value(input,position,8);
 if(size.status!=ReadStatus::Success){return ReadBytes(Bytes(address(),0u64),size.status);}
 return take_bytes(input,position,size.value);
}

ReadScalar read_scalar(Bytes input,inout u64 position) on cpu {
 ReadValue value=fixed_value(input,position,4);
 if(value.status!=ReadStatus::Success){return ReadScalar(BuiltinScalar::F32,value.status);}
 if(value.value==0u64){return ReadScalar(BuiltinScalar::F32,ReadStatus::Success);}
 if(value.value==1u64){return ReadScalar(BuiltinScalar::U32,ReadStatus::Success);}
 if(value.value==2u64){return ReadScalar(BuiltinScalar::I32,ReadStatus::Success);}
 if(value.value==3u64){return ReadScalar(BuiltinScalar::Bool,ReadStatus::Success);}
 if(value.value==4u64){return ReadScalar(BuiltinScalar::U64,ReadStatus::Success);}
 if(value.value==5u64){return ReadScalar(BuiltinScalar::I64,ReadStatus::Success);}
 if(value.value==6u64){return ReadScalar(BuiltinScalar::F64,ReadStatus::Success);}
 if(value.value==7u64){return ReadScalar(BuiltinScalar::U8,ReadStatus::Success);}
 if(value.value==8u64){return ReadScalar(BuiltinScalar::I8,ReadStatus::Success);}
 if(value.value==9u64){return ReadScalar(BuiltinScalar::U16,ReadStatus::Success);}
 if(value.value==10u64){return ReadScalar(BuiltinScalar::I16,ReadStatus::Success);}
 return ReadScalar(BuiltinScalar::F32,ReadStatus::Scalar);
}

ReadStatus read_contract_flag(Bytes input,inout u64 position,inout u8 output) on cpu {
    let value = read_boolean(input,position);
    output = u8(value.value);
    return value.status;
}

SubgroupCapabilities empty_subgroup_capabilities() on cpu {
    u8 zero = u8(0);
    return SubgroupCapabilities(zero,zero,zero,zero,zero,zero,zero);
}

DeviceRequirements empty_device_requirements() on cpu {
    u8 zero = u8(0);
    return DeviceRequirements(zero,zero,zero,zero,zero,zero,zero,zero,zero,zero,zero,zero,
        empty_subgroup_capabilities());
}

extern "C" void contract_write_subgroup_capabilities(read SubgroupCapabilities value,address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    byte(value.basic,output,append);
    byte(value.vote,output,append);
    byte(value.arithmetic,output,append);
    byte(value.ballot,output,append);
    byte(value.shuffle,output,append);
    byte(value.shuffle_relative,output,append);
    byte(value.extended_types,output,append);
}

extern "C" ReadStatus contract_read_subgroup_capabilities(Bytes input,inout u64 position,inout SubgroupCapabilities output) on cpu {
    SubgroupCapabilities value = empty_subgroup_capabilities();
    ReadStatus status = read_contract_flag(input,position,value.basic);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.vote);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.arithmetic);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.ballot);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.shuffle);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.shuffle_relative);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.extended_types);
    if (status != ReadStatus::Success) { return status; }
    output = value;
    return ReadStatus::Success;
}

extern "C" void union_device_requirements(inout DeviceRequirements existing, read DeviceRequirements required) on cpu {
    existing.ray_query |= required.ray_query;
    existing.float64 |= required.float64;
    existing.integer8 |= required.integer8;
    existing.integer16 |= required.integer16;
    existing.atomic64 |= required.atomic64;
    existing.shared_atomic64 |= required.shared_atomic64;
    existing.float32_preserve |= required.float32_preserve;
    existing.float64_preserve |= required.float64_preserve;
    existing.sorting |= required.sorting;
    existing.maximal_reconvergence |= required.maximal_reconvergence;
    existing.texture_indexing |= required.texture_indexing;
    existing.position_fetch |= required.position_fetch;
    existing.subgroup.basic |= required.subgroup.basic;
    existing.subgroup.vote |= required.subgroup.vote;
    existing.subgroup.arithmetic |= required.subgroup.arithmetic;
    existing.subgroup.ballot |= required.subgroup.ballot;
    existing.subgroup.shuffle |= required.subgroup.shuffle;
    existing.subgroup.shuffle_relative |= required.subgroup.shuffle_relative;
    existing.subgroup.extended_types |= required.subgroup.extended_types;
}

extern "C" void contract_write_device_requirements(read DeviceRequirements value,address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    byte(value.ray_query,output,append);
    byte(value.float64,output,append);
    byte(value.integer8,output,append);
    byte(value.integer16,output,append);
    byte(value.atomic64,output,append);
    byte(value.shared_atomic64,output,append);
    byte(value.float32_preserve,output,append);
    byte(value.float64_preserve,output,append);
    byte(value.sorting,output,append);
    byte(value.maximal_reconvergence,output,append);
    byte(value.texture_indexing,output,append);
    byte(value.position_fetch,output,append);
    contract_write_subgroup_capabilities(value.subgroup,output,append);
}

extern "C" ReadStatus contract_read_device_requirements(Bytes input,inout u64 position,inout DeviceRequirements output) on cpu {
    DeviceRequirements value = empty_device_requirements();
    ReadStatus status = read_contract_flag(input,position,value.ray_query);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.float64);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.integer8);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.integer16);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.atomic64);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.shared_atomic64);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.float32_preserve);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.float64_preserve);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.sorting);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.maximal_reconvergence);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.texture_indexing);
    if (status != ReadStatus::Success) { return status; }
    status = read_contract_flag(input,position,value.position_fetch);
    if (status != ReadStatus::Success) { return status; }
    status = contract_read_subgroup_capabilities(input,position,value.subgroup);
    if (status != ReadStatus::Success) { return status; }
    output = value;
    return ReadStatus::Success;
}
