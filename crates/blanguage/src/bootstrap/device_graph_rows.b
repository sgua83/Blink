module bootstrap.device_graph_rows;
import bootstrap.condition_required_evaluate;
import bootstrap.condition_required_facts;
import bootstrap.condition_index;
import bootstrap.device_condition_symbols;
import bootstrap.device_graph_members;
import bootstrap.ordered_tree;
import bootstrap.output_bindings;

address graph_entry<T>(address base,u64 index) on cpu {
 return unsafe_address(address_bits(base)+index*size_of<T>());
}
T graph_row<T>(address base,u64 index) on cpu {
 return unsafe_position<T>(graph_entry<T>(base,index));
}
u64 append_graph_nodes(address owner_of_atoms,RequiredDeviceRound round,SourceGraph owner,address nodes) on cpu {
 u64 alternatives=0u64;
 for(node_index in 0..u32(owner.nodes)){
  u64 index=u64(node_index);
  let node=condition_fields(round.nodes,index);
  let leaf=graph_row<RequiredValue>(owner.leaves,index);
  bool reached=graph_row<u8>(owner.reach,index)!=u8(0);
  u32 begin=u32(unsafe_position<SourceBuild>(owner_of_atoms).atoms_count);
  append_graph_atoms(owner_of_atoms,leaf.facts);
  u32 kind=(!reached||(node.kind==NodeKind::Facts&&leaf.facts==address()))?0:u32(node.kind);
  if(kind==3){alternatives+=1u64;}
  unsafe_position<array<u32,6>>(graph_entry<array<u32,6>>(nodes,index))=array<u32,6>(
   u32(node.first),u32(node.second),kind,begin,u32(unsafe_position<SourceBuild>(owner_of_atoms).atoms_count)-begin,0);
  unsafe_position<u8>(graph_entry<u8>(owner.reach,index))=u8(0);

 }
 return alternatives;
}
void append_graph_roots(address logical,address names,u64 count,address roots) on cpu {
 u64 index=0u64;
 while(index<count){
  let name=graph_row<address>(names,index);
  let root=find_output_binding(logical,name);
  unsafe_position<u32>(graph_entry<u32>(roots,index))=graph_name(names,count,root);
  index+=1u64;
 }
}


extern "C" EncodedDeviceRows encode_device_rows(
 RequiredDeviceRound round,address source,DeviceSourceBuffers memory) on cpu {
 let owner=unsafe_position<SourceGraph>(source);
 let empty=OrderedTree(address(),0u64,0u64,0u64);
 SourceBuild build=SourceBuild(owner.names,owner.code_source,memory.atoms,memory.codes,empty,empty,empty,
  owner.names_count,0u64,1u64);
 unsafe_position<array<u32,8>>(memory.codes)=array<u32,8>(0,0,0,0,0,ABSENT,ABSENT,ABSENT);
 append_graph_atoms(address_of(build),round.environment);
 u32 environment=u32(build.atoms_count);
 sort_graph_atoms(memory.atoms,build.atoms_count);
 let alternatives=append_graph_nodes(address_of(build),round,owner,memory.nodes);
 let codes=build.codes_count;
 unsafe_position<SourceGraph>(source).codes_count=codes;
 clear_graph_tables(address_of(build));
 append_graph_roots(round.roots,owner.names,owner.names_count,memory.roots);
 return EncodedDeviceRows(environment,alternatives,codes);
}
