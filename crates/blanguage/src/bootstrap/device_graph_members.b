module bootstrap.device_graph_members;
import blink.windows.native_rows;
import bootstrap.condition_index;
import bootstrap.device_condition_symbols;
import bootstrap.ordered_tree;
import bootstrap.output_bindings;

address graph_entry<T>(address base,u64 index) on cpu {
 return unsafe_address(address_bits(base)+index*size_of<T>());
}
void mark_source_live(ConditionNodes nodes,usize root,address live) on cpu {
 unsafe_position<u8>(graph_entry<u8>(live,root))=u8(1);
 usize at=root+1u64;
 while(at!=0u64){
  at-=1u64;
  if(unsafe_position<u8>(graph_entry<u8>(live,at))==u8(0)){continue;}
  let node=condition_fields(nodes,at);
  if(node.kind==NodeKind::Both||node.kind==NodeKind::Either){
   unsafe_position<u8>(graph_entry<u8>(live,node.first))=u8(1);
   unsafe_position<u8>(graph_entry<u8>(live,node.second))=u8(1);
  }
 }
}
u64 count_graph_atoms(ConditionNodes nodes,address environment,address live,u64 live_count) on cpu {
 u64 atoms=unsafe_position<OrderedTree>(environment).count;
 u64 index=0u64;
 while(index<live_count){
  if(unsafe_position<u8>(graph_entry<u8>(live,index))!=u8(0)){
   let node=condition_fields(nodes,index);
   if(node.kind==NodeKind::Facts){atoms+=unsafe_position<OrderedTree>(node.facts).count;}
  }
  index+=1u64;
 }
 return atoms;
}
extern "C" void release_device_source(address source) on cpu {
 free_bytes(source);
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
bool gather_source_graph(ConditionNodes nodes,address environment,address roots,address live,u64 live_count,address names,inout u64 count) on cpu {
 if(!gather_graph_names(environment,names,address_of(count))){return false;}
 u64 index=0u64;
 while(index<live_count){
  if(unsafe_position<u8>(graph_entry<u8>(live,index))!=u8(0)){
   let node=condition_fields(nodes,index);
   if(node.kind==NodeKind::Facts&&!gather_graph_names(node.facts,names,address_of(count))){return false;}
  }
  index+=1u64;
 }
 collect_root_names(roots,names,count);
 return true;
}

extern "C" OpenSource open_source_graph(address topology,usize root,address environment,address roots) on cpu {
 let nodes=unsafe_position<ConditionNodes>(topology);
 u64 count=nodes.count;
 if(count>1073741823u64||root>=count){return OpenSource(address(),0u64);}
 let selected=condition_fields(nodes,root);
 if(selected.kind==NodeKind::Impossible){return OpenSource(address(),0u64);}
 if(selected.kind==NodeKind::Facts&&(unsafe_position<OrderedTree>(selected.facts).count==0u64||
  unsafe_position<OrderedTree>(environment).count==0u64)){return OpenSource(address(),0u64);}
 u64 live_count=root+1u64;
 array<u8,256> small_live;
 address temp_live=live_count<=256u64 ? address_of(small_live[0]) : alloc_zeroed(live_count);
 if(live_count<=256u64){zero_bytes(temp_live,live_count);}
 mark_source_live(nodes,root,temp_live);
 let atoms=count_graph_atoms(nodes,environment,temp_live,live_count);
 let roots_count=unsafe_position<OrderedTree>(roots).count;
 if(atoms>=2147483648u64||roots_count>=2147483648u64){
  if(live_count>256u64){free_bytes(temp_live);}
  return OpenSource(address(),0u64);
 }
 u64 header_bytes=size_of<SourceGraph>();
 u64 names_bytes=(4u64*atoms+2u64*roots_count)*size_of<address>();
 u64 code_bytes=(atoms+1u64)*size_of<address>();
 let source=alloc_bytes(header_bytes+names_bytes+code_bytes+live_count);
 let names=unsafe_address(address_bits(source)+header_bytes);
 let code_source=unsafe_address(address_bits(names)+names_bytes);
 let live=unsafe_address(address_bits(code_source)+code_bytes);
 unsafe_position<address>(code_source)=address();
 copy_bytes(live,temp_live,live_count);
 if(live_count>256u64){free_bytes(temp_live);}
 unsafe_position<SourceGraph>(source)=SourceGraph(names,code_source,live,0u64,0u64,live_count);
 u64 incoming_names=0u64;
 if(!gather_source_graph(nodes,environment,roots,live,live_count,names,incoming_names)){
  release_device_source(source);
  return OpenSource(address(),0u64);
 }
 let names_count=unique_graph_names(names,incoming_names);
 if(names_count>=2147483648u64){
  release_device_source(source);
  return OpenSource(address(),0u64);
 }
 unsafe_position<SourceGraph>(source).names_count=names_count;
 return OpenSource(source,atoms);
}

