module bootstrap.device_graph_results;
import blink.windows.native_rows;
import bootstrap.device_graph_members;
import bootstrap.device_condition_symbols;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

address graph_entry<T>(address base,u64 index) on cpu {
 return unsafe_address(address_bits(base)+index*size_of<T>());
}
T graph_row<T>(address base,u64 index) on cpu {
 return unsafe_position<T>(graph_entry<T>(base,index));
}
u32 decode_device_row(SourceGraph graph,array<u32,7> row,address key) on cpu {
 if(u64(row[0])>=graph.names_count){return 1;}
 if(row[1]!=ABSENT&&u64(row[1])>=graph.names_count){return 2;}
 FactView fact=FactView(1,FactKind::Equal,address(),address(),address(),address(),0u64,0u64,0,0);
 IndexDomainKey domain;
 if(row[2]>=INLINE_CODE){
  u32 scalar=row[2]-INLINE_CODE;
  if(!valid_graph_scalar(scalar)){return 3;}
  u64 mask=u64(row[3])|(u64(row[4])<<32);
  u64 value=u64(row[5])|(u64(row[6])<<32);
  write_scope_known_bits(address_of(domain),u8(scalar),mask,value);
  fact.kind=FactKind::Index;
  fact.payload=address_of(domain);
 }else if(row[2]!=0){
  if(u64(row[2])>=graph.codes_count){return 4;}
  let source=graph_row<address>(graph.code_source,u64(row[2]));
  fact=read_fact_fields(source);
 }
 fact.first=graph_row<address>(graph.names,u64(row[0]));
 fact.second=row[1]==ABSENT?address():graph_row<address>(graph.names,u64(row[1]));
 if(fact.second==address()&&(fact.kind==FactKind::Equal||fact.kind==FactKind::Below||
    fact.kind==FactKind::NotEqual)){return 5;}
 materialize_fact(fact,key);
 return 0;
}
extern "C" u32 restore_device_source(address owner,address rows,u64 count,address output) on cpu {
 if(count==0u64){return 0;}
 let graph=unsafe_position<SourceGraph>(owner);
 if(count<=4u64||unsafe_position<OrderedTree>(output).count!=0u64){
  u64 index=0u64;
  while(index<count){
   let row=graph_row<array<u32,7>>(rows,index);
   let key=fact_tree_prepare_key(output);
   let status=decode_device_row(graph,row,key);
   if(status!=0){return status;}
   if(fact_tree_insert(output,key)==0){return 6;}
   index+=1u64;
  }
  return 0;
 }
 let stride=size_of<FactKey>();
 let keys=alloc_bytes(count*stride);
 u64 index=0u64;
 while(index<count){
  let row=graph_row<array<u32,7>>(rows,index);
  let key=unsafe_address(address_bits(keys)+index*stride);
  let status=decode_device_row(graph,row,key);
  if(status!=0){
   free_bytes(keys);
   return status;
  }
  index+=1u64;
 }
 FactSlice slice=FactSlice(keys,count,count);
 fact_slice_sort_unique(address_of(slice));
 if(unsafe_position<FactSlice>(address_of(slice)).count!=count){
  free_bytes(keys);
  return 6;
 }
 fact_tree_from_sorted_slice(address_of(slice),output);
 free_bytes(keys);
 return 0;
}
