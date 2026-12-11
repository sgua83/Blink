module bootstrap.shader_requirements;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.names;
import blink.windows.native_rows;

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

extern "C" void release_ray_queries(address rows) on cpu {
 free_bytes(rows);
}

extern "C" bool ray_query_before(address left,address right,address context) on cpu {
 RayQuery a=unsafe_position<RayQuery>(left);
 RayQuery b=unsafe_position<RayQuery>(right);
 return a.result==b.result ? a.ordinal<b.ordinal : a.result<b.result;
}

extern "C" ShaderRayQueries shader_ray_queries(RayCode code,Host source) on cpu
 requires nonzero(source.inspect) {
 let usage=shader_ray_usage(code,source);
 sort_rows<array<u64,RAY_QUERY_WORDS>>(usage.rows.data,usage.rows.count,address(),c_function(ray_query_before));
 return ShaderRayQueries(Span(usage.rows.data,usage.rows.count,usage.rows.stride),usage.position_fetch);
}

struct NumericRequirements { u32 float64; u32 integer8; u32 integer16; };
struct DeviceReqOut {
 u8 ray_query; u8 float64; u8 integer8; u8 integer16; u8 atomic64; u8 shared_atomic64;
 u8 float32_preserve; u8 float64_preserve; u8 sorting; u8 maximal_reconvergence;
 u8 texture_indexing; u8 position_fetch;
 u8 basic; u8 vote; u8 arithmetic; u8 ballot; u8 shuffle; u8 shuffle_relative; u8 extended_types;
};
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
void numeric_code(inout NumericRequirements flags,View value,Host registers,
 cfn<void,address,address,cfn<void,address,u32>> locals) on cpu
 requires nonzero(registers.inspect) requires nonzero(locals) {
 usize index=0u64;
 while(index<value.second.count) {
  View scalar=registers.inspect(node_at(value.second,index,N_SCALAR));
  numeric_scalar(flags,scalar.tag,true);index+=1u64;
 }
 locals(unsafe_address(u64(value.c)),address_of(flags),c_function(numeric_local_scalar));
}
extern "C" ExecutionBuffers program_requirements(
 Span stages,Span buffers,Span uniforms,u32 requested,u32 query,
 Host registers,cfn<void,address,address,cfn<void,address,u32>> locals,
 address out_requirements) on cpu
 requires nonzero(registers.inspect) requires nonzero(locals) {
 NumericRequirements flags=NumericRequirements(0,0,0);
 CodeRequirements code=CodeRequirements(0,0,requested);
 DeviceSlotNeeds slots=DeviceSlotNeeds(false,false,false,false);
 bool collect_slots=query!=0;
 bool full=query!=2;
 u32 sorting=0;
 usize index=0u64;
 while(index<buffers.count) {
  View buffer=registers.inspect(node_at(buffers,index,N_BUFFER));
  numeric_components(flags,buffer.first,false,registers);
  index+=1u64;
 }
 index=0u64;
 while(index<uniforms.count) {
  View uniform=registers.inspect(node_at(uniforms,index,N_UNIFORM));
  numeric_components(flags,uniform.first,false,registers);
  index+=1u64;
 }
 index=0u64;
 while(index<stages.count) {
  View stage=registers.inspect(node_at(stages,index,N_STAGE));
  View operation=registers.inspect(stage.left);
  numeric_code(flags,stage,registers,locals);
  if(operation.tag==1 || operation.tag==5 || operation.tag==6) {
   numeric_components(flags,operation.first,true,registers);
  }else if(operation.tag==2 || operation.tag==3 || operation.tag==4) {
   View custom=registers.inspect(operation.left);
   numeric_code(flags,registers.inspect(custom.left),registers,locals);
   numeric_code(flags,registers.inspect(custom.right),registers,locals);
   usize project=0u64;
   while(project<custom.first.count) {
    numeric_code(flags,registers.inspect(node_at(custom.first,project,N_VALUE_CODE)),registers,locals);
    project+=1u64;
   }
  }
  if(collect_slots) { record_device_slots(slots,stage,operation); }
  if(full) {
   code.remaining_floats=float_operation_remaining(operation,code.remaining_floats,registers);
   code=code_requirements(stage.first,stage.second,registers,code,CodeQuery::Program);
   sorting|=u32(sorting_operation(operation));
  }
  index+=1u64;
 }
 let out=unsafe_position<DeviceReqOut>(out_requirements);
 out.float64=u8(flags.float64!=0);
 out.integer8=u8(flags.integer8!=0);
 out.integer16=u8(flags.integer16!=0);
 if(full) {
  let sg=subgroup_flags(code.subgroup);
  let fp=requested^code.remaining_floats;
  out.atomic64=u8((code.atomic64&1)!=0);
  out.shared_atomic64=u8((code.atomic64&2)!=0);
  out.float32_preserve=u8((fp&1)!=0);
  out.float64_preserve=u8((fp&64)!=0);
  out.sorting=u8(sorting!=0);
  out.maximal_reconvergence=u8((code.subgroup&SUBGROUP_APPEND)!=0);
  out.basic=u8(sg.basic!=0);
  out.vote=u8(sg.vote!=0);
  out.arithmetic=u8(sg.arithmetic!=0);
  out.ballot=u8(sg.ballot!=0);
  out.shuffle=u8(sg.shuffle!=0);
  out.shuffle_relative=u8(sg.shuffle_relative!=0);
  out.extended_types=u8(sg.extended_types!=0);
 }
 unsafe_position<DeviceReqOut>(out_requirements)=out;
 return collect_slots ? finish_device_slots(slots,buffers.count) : ExecutionBuffers(0u64,0u64);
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
