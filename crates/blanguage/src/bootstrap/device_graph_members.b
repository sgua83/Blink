module bootstrap.device_graph_members;
import bootstrap.condition_required;
import bootstrap.condition_index;
import bootstrap.device_condition_symbols;
import bootstrap.ordered_tree;
import bootstrap.output_bindings;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address storage) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

address graph_entry<T>(address base,u64 index) on cpu {
 return unsafe_address(address_bits(base)+index*size_of<T>());
}
T graph_row<T>(address base,u64 index) on cpu {
 return unsafe_position<T>(graph_entry<T>(base,index));
}
address graph_storage(u64 size) on cpu {
 let block=HeapAlloc(GetProcessHeap(),8,size);
 if(block==address()){abort();}
 return block;
}
void graph_release(address block) on cpu {
 HeapFree(GetProcessHeap(),0,block);
}
u64 mark_graph_leaves(RequiredDeviceRound round,address reach) on cpu {
 unsafe_position<u8>(graph_entry<u8>(reach,round.root))=u8(1);
 u64 count=unsafe_position<OrderedTree>(round.environment).count;
 u64 index=round.root+1u64;
 while(index>0u64){
  index-=1u64;
  if(graph_row<u8>(reach,index)!=u8(0)){
   let node=condition_fields(round.nodes,index);
   if(node.kind==NodeKind::Both||node.kind==NodeKind::Either){
    unsafe_position<u8>(graph_entry<u8>(reach,node.first))=u8(1);
    unsafe_position<u8>(graph_entry<u8>(reach,node.second))=u8(1);
   }else if(node.kind==NodeKind::Facts){
    count+=unsafe_position<OrderedTree>(node.facts).count;
   }
  }
 }
 return count;
}
extern "C" void release_device_source(address source) on cpu {
 let graph=unsafe_position<SourceGraph>(source);
 if(graph.names!=address()){graph_release(graph.names);}
 if(graph.code_source!=address()){graph_release(graph.code_source);}
 graph_release(graph.reach);
 graph_release(source);
}
void collect_root_names(address roots,address names,inout u64 count) on cpu {
 u64 cursor=0u64;
 while(true){
  let pair=next_output_binding(roots,address_of(cursor));
  if(pair.source==address()){break;}
  unsafe_position<address>(graph_entry<address>(names,count))=pair.source;
  unsafe_position<address>(graph_entry<address>(names,count+1u64))=pair.target;
  count+=2u64;
 }
}
bool gather_source_graph(RequiredDeviceRound round,SourceGraph owner,inout u64 count) on cpu {
 if(!gather_graph_names(round.environment,owner.names,address_of(count))){return false;}
 u64 index=0u64;
 while(index<owner.nodes){
  if(graph_row<u8>(owner.reach,index)!=u8(0)){
   let node=condition_fields(round.nodes,index);
   if(node.kind==NodeKind::Facts&&!gather_graph_names(node.facts,owner.names,address_of(count))){return false;}
  }
  index+=1u64;
 }
 collect_root_names(round.roots,owner.names,count);
 return true;
}

extern "C" OpenSource open_source_graph(RequiredDeviceRound round) on cpu {
 u64 count=round.nodes.count;
 if(count>1073741823u64){return OpenSource(address(),0u64);}
 address source=graph_storage(size_of<SourceGraph>());
 let live=graph_storage(count);
 SourceGraph owner=SourceGraph(live,address(),address(),count,0u64,0u64);
 unsafe_position<SourceGraph>(source)=owner;
 let atoms=mark_graph_leaves(round,live);
 let roots_count=unsafe_position<OrderedTree>(round.roots).count;
 if(atoms>=2147483648u64||roots_count>=2147483648u64){
  release_device_source(source);
  return OpenSource(address(),0u64);
 }
 owner.names=graph_storage((4u64*atoms+2u64*roots_count)*size_of<address>());
 owner.code_source=graph_storage((atoms+1u64)*size_of<address>());
 unsafe_position<SourceGraph>(source)=owner;
 u64 incoming_names=0u64;
 if(!gather_source_graph(round,owner,incoming_names)){
  release_device_source(source);
  return OpenSource(address(),0u64);
 }
 let names_count=unique_graph_names(owner.names,incoming_names);
 if(names_count>=2147483648u64){
  release_device_source(source);
  return OpenSource(address(),0u64);
 }
 unsafe_position<SourceGraph>(source).names_count=names_count;
 return OpenSource(source,atoms);
}

