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
