module bootstrap.device_dispatch;
import bootstrap.device_batch;
import bootstrap.device_readback;

T dispatch_value<T>(address base,u64 index) on cpu {
 return unsafe_position<T>(unsafe_address(address_bits(base)+index*size_of<T>()));
}

DeviceDispatchLaunch dispatch_launch(DevicePackedBatch batch,DeviceDispatchSettings settings,
 DeviceReadback layout,u32 side_lanes) on cpu {
 let widest=batch.widest;
 let side=widest*2;
 let arena=u32(batch.capacity[2]);
 let work=u32(batch.capacity[1])+side+arena;
 let buffers=array<u32,11>(widest,1,work,arena,widest,1,side,1,
  widest*settings.lanes,layout.rows,side_lanes);
 let first=dispatch_value<array<u32,2>>(batch.input[6].data,0u64);
 return DeviceDispatchLaunch(batch.input,buffers,first[1]);
}

u32 publish_device_layer(DeviceReadback layout,DeviceReadbackLayer layer,address words,address context,
 cfn<u32,address,u32,address,u32,u32> publish) on cpu requires nonzero(publish) {
 for(at in 0..layer.count){
  u32 index=dispatch_value<u32>(layout.order,u64(layer.begin)+u64(at));
  let output=dispatch_value<DeviceOutput>(layout.outputs,u64(index));
  let answer=completed_device_value(output,words);
  let status=publish(context,index,answer.rows,answer.count,answer.status);
  if(status!=0){return status;}
 }
 return 0;
}

u32 execute_device_layers(DevicePackedBatch batch,DeviceDispatchSettings settings,DeviceReadback layout,
 address context,DeviceDispatchHost host) on cpu
 requires nonzero(host.prepare) requires nonzero(host.submit)
 requires nonzero(host.download) requires nonzero(host.publish) {
 let immediate=dispatch_value<DeviceReadbackLayer>(layout.layers,0u64);
 if(layout.levels==0 || layout.last_level==0){
  return publish_device_layer(layout,immediate,address(),context,host.publish);
 }
 let side=device_layer_sides(batch,settings.lanes);
 if(!side.admitted){return 2;}
 u32 status=host.prepare(context,dispatch_launch(batch,settings,layout,side.rows));
 if(status!=0){return status;}
 status=publish_device_layer(layout,immediate,address(),context,host.publish);
 if(status!=0){return status;}

 u32 finished=0;
 if(layout.combined!=0){
  while(finished<layout.last_level){
   let steps=min(layout.last_level-finished,settings.steps);
   status=host.submit(context,steps);
   if(status!=0){return status;}
   finished+=steps;
  }
  let data=host.download(context,layout.rows);
  if(data.failed!=0){return data.failed;}
  u32 level=1;
  while(level<=layout.last_level){
   let layer=dispatch_value<DeviceReadbackLayer>(layout.layers,u64(level));
   if(layer.count!=0){
    status=publish_device_layer(layout,layer,data.words,context,host.publish);
    if(status!=0){return status;}
   }
   level+=1;
  }
  return 0;
 }
 u32 level=1;
 while(level<=layout.last_level){
  let layer=dispatch_value<DeviceReadbackLayer>(layout.layers,u64(level));
  if(layer.count!=0){
   while(finished<level){
    let steps=min(level-finished,settings.steps);
    status=host.submit(context,steps);
    if(status!=0){return status;}
    finished+=steps;
   }
   let data=host.download(context,layer.rows);
   if(data.failed!=0){return data.failed;}
   status=publish_device_layer(layout,layer,data.words,context,host.publish);
   if(status!=0){return status;}
  }
  level+=1;
 }
 return 0;
}

extern "C" u32 dispatch_device_graphs(DevicePackedBatch batch,DeviceDispatchSettings settings,
 address context,DeviceDispatchHost host) on cpu
 requires nonzero(host.prepare) requires nonzero(host.submit)
 requires nonzero(host.download) requires nonzero(host.publish) {
 let layout=plan_device_readback(batch);
 let status=execute_device_layers(batch,settings,layout,context,host);
 release_device_readback(layout);
 return status;
}
