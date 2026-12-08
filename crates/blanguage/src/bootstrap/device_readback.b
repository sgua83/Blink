module bootstrap.device_readback;
import bootstrap.device_batch;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address storage) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

address readback_entry<T>(address base,u64 index) on cpu {
 return unsafe_address(address_bits(base)+index*size_of<T>());
}
DeviceOutput locate_device_output(DevicePackedBatch batch,address layers,address outputs,address slots,u64 index) on cpu {
 let root=unsafe_position<array<u32,2>>(readback_entry<array<u32,2>>(batch.roots,index));
 let graph=unsafe_position<array<u32,15>>(readback_entry<array<u32,15>>(batch.input[0].data,u64(root[0])));
 let node=unsafe_position<array<u32,6>>(readback_entry<array<u32,6>>(batch.input[1].data,u64(graph[1]+root[1])));
 if(node[2]==0){return DeviceOutput(address(),0,0,0,0);}
 if(node[2]==1||node[2]==4){
  let rows=readback_entry<array<u32,7>>(batch.input[2].data,u64(node[3]));
  return DeviceOutput(rows,0,0,0,node[4]);
 }
 u64 ordinal=u64(graph[6]+root[1]);
 let first=readback_entry<u32>(slots,ordinal);
 let prior=unsafe_position<u32>(first);
 if(prior!=4294967295){return unsafe_position<DeviceOutput>(readback_entry<DeviceOutput>(outputs,u64(prior)));}
 let state=readback_entry<array<u32,7>>(batch.input[5].data,ordinal);
 u32 level=unsafe_position<array<u32,7>>(state)[0];
 u32 length=unsafe_position<array<u32,7>>(state)[3]+1;
 let layer=readback_entry<DeviceReadbackLayer>(layers,u64(level));
 u32 begin=unsafe_position<DeviceReadbackLayer>(layer).rows;
 unsafe_position<DeviceReadbackLayer>(layer).rows=begin+length;
 unsafe_position<u32>(first)=u32(index);
 return DeviceOutput(address(),level,begin,begin+length,0);
}
extern "C" DeviceReadback plan_device_readback(DevicePackedBatch batch) on cpu {
 u32 levels=u32(batch.input[6].words/2u64);
 u64 layers_bytes=(u64(levels)+1u64)*size_of<DeviceReadbackLayer>();
 u64 outputs_bytes=batch.outputs*size_of<DeviceOutput>();
 u64 order_bytes=batch.outputs*size_of<u32>();
 u64 plans=batch.input[5].words/7u64;
 u64 slots_bytes=plans*size_of<u32>();
 u64 offsets_bytes=(u64(levels)+1u64)*size_of<u32>();
 address allocation=HeapAlloc(GetProcessHeap(),8,outputs_bytes+layers_bytes+order_bytes+slots_bytes+offsets_bytes);
 if(allocation==address()){abort();}
 address layers=unsafe_address(address_bits(allocation)+outputs_bytes);
 address order=unsafe_address(address_bits(layers)+layers_bytes);
 address slots=unsafe_address(address_bits(order)+order_bytes);
 address offsets=unsafe_address(address_bits(slots)+slots_bytes);
 u64 cursor46=0u64;
 let limit46=plans;
 while(cursor46<limit46){
  let index=cursor46;
  cursor46+=1u64;
  unsafe_position<u32>(readback_entry<u32>(slots,index))=4294967295;
 }
 u64 cursor49=0u64;
 let limit49=batch.outputs;
 while(cursor49<limit49){
  let index=cursor49;
  cursor49+=1u64;
  let output=locate_device_output(batch,layers,allocation,slots,index);
  unsafe_position<DeviceOutput>(readback_entry<DeviceOutput>(allocation,index))=output;
  unsafe_position<DeviceReadbackLayer>(readback_entry<DeviceReadbackLayer>(layers,u64(output.level))).count+=1;
 }
 u64 total_rows=0u64;
 u32 max_rows=0;
 u32 last_level=0;
 u64 level_cursor=1u64;
 while(level_cursor<=u64(levels)){
  let slot=readback_entry<DeviceReadbackLayer>(layers,level_cursor);
  u32 rows=unsafe_position<DeviceReadbackLayer>(slot).rows;
  total_rows+=u64(rows);
  max_rows=max(max_rows,rows);
  if(unsafe_position<DeviceReadbackLayer>(slot).count!=0){last_level=u32(level_cursor);}
  level_cursor+=1u64;
 }
 u32 combined=u32(total_rows<=4294967295u64);
 u32 bound=max_rows;
 if(combined!=0){
  u32 running=0;
  level_cursor=1u64;
  while(level_cursor<=u64(levels)){
   unsafe_position<u32>(readback_entry<u32>(offsets,level_cursor))=running;
   running+=unsafe_position<DeviceReadbackLayer>(readback_entry<DeviceReadbackLayer>(layers,level_cursor)).rows;
   level_cursor+=1u64;
  }
  u64 out_cursor=0u64;
  while(out_cursor<batch.outputs){
   let entry=readback_entry<DeviceOutput>(allocation,out_cursor);
   u32 level=unsafe_position<DeviceOutput>(entry).level;
   if(level!=0){
    u32 shift=unsafe_position<u32>(readback_entry<u32>(offsets,u64(level)));
    unsafe_position<DeviceOutput>(entry).begin+=shift;
    unsafe_position<DeviceOutput>(entry).end+=shift;
   }
   out_cursor+=1u64;
  }
  bound=u32(total_rows);
 }
 u64 cursor54=0u64;
 let limit54=plans;
 while(cursor54<limit54){
  let index=cursor54;
  cursor54+=1u64;
  let slot=readback_entry<array<u32,7>>(batch.input[5].data,index);
  let output=unsafe_position<u32>(readback_entry<u32>(slots,index));
  unsafe_position<array<u32,7>>(slot)[0]=output==4294967295 ? 4294967295 :
   unsafe_position<DeviceOutput>(readback_entry<DeviceOutput>(allocation,u64(output))).begin;
 }
 u32 next=0;
 u64 cursor62=0u64;
 let limit62=u64(levels)+1u64;
 while(cursor62<limit62){
  let index=cursor62;
  cursor62+=1u64;
  let slot=readback_entry<DeviceReadbackLayer>(layers,index);
  unsafe_position<DeviceReadbackLayer>(slot).begin=next;
  next+=unsafe_position<DeviceReadbackLayer>(slot).count;
  unsafe_position<DeviceReadbackLayer>(slot).count=0;
 }
 u64 cursor69=0u64;
 let limit69=batch.outputs;
 while(cursor69<limit69){
  let index=cursor69;
  cursor69+=1u64;
  let output=unsafe_position<DeviceOutput>(readback_entry<DeviceOutput>(allocation,index));
  let layer=readback_entry<DeviceReadbackLayer>(layers,u64(output.level));
  u64 place=u64(unsafe_position<DeviceReadbackLayer>(layer).begin+
   unsafe_position<DeviceReadbackLayer>(layer).count);
  unsafe_position<u32>(readback_entry<u32>(order,place))=u32(index);
  unsafe_position<DeviceReadbackLayer>(layer).count+=1;
 }
 return DeviceReadback(allocation,allocation,layers,order,u32(batch.outputs),levels,bound,combined,last_level);
}
extern "C" void release_device_readback(DeviceReadback layout) on cpu {
 HeapFree(GetProcessHeap(),0,layout.allocation);
}
extern "C" DeviceReadbackValue completed_device_value(DeviceOutput output,address rows) on cpu {
 if(output.level==0){
  return DeviceReadbackValue(output.data,output.count,output.data==address()?0:1);
 }
 let header=unsafe_position<array<u32,7>>(readback_entry<array<u32,7>>(rows,u64(output.begin)));
 if(header[0]==1){return DeviceReadbackValue(address(),0,0);}
 if(header[0]!=2&&header[0]!=3){return DeviceReadbackValue(address(),0,2);}
 if(header[1]>=output.end-output.begin){return DeviceReadbackValue(address(),0,3);}
 return DeviceReadbackValue(readback_entry<array<u32,7>>(rows,u64(output.begin)+1u64),header[1],1);
}
