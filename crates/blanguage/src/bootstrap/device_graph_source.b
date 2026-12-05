module bootstrap.device_graph_source;
import bootstrap.device_batch;
import bootstrap.device_graph_layout;
import bootstrap.condition_required_evaluate;
import bootstrap.device_graph_rows;
import bootstrap.device_graph_members;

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
struct GraphPhysicalPlan { address scratch; DeviceFrontierBuffers memory; };
struct GraphExtent { u64 facts; u64 height; };
struct GraphMove { u32 after; u32 free_next; u32 free_begin; u32 free_count; };
GraphPhysicalPlan prepare_graph_buffers(address nodes,address plans,address jobs,
 u64 count,u32 names,u32 environment) on cpu {
 u64 extents_size=count*size_of<GraphExtent>();
 u64 levels_size=(count+2u64)*size_of<DeviceFrontierLevel>();
 u64 moves_size=count*size_of<GraphMove>();
 address scratch=graph_storage(extents_size+levels_size+moves_size+count);
 address levels=unsafe_address(address_bits(scratch)+extents_size);
 address moves=unsafe_address(address_bits(levels)+levels_size);
 address live=unsafe_address(address_bits(moves)+moves_size);
 return GraphPhysicalPlan(scratch,DeviceFrontierBuffers(nodes,scratch,plans,levels,jobs,moves,
  live,count,names,environment));
}
bool pack_source_graph(RequiredDeviceRound round,OpenSource request,address context,
 cfn<DeviceSourceBuffers,address,u64,u64,u64> allocate,address output) on cpu requires nonzero(allocate) {
 let source=request.owner;
 let atoms=request.atoms;
 SourceGraph owner=unsafe_position<SourceGraph>(source);
 let count=round.nodes.count;
 let memory=allocate(context,count,atoms,owner.names_count);
 let graph=memory.graph;
 let topology=memory.nodes;
 let atom_words=memory.atoms;
 let code_words=memory.codes;
 let root_words=memory.roots;
 let plan_words=memory.plans;
 let layer_words=memory.layers;
 let job_words=memory.jobs;
 let query=memory.query;
 unsafe_position<u32>(query)=u32(round.root);
 let encoded=encode_device_rows(address_of(round.nodes),round.environment,round.roots,source,memory);
 u32 environment=encoded.environment;
 u32 names=u32(owner.names_count);
 device_prune(topology,count,environment);
 if(graph_row<array<u32,6>>(topology,round.root)[2]<2){return false;}
 let envelope=device_fact_envelope(DeviceEnvelopeInput(atom_words,code_words,root_words,encoded.alternatives,
  u32(atoms),names));
 let physical=prepare_graph_buffers(topology,plan_words,job_words,count,names,environment);
 let placed=device_region_frontier_layout(physical.memory,envelope,round.root);
 if(placed.valid==0){
  graph_release(physical.scratch);
  return false;
 }
 u32 level=1;
 while(level<placed.levels){
  let item=graph_row<DeviceFrontierLevel>(physical.memory.levels,u64(level));
  unsafe_position<array<u32,2>>(graph_entry<array<u32,2>>(layer_words,u64(level-1)))=
   array<u32,2>(item.begin,item.count);
  level+=1;
 }
 graph_release(physical.scratch);
 let state=u64(4)*count;
 let work_words=state+u64(placed.class_words);
 let arena=u64(placed.facts)+u64(placed.projection);
 if(work_words>4294967295u64||arena>4294967295u64){
  return false;
 }
 unsafe_position<array<u32,15>>(graph)=array<u32,15>(u32(round.root),0,u32(count),0,names,
  0,0,u32(state),0,placed.facts,placed.facts,placed.projection,placed.root_facts,0,environment);
 let input=array<DeviceWords,5>(DeviceWords(graph,15u64),DeviceWords(topology,count*6u64),
  DeviceWords(atom_words,atoms*7u64),DeviceWords(code_words,encoded.codes*8u64),
  DeviceWords(root_words,owner.names_count));
 let capacity=array<u32,4>(1,u32(work_words),u32(arena),placed.root_facts);
 let work=DeviceBatchRequest(input,capacity,DeviceWords(plan_words,count*7u64),
  DeviceWords(layer_words,u64(placed.levels-1)*2u64),DeviceWords(job_words,u64(placed.jobs)),DeviceWords(query,1u64));
 unsafe_position<DeviceSourceGraph>(output)=DeviceSourceGraph(source,work,placed.widest);
 return true;
}


extern "C" bool prepare_device_source(RequiredDeviceRound round,address context,
 cfn<DeviceSourceBuffers,address,u64,u64,u64> allocate,address output) on cpu requires nonzero(allocate) {
 let request=open_source_graph(address_of(round.nodes),round.root,round.environment,round.roots);
 if(request.owner==address()){return false;}
 if(pack_source_graph(round,request,context,allocate,output)){return true;}
 release_device_source(request.owner);
 return false;
}

