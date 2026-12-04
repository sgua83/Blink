module bootstrap.shader_requirements;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.names;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

const u32 HEAP_GENERATE_EXCEPTIONS=4;

CodeRequirements stage_code_requirements(
 Node operation,ShaderInstructions code,Span registers,Host host,CodeRequirements facts,CodeQuery query) on cpu
 requires nonzero(host.inspect) {
 CodeRequirements current=facts;
 if(current.remaining_floats!=0) {
  current.remaining_floats=float_operation_remaining(host.inspect(operation),current.remaining_floats,host);
 }
 for (part in 0..4) {
  current=code_requirements(code.parts[part],registers,host,current,query);
 }
 return current;
}

extern "C" ShaderCodeRequirements shader_code_requirements(
 Node operation,ShaderInstructions code,Span registers,u32 requested,bool subgroups,Host host) on cpu
 requires nonzero(host.inspect) {
 CodeRequirements initial=CodeRequirements(0,0,requested);
 CodeQuery query=subgroups ? CodeQuery::Shader : CodeQuery::Atomics;
 CodeRequirements facts=stage_code_requirements(operation,code,registers,host,initial,query);
 u32 used=facts.subgroup;
 ShaderSubgroups uses=ShaderSubgroups(subgroup_flags(used),used&SUBGROUP_BUILTINS,
  u32((used&SUBGROUP_APPEND)!=0));
 return ShaderCodeRequirements(uses,facts.atomic64,requested^facts.remaining_floats);
}
const u32 RAY_QUERY_WORDS=u32(size_of<RayQuery>()/size_of<u64>());

extern "C" address resize_ray_memory(address current,usize former,usize bytes) on cpu {
 handle heap=GetProcessHeap();
 return current==address() ? HeapAlloc(heap,HEAP_GENERATE_EXCEPTIONS,bytes)
     : HeapReAlloc(heap,HEAP_GENERATE_EXCEPTIONS,current,bytes);
}

extern "C" void release_ray_queries(address rows) on cpu {
 if(rows!=address()){HeapFree(GetProcessHeap(),0,rows);}
}

extern "C" void release_ray_memory(address rows,usize bytes) on cpu {
 release_ray_queries(rows);
}

extern "C" bool ray_query_before(address left,address right,address context) on cpu {
 RayQuery a=unsafe_position<RayQuery>(left);
 RayQuery b=unsafe_position<RayQuery>(right);
 return a.result==b.result ? a.ordinal<b.ordinal : a.result<b.result;
}

extern "C" ShaderRayQueries shader_ray_queries(RayCode code,Host source) on cpu
 requires nonzero(source.inspect) {
 let memory=RayMemory(c_function(resize_ray_memory),c_function(release_ray_memory));
 let usage=shader_ray_usage(code,source,memory);
 sort_rows<array<u64,RAY_QUERY_WORDS>>(usage.rows.data,usage.rows.count,address(),c_function(ray_query_before));
 return ShaderRayQueries(Span(usage.rows.data,usage.rows.count,usage.rows.stride),usage.position_fetch);
}

