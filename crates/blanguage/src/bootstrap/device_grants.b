module bootstrap.device_grants;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address storage) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct GrantField { u64 begin; u64 end; };
struct GrantNumber { u64 value; bool valid; };
u32 grant_character(address text,u64 index) on cpu {
 return u32(unsafe_position<u8>(unsafe_address(address_bits(text)+index)));
}
u32 grant_hex(u32 value) on cpu {
 if(value>=48&&value<=57){return value-48;}
 if(value>=65&&value<=70){return value-55;}
 if(value>=97&&value<=102){return value-87;}
 return 16;
}
GrantNumber grant_number(address text,GrantField field) on cpu {
 u64 cursor=field.begin;
 u64 value=0u64;
 if(cursor<field.end&&grant_character(text,cursor)==43){cursor+=1u64;}
 if(cursor==field.end){return GrantNumber(0u64,false);}
 while(cursor<field.end){
  u32 digit=grant_character(text,cursor);
  if(digit<48||digit>57){return GrantNumber(0u64,false);}
  u64 part=u64(digit-48);
  if(value>(18446744073709551615u64-part)/10u64){return GrantNumber(0u64,false);}
  value=value*10u64+part;
  cursor+=1u64;
 }
 return GrantNumber(value,true);
}
bool grant_adapter(address text,GrantField field,inout DeviceGrant grant) on cpu {
 if(field.end-field.begin==32u64){
  bool hex=true;
  for(index in 0..16){
   u64 byte=field.begin+2u64*u64(index);
   u32 first=grant_hex(grant_character(text,byte));
   u32 last=grant_hex(grant_character(text,byte+1u64));
   if(first==16||last==16){hex=false;break;}
   grant.uuid[index]=u8(first*16+last);
  }
  if(hex){return true;}
 }
 let index=grant_number(text,field);
 if(!index.valid){return false;}
 grant.by_index=1;
 grant.index=index.value;
 return true;
}
u32 parse_device_grant(address text,GrantField specification,inout DeviceGrant grant) on cpu {
 u64 cursor=specification.begin;
 u64 start=cursor;
 u32 ordinal=0;
 while(cursor<specification.end&&grant_character(text,cursor)!=58){cursor+=1u64;}
 if(!grant_adapter(text,GrantField(start,cursor),grant)){return 2;}
 while(cursor<specification.end){
  cursor+=1u64;
  start=cursor;
  while(cursor<specification.end&&grant_character(text,cursor)!=58){cursor+=1u64;}
  ordinal+=1;
  if(ordinal>3){return 1;}
  if(start<cursor){
   let number=grant_number(text,GrantField(start,cursor));
   if(!number.valid){return 1;}
   if(ordinal==2){
    grant.bytes=number.value;
    grant.byte_limit=1;
   }else{
    if(number.value==0u64||number.value>4294967295u64){return 1;}
    if(ordinal==1){grant.steps=u32(number.value);}else{grant.lanes=u32(number.value);}
   }
  }
 }
 return 0;
}
bool is_none_grant(address text,u64 length) on cpu {
 return length==4u64 && grant_character(text,0u64)==110 && grant_character(text,1u64)==111
  && grant_character(text,2u64)==110 && grant_character(text,3u64)==101;
}
extern "C" DeviceGrantList parse_device_grants(address text,u64 length) on cpu {
 if(is_none_grant(text,length)){
  address empty=HeapAlloc(GetProcessHeap(),8,1u64);
  if(empty==address()){abort();}
  return DeviceGrantList(empty,0u64,0);
 }
 u64 count=1u64;
 u64 cursor=0u64;
 while(cursor<length){
  if(grant_character(text,cursor)==44){count+=1u64;}
  cursor+=1u64;
 }
 address grants=HeapAlloc(GetProcessHeap(),8,count*size_of<DeviceGrant>());
 if(grants==address()){abort();}
 cursor=0u64;
 u64 index=0u64;
 while(index<count){
  u64 start=cursor;
  while(cursor<length&&grant_character(text,cursor)!=44){cursor+=1u64;}
  address placed=unsafe_address(address_bits(grants)+index*size_of<DeviceGrant>());
  unsafe_position<DeviceGrant>(placed).lanes=16;
  u32 error=parse_device_grant(text,GrantField(start,cursor),unsafe_position<DeviceGrant>(placed));
  if(error!=0){
   HeapFree(GetProcessHeap(),0,grants);
   return DeviceGrantList(address(),0u64,error);
  }
  index+=1u64;
  cursor+=1u64;
 }
 return DeviceGrantList(grants,count,0);
}
extern "C" void release_device_grants(address grants) on cpu {
 HeapFree(GetProcessHeap(),0,grants);
}
