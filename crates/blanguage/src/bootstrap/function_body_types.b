module bootstrap.function_body_types;

address binding_at(address base,u64 offset) on cpu {return unsafe_address(address_bits(base)+offset);}
T binding_node<T>(address nodes,u64 offset) on cpu {return unsafe_position<T>(binding_at(nodes,offset));}
u64 binding_member(address nodes,Slice list,u64 index) on cpu {return binding_node<u64>(nodes,list.offset+index*8u64);}
bool binding_name(address source,address stored,Text text,address name,u64 length) on cpu {
 if(text.range.end-text.range.start!=length){return false;}address bytes=binding_at(text.kind==0 ? source : stored,text.range.start);u64 i=0u64;
 while(i<length){if(unsafe_position<u8>(binding_at(bytes,i))!=unsafe_position<u8>(binding_at(name,i))){return false;}i+=1u64;}return true;
}
bool seek_same_name(SeekName requested,SeekName current) on cpu {
 if(requested.length!=current.length){return false;}u64 index=0u64;
 while(index<requested.length){if(unsafe_position<u8>(unsafe_address(address_bits(requested.data)+index))!=unsafe_position<u8>(unsafe_address(address_bits(current.data)+index))){return false;}index+=1u64;}return true;
}
bool numeric_readable(u32 access) on cpu {return access==1||access==3;}