const u32 N_BUFFER=20;
void numeric_scalar(inout NumericRequirements flags,u32 scalar,bool code) on cpu {
 if(code && scalar==6){flags.float64=1;}
 if(scalar==7 || scalar==8){flags.integer8=1;}
 if(scalar==9 || scalar==10){flags.integer16=1;}
}
void numeric_components(inout NumericRequirements flags,Span components,bool code,Host host) on cpu
 requires nonzero(host.inspect) {
 usize index=0u64;
 while(index<components.count) {
  View component=host.inspect(node_at(components,index,N_COMPONENT));
  numeric_scalar(flags,u32(component.c),code);index+=1u64;
 }
}
extern "C" void numeric_local_scalar(address context,u32 scalar) on cpu {
 NumericRequirements flags=unsafe_position<NumericRequirements>(context);
 numeric_scalar(flags,scalar,true);
 unsafe_position<NumericRequirements>(context)=flags;
}
void numeric_code(inout NumericRequirements flags,View value,RequirementHost host) on cpu
 requires nonzero(host.registers.inspect) requires nonzero(host.locals) {
 usize index=0u64;
 while(index<value.second.count) {
  View scalar=host.registers.inspect(node_at(value.second,index,N_SCALAR));
  numeric_scalar(flags,scalar.tag,true);index+=1u64;
 }
 host.locals(unsafe_address(u64(value.c)),address_of(flags),c_function(numeric_local_scalar));
}
extern "C" ProgramRequirements program_requirements(
 Span stages,Span buffers,Span uniforms,u32 requested,ProgramQuery query,RequirementHost host) on cpu
 requires nonzero(host.registers.inspect) requires nonzero(host.locals) {
 NumericRequirements flags=NumericRequirements(0,0,0);
 CodeRequirements code=CodeRequirements(0,0,requested);
 DeviceSlotNeeds slots=DeviceSlotNeeds(false,false,false,false);
 bool collect_slots=query!=ProgramQuery::Requirements;
 bool full=query!=ProgramQuery::Shader;
 u32 sorting=0;
 usize index=0u64;
 while(index<buffers.count) {
  View buffer=host.registers.inspect(node_at(buffers,index,N_BUFFER));
  numeric_components(flags,buffer.first,false,host.registers);
  index+=1u64;
 }
 index=0u64;
 while(index<uniforms.count) {
  View uniform=host.registers.inspect(node_at(uniforms,index,N_UNIFORM));
  numeric_components(flags,uniform.first,false,host.registers);
  index+=1u64;
 }
 index=0u64;
 while(index<stages.count) {
  View stage=host.registers.inspect(node_at(stages,index,N_STAGE));
  View operation=host.registers.inspect(stage.left);
  numeric_code(flags,stage,host);
  if(operation.tag==1 || operation.tag==5 || operation.tag==6) {
   numeric_components(flags,operation.first,true,host.registers);
  }else if(operation.tag==2 || operation.tag==3 || operation.tag==4) {
   View custom=host.registers.inspect(operation.left);
   numeric_code(flags,host.registers.inspect(custom.left),host);
   numeric_code(flags,host.registers.inspect(custom.right),host);
   usize project=0u64;
   while(project<custom.first.count) {
    numeric_code(flags,host.registers.inspect(node_at(custom.first,project,N_VALUE_CODE)),host);
    project+=1u64;
   }
  }
  if(collect_slots) { record_device_slots(slots,stage,operation); }
  if(full) {
   code.remaining_floats=float_operation_remaining(operation,code.remaining_floats,host.registers);
   code=code_requirements(stage.first,stage.second,host.registers,code,CodeQuery::Program);
   sorting|=u32(sorting_operation(operation));
  }
  index+=1u64;
 }
 ExecutionBuffers layout=collect_slots ? finish_device_slots(slots,buffers.count) : ExecutionBuffers(0u64,0u64);
 return ProgramRequirements(subgroup_flags(code.subgroup),code.atomic64,requested^code.remaining_floats,
  u32((code.subgroup&SUBGROUP_APPEND)!=0),flags,sorting,layout);
}

const u32 N_PAGE_BUFFER=28;
const u32 N_PAGE_VARIANT=30;
const u32 N_PAGE_FIELD=31;

bool page_type_fits(Node source,u32 bytes,Host host) on cpu requires nonzero(host.inspect) {
 View value=host.inspect(source);
 Span children=value.first;
 u32 kind=N_PAGE_VARIANT;
 if(children.count==0u64) {
  if(value.tag==1){return value.a<=usize(bytes);}
  if(value.tag==2){return value.b==0u64 || page_type_fits(value.left,bytes,host);}
  children=value.second;
  kind=N_PAGE_FIELD;
 }
 usize index=0u64;
 while(index<children.count) {
  View child=host.inspect(node_at(children,index,kind));
  if(!page_type_fits(child.left,bytes,host)){return false;}
  index+=1u64;
 }
 return true;
}

extern "C" u32 shader_pages_fit(Span buffers,u32 bytes,Host host) on cpu requires nonzero(host.inspect) {
 usize index=0u64;
 while(index<buffers.count) {
  View buffer=host.inspect(node_at(buffers,index,N_PAGE_BUFFER));
  if(buffer.a>usize(bytes) || !page_type_fits(buffer.left,bytes,host)){return 0;}
  index+=1u64;
 }
 return 1;
}
