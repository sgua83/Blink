module bootstrap.call_aliases;
import bootstrap.fact_key;

bool incompatible(ArgumentInfo a,ArgumentInfo b) on cpu {
 return a.exclusive!=0||b.exclusive!=0
  ||(a.declared_dataset!=0&&a.value!=0)
  ||(b.declared_dataset!=0&&b.value!=0)
  ||(a.declared_dataset!=0&&b.declared_dataset!=0
    &&((a.atomic!=0&&b.atomic==0)||(b.atomic!=0&&a.atomic==0)))
  ||(a.value!=0&&a.owned_value!=0)||(b.value!=0&&b.owned_value!=0);
}
extern "C" u32 identities_overlap(IdentitySpan a,IdentitySpan b) on cpu {
 u64 i=0u64;
 while(i<a.count){
  address left=unsafe_address(address_bits(a.values)+i*size_of<NumericIdentity>());
  u64 j=0u64;
  while(j<b.count){
   address right=unsafe_address(address_bits(b.values)+j*size_of<NumericIdentity>());
   if(order_identity(left,right)==0){return 1;}
   j+=1u64;
  }
  i+=1u64;
 }
 return 0;
}
u32 overlaps(address context,u64 a,u64 b,ArgumentInfo first,ArgumentInfo second,AliasHost host) on cpu
 requires nonzero(host.stage)
 requires nonzero(host.stage_word)
 requires nonzero(host.place_overlap)
 requires nonzero(host.region)
 requires nonzero(host.region_word)
 requires nonzero(host.with_handles) {
 if(first.stage_dataset!=0||second.stage_dataset!=0){
  StageInfo left=host.stage(context,a);StageInfo right=host.stage(context,b);
  if(left.present!=0&&right.present!=0){
   if(left.binding!=right.binding){return 0;}
   u64 i=0u64;
   while(i<left.count){
    StageWord word=host.stage_word(context,a,i);u64 j=0u64;
    while(j<right.count){
     StageWord other=host.stage_word(context,b,j);
     if(word.start<other.end&&other.start<word.end){return 1;}
     j+=1u64;
    }
    i+=1u64;
   }
   return 0;
  }
 }
 if((first.reference!=0||second.reference!=0)&&host.place_overlap(context,a,b)!=0){return 1;}
 RegionInfo left=host.region(context,a);RegionInfo right=host.region(context,b);
 if(left.present!=0&&right.present!=0){
  if(identities_overlap(left.sources,right.sources)==0){return 0;}
  u64 i=0u64;
  while(i<left.words){
   u32 word=host.region_word(context,a,i);u64 j=0u64;
   while(j<right.words){
    if(word==host.region_word(context,b,j)){return 1;}
    j+=1u64;
   }
   i+=1u64;
  }
  return 0;
 }
 return host.with_handles(context,a,b,c_function(identities_overlap));
}
extern "C" u64 first_conflict(address context,u64 count,AliasHost host) on cpu
 requires nonzero(host.argument)
 requires nonzero(host.stage)
 requires nonzero(host.stage_word)
 requires nonzero(host.place_overlap)
 requires nonzero(host.region)
 requires nonzero(host.region_word)
 requires nonzero(host.with_handles) {
 u64 index=0u64;
 while(index<count){
  ArgumentInfo first=host.argument(context,index);u64 other=0u64;
  while(other<index){
   ArgumentInfo before=host.argument(context,other);
   if(incompatible(first,before)&&overlaps(context,index,other,first,before,host)!=0){return index;}
   other+=1u64;
  }
  index+=1u64;
 }
 return count;
}
