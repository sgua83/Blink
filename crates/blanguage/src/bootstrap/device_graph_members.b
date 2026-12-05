module bootstrap.device_graph_members;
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
address graph_storage(u64 size) on cpu {
 let block=HeapAlloc(GetProcessHeap(),8,size);
 if(block==address()){abort();}
 return block;
}
void graph_release(address block) on cpu {
 HeapFree(GetProcessHeap(),0,block);
}
u64 count_graph_atoms(ConditionNodes nodes,address environment) on cpu {
 u64 atoms=unsafe_position<OrderedTree>(environment).count;
 u64 index=0u64;
 while(index<nodes.count){
  let node=condition_fields(nodes,index);
  if(node.kind==NodeKind::Facts){atoms+=unsafe_position<OrderedTree>(node.facts).count;}
  index+=1u64;
 }
 return atoms;
}
extern "C" void release_device_source(address source) on cpu {
 let graph=unsafe_position<SourceGraph>(source);
 if(graph.names!=address()){graph_release(graph.names);}
 if(graph.code_source!=address()){graph_release(graph.code_source);}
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
bool gather_source_graph(ConditionNodes nodes,address environment,address roots,address names,inout u64 count) on cpu {
 if(!gather_graph_names(environment,names,address_of(count))){return false;}
 u64 index=0u64;
 while(index<nodes.count){
  let node=condition_fields(nodes,index);
  if(node.kind==NodeKind::Facts&&!gather_graph_names(node.facts,names,address_of(count))){return false;}
  index+=1u64;
 }
 collect_root_names(roots,names,count);
 return true;
}

extern "C" OpenSource open_source_graph(address topology,usize root,address environment,address roots) on cpu {
 let nodes=unsafe_position<ConditionNodes>(topology);
 u64 count=nodes.count;
 if(count>1073741823u64){return OpenSource(address(),0u64);}
 let selected=condition_fields(nodes,root);
 if(selected.kind==NodeKind::Impossible){return OpenSource(address(),0u64);}
 if(selected.kind==NodeKind::Facts&&(unsafe_position<OrderedTree>(selected.facts).count==0u64||
  unsafe_position<OrderedTree>(environment).count==0u64)){return OpenSource(address(),0u64);}
 // The graph is sealed from this one root. Canonical numbering has already selected its descendants.
 let atoms=count_graph_atoms(nodes,environment);
 let roots_count=unsafe_position<OrderedTree>(roots).count;
 if(atoms>=2147483648u64||roots_count>=2147483648u64){return OpenSource(address(),0u64);}
 let source=graph_storage(size_of<SourceGraph>());
 let names=graph_storage((4u64*atoms+2u64*roots_count)*size_of<address>());
 let code_source=graph_storage((atoms+1u64)*size_of<address>());
 let owner=SourceGraph(names,code_source,0u64,0u64);
 unsafe_position<SourceGraph>(source)=owner;
 u64 incoming_names=0u64;
 if(!gather_source_graph(nodes,environment,roots,names,incoming_names)){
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

