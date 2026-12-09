module bootstrap.device_pool;
import bootstrap.names;
import blink.windows.native_rows;
import blink.windows.system;

T device_table_row<T>(address data,u64 index) on cpu {
 return unsafe_position<T>(unsafe_address(address_bits(data)+index*size_of<T>()));
}
address device_table_entry<T>(address data,u64 index) on cpu {
 return unsafe_address(address_bits(data)+index*size_of<T>());
}
u64 device_dispatch_bytes(DeviceWorkExtent work,array<u32,5> strides,u32 lanes) on cpu {
 u64 input_words=0u64;
 for(index in 0..5){input_words+=work.tables[index]*u64(strides[index]);}
 u64 layout_words=7u64*work.plans+2u64*(work.layers+work.jobs);
 u64 exported=work.capacity[3]+work.outputs;
 return 8u64*(input_words+layout_words)+4u64*work.capacity[1]+32u64*work.capacity[2]+
  56u64*exported+(44u64+8u64*u64(lanes))*work.widest+28u64;
}

// These bounds are the width and reserved tag bits of the packed GPU rows.
bool include_device_work(inout DeviceWorkExtent batch,DeviceWorkExtent input,
    bool shared_codes,bool shared_roots,u32 lanes) on cpu {
 DeviceWorkExtent work=input;
 DeviceWorkExtent combined=batch;
 if(shared_codes){work.tables[3]=0u64;}
 if(shared_roots){work.tables[4]=0u64;}
 u64 word_max=4294967295u64;
 for(index in 0..5){
  combined.tables[index]+=work.tables[index];
  if(combined.tables[index]>word_max){return false;}
 }
 for(index in 0..4){combined.capacity[index]+=work.capacity[index];}
 combined.outputs+=work.outputs;
 for(index in 0..4){if(combined.capacity[index]>word_max){return false;}}
 if(combined.tables[3]>2147483648u64||combined.capacity[3]+combined.outputs>word_max){return false;}
 combined.plans+=work.plans;
 combined.jobs+=work.jobs;
 combined.widest+=work.widest;
 if(combined.plans>word_max||combined.jobs>word_max||combined.widest>word_max){return false;}
 u64 side_rows=combined.widest*2u64;
 if(combined.capacity[1]+combined.capacity[2]+side_rows>word_max){return false;}
 if(side_rows*u64(lanes)+combined.capacity[1]/3u64>word_max){return false;}
 batch=combined;
 return true;
}

struct DevicePrediction { bool known; f64 nanos; };
struct DevicePeer { DeviceService service; f64 waiting; };

void include_device_load(inout DeviceLoad batch,DeviceWorkExtent work) on cpu {
 batch.layers=max(batch.layers,work.layers);
 batch.jobs+=max(work.jobs,1u64);
}

void observe_device_service(inout DeviceService service,DeviceLoad completed,f64 nanos) on cpu {
 f64 layers=f64(completed.layers);
 f64 jobs=f64(completed.jobs);
 service.layers+=layers;
 service.jobs+=jobs;
 service.job_square_per_layer+=jobs*jobs/layers;
 service.nanoseconds+=nanos;
 service.job_nanoseconds_per_layer+=jobs*nanos/layers;
}

DevicePrediction predict_device_service(DeviceService service,DeviceLoad work) on cpu {
 if(service.nanoseconds==f64(0.0)||work.layers==0u64){return DevicePrediction(false,f64(0.0));}
 f64 layers=f64(work.layers);
 f64 jobs=f64(work.jobs);
 f64 determinant=service.layers*service.job_square_per_layer-service.jobs*service.jobs;
 f64 layer_only=service.nanoseconds/service.layers*layers;
 if(determinant<=f64(0.0)){return DevicePrediction(true,layer_only);}
 f64 layer_cost=(service.nanoseconds*service.job_square_per_layer-
     service.job_nanoseconds_per_layer*service.jobs)/determinant;
 f64 job_cost=(service.job_nanoseconds_per_layer*service.layers-service.nanoseconds*service.jobs)/determinant;
 if(job_cost<=f64(0.0)){return DevicePrediction(true,layer_only);}
 if(layer_cost<=f64(0.0)){
  return DevicePrediction(true,service.job_nanoseconds_per_layer/service.job_square_per_layer*jobs);
 }
 return DevicePrediction(true,layer_cost*layers+job_cost*jobs);
}

extern "C" bool earlier_device(address left,address right,address ignored) on cpu {
 return unsafe_position<DevicePeer>(left).waiting<unsafe_position<DevicePeer>(right).waiting;
}
u64 device_work_share(DeviceLoad work,DeviceService current,address peers,u64 count) on cpu {
 if(count==0u64){return work.jobs;}
 DevicePrediction here=predict_device_service(current,work);
 DevicePrediction reference=here;
 u64 cursor94=0u64;
 let limit94=count;
 while(cursor94<limit94){
  let index=cursor94;
  cursor94+=1u64;
  if(reference.known){break;}
  let peer=device_table_row<DevicePeer>(peers,index);
  reference=predict_device_service(peer.service,work);
 }
 f64 reference_nanos=reference.known ? reference.nanos : f64(1.0);
 f64 speed=f64(1.0)/(here.known ? here.nanos : reference_nanos);
 f64 combined=speed;
 f64 remaining=f64(1.0);
 sort_rows<array<f64,u32(size_of<DevicePeer>()/size_of<f64>())>>(peers,count,address(),c_function(earlier_device));
 u64 cursor104=0u64;
 let limit104=count;
 while(cursor104<limit104){
  let index=cursor104;
  cursor104+=1u64;
  let peer=device_table_row<DevicePeer>(peers,index);
  if(peer.waiting>=remaining/combined){break;}
  let forecast=predict_device_service(peer.service,work);
  f64 peer_speed=f64(1.0)/(forecast.known ? forecast.nanos : reference_nanos);
  combined+=peer_speed;
  remaining+=peer.waiting*peer_speed;
 }
 f64 share=f64(work.jobs)*(speed*remaining/combined);
 u64 whole=u64(share);
 return f64(whole)==share ? whole : whole+1u64;
}

struct DeviceSelection { u64 count; DeviceLoad workload; };

u64 pending_index(DevicePending pending,u64 offset) on cpu {
 let available=pending.capacity-pending.head;
 return offset<available ? pending.head+offset : offset-available;
}
DeviceReadyGraph take_ready_device_graph(inout DevicePending pending) on cpu {
 let graph=device_table_row<DeviceReadyGraph>(pending.rows,pending.head);
 pending.head=pending_index(pending,1u64);
 pending.count-=1u64;
 return graph;
}
void return_ready_device_graph(inout DevicePending pending,DeviceReadyGraph graph) on cpu {
 u64 tail=pending_index(pending,pending.count);
 unsafe_position<DeviceReadyGraph>(device_table_entry<DeviceReadyGraph>(pending.rows,tail))=graph;
 pending.count+=1u64;
}
array<u32,5> device_input_strides() on cpu {
 return array<u32,5>(15,6,7,8,1);
}
bool device_graph_fits(DeviceCapacity capacity,DeviceReadyGraph graph) on cpu {
 u64 bytes=device_dispatch_bytes(graph.extent,device_input_strides(),capacity.lanes);
 if(bytes>capacity.bytes){return false;}
 let tables=array<u64,5>(0u64,0u64,0u64,0u64,0u64);
 let memory=array<u64,4>(0u64,0u64,0u64,0u64);
 DeviceWorkExtent empty=DeviceWorkExtent(tables,memory,0u64,0u64,0u64,0u64,0u64);
 return include_device_work(empty,graph.extent,false,false,capacity.lanes);
}
bool peer_admits_device_graph(address peers,u64 count,DeviceReadyGraph graph) on cpu {
 u64 cursor142=0u64;
 let limit142=count;
 while(cursor142<limit142){
  let index=cursor142;
  cursor142+=1u64;
  if(device_graph_fits(device_table_row<DeviceCapacity>(peers,index),graph)){return true;}
 }
 return false;
}
DeviceLoad ready_device_work(DevicePending pending,DeviceCapacity capacity) on cpu {
 DeviceLoad work=DeviceLoad(0u64,0u64);
 u64 cursor149=0u64;
 let limit149=pending.count;
 while(cursor149<limit149){
  let index=cursor149;
  cursor149+=1u64;
  u64 slot=pending_index(pending,index);
  let graph=device_table_row<DeviceReadyGraph>(pending.rows,slot);
  if(device_graph_fits(capacity,graph)){include_device_load(work,graph.extent);}
 }
 return work;
}
struct DeviceTableKey {
 address data;
 u64 rows;
 u32 kind;
 u32 generation;
};

u64 device_table_hash(address data,u64 rows,u32 kind,u64 mask) on cpu {
 u64 h=address_bits(data)^(rows*11400714819323198485u64)^(u64(kind)*14029467366897019727u64);
 h=(h^(h>>30u64))*13787848793156543929u64;
 return (h^(h>>27u64))&mask;
}

bool device_shared_has(address table,u64 mask,u32 generation,address data,u64 rows,u32 kind) on cpu {
 u64 slot=device_table_hash(data,rows,kind,mask);
 while(true){
  let entry=device_table_row<DeviceTableKey>(table,slot);
  if(entry.generation!=generation){return false;}
  if(entry.data==data&&entry.rows==rows&&entry.kind==kind){return true;}
  slot=(slot+1u64)&mask;
 }
}

void device_shared_put(address table,u64 mask,u32 generation,address data,u64 rows,u32 kind) on cpu {
 u64 slot=device_table_hash(data,rows,kind,mask);
 while(true){
  let at=device_table_entry<DeviceTableKey>(table,slot);
  let entry=unsafe_position<DeviceTableKey>(at);
  if(entry.generation!=generation){
   unsafe_position<DeviceTableKey>(at)=DeviceTableKey(data,rows,kind,generation);
   return;
  }
  if(entry.data==data&&entry.rows==rows&&entry.kind==kind){return;}
  slot=(slot+1u64)&mask;
 }
}

array<bool,2> shared_device_graph_tables(address selected,u64 count,DeviceReadyGraph graph) on cpu {
 bool codes=false;
 bool roots=false;
 u64 cursor159=0u64;
 let limit159=count;
 while(cursor159<limit159){
  let index=cursor159;
  cursor159+=1u64;
  let prior=device_table_row<DeviceReadyGraph>(selected,index);
  codes=codes||(prior.codes==graph.codes&&prior.extent.tables[3]==graph.extent.tables[3]);
  roots=roots||(prior.roots==graph.roots&&prior.extent.tables[4]==graph.extent.tables[4]);
  if(codes&&roots){break;}
 }
 return array<bool,2>(codes,roots);
}
// Peer capacity and measured availability are captured once by the original device owner.
DeviceSelection select_ready_device_work(inout DevicePending pending,DeviceCapacity capacity,
 DeviceService service,address peers,address timing,u64 peer_count,address selected,
 address shared_table,u64 shared_mask,u32 shared_gen) on cpu {
 u64 share=0u64;
 if(peer_count!=0u64){
  DeviceLoad backlog=ready_device_work(pending,capacity);
  share=device_work_share(backlog,service,timing,peer_count);
 }
 let tables=array<u64,5>(0u64,0u64,0u64,0u64,0u64);
 let memory=array<u64,4>(0u64,0u64,0u64,0u64);
 DeviceWorkExtent extent=DeviceWorkExtent(tables,memory,0u64,0u64,0u64,0u64,0u64);
 DeviceLoad assigned=DeviceLoad(0u64,0u64);
 u64 bytes=0u64;
 u64 chosen=0u64;
 u64 passes=peer_count==0u64 ? 1u64 : 2u64;
 u64 pass=0u64;
 while(pass<passes){
  bool exclusive=pass==0u64;
  pass+=1u64;
  u64 available=pending.count;
  u64 cursor181=0u64;
  while(cursor181<available){
   cursor181+=1u64;
   if(!exclusive&&assigned.jobs>=share){break;}
   let graph=take_ready_device_graph(pending);
   if(peer_count!=0u64){
    bool elsewhere=peer_admits_device_graph(peers,peer_count,graph);
    if(elsewhere==exclusive){
     return_ready_device_graph(pending,graph);
     continue;
    }
   }
   array<bool,2> shared=shared_table!=address()
    ? array<bool,2>(
       device_shared_has(shared_table,shared_mask,shared_gen,graph.codes,graph.extent.tables[3],1),
       device_shared_has(shared_table,shared_mask,shared_gen,graph.roots,graph.extent.tables[4],2))
    : shared_device_graph_tables(selected,chosen,graph);
   u64 reuse=0u64;
   if(shared[0]){reuse+=64u64*graph.extent.tables[3];}
   if(shared[1]){reuse+=8u64*graph.extent.tables[4];}
   u64 estimate=device_dispatch_bytes(graph.extent,device_input_strides(),capacity.lanes)-reuse;
   if(estimate<=capacity.bytes-bytes &&
       include_device_work(extent,graph.extent,shared[0],shared[1],capacity.lanes)){
    unsafe_position<DeviceReadyGraph>(device_table_entry<DeviceReadyGraph>(selected,chosen))=graph;
    if(shared_table!=address()){
     if(!shared[0]){device_shared_put(shared_table,shared_mask,shared_gen,graph.codes,graph.extent.tables[3],1);}
     if(!shared[1]){device_shared_put(shared_table,shared_mask,shared_gen,graph.roots,graph.extent.tables[4],2);}
    }
    chosen+=1u64;
    bytes+=estimate;
    include_device_load(assigned,graph.extent);
   }else{
    return_ready_device_graph(pending,graph);
   }
  }
 }
 return DeviceSelection(chosen,assigned);
}


extern "C" void WakeConditionVariable(address condition) on cpu from "KERNEL32.dll";
extern "C" void WakeAllConditionVariable(address condition) on cpu from "KERNEL32.dll";
extern "C" i32 QueryPerformanceCounter(address value) on cpu from "KERNEL32.dll";
extern "C" i32 QueryPerformanceFrequency(address value) on cpu from "KERNEL32.dll";

struct DevicePhase {
 DeviceCapacity ceiling;
 DeviceCapacity capacity;
 DeviceService service;
 DeviceLoad work;
 u64 start;
 address timings;
 address peers;
 u32 phase;
};
struct DevicePool {
 u64 mutex;
 u64 condition;
 DevicePending pending;
 address devices;
 u64 count;
 u64 frequency;
 u64 waiters;
 address shared_table;
 u64 shared_capacity;
 u32 shared_generation;
 bool closing;
 address error;
};
address device_heap(u64 bytes,u32 zero) on cpu {
 return zero!=0 ? alloc_zeroed(bytes) : alloc_bytes(bytes);
}
u64 device_ticks() on cpu {
 u64 ticks=0u64;
 QueryPerformanceCounter(address_of(ticks));
 return ticks;
}
address device_pool_lock(address pool) on cpu {
 return address_of(unsafe_position<DevicePool>(pool).mutex);
}
address device_pool_signal(address pool) on cpu {
 return address_of(unsafe_position<DevicePool>(pool).condition);
}
bool device_pool_active(address pool) on cpu {
 let state=unsafe_position<DevicePool>(pool);
 return !state.closing&&state.error==address();
}
void notify_device_pool(address pool) on cpu {
 let waiters=unsafe_position<DevicePool>(pool).waiters;
 if(waiters==0u64){return;}
 if(waiters==1u64){WakeConditionVariable(device_pool_signal(pool));}
 else{WakeAllConditionVariable(device_pool_signal(pool));}
}
void wait_device_pool(address pool) on cpu {
 unsafe_position<DevicePool>(pool).waiters+=1u64;
 let slept=SleepConditionVariableSRW(device_pool_signal(pool),device_pool_lock(pool),4294967295,0);
 unsafe_position<DevicePool>(pool).waiters-=1u64;
 if(slept==i32(0)){abort_memory();}
}
u32 prepare_shared_table(address pool,u64 count) on cpu {
 u64 needed=count*4u64;
 u64 capacity=unsafe_position<DevicePool>(pool).shared_capacity;
 if(capacity<needed){
  u64 next=capacity==0u64 ? 64u64 : capacity;
  while(next<needed){next*=2u64;}
  free_bytes(unsafe_position<DevicePool>(pool).shared_table);
  unsafe_position<DevicePool>(pool).shared_table=alloc_zeroed(next*size_of<DeviceTableKey>());
  unsafe_position<DevicePool>(pool).shared_capacity=next;
  unsafe_position<DevicePool>(pool).shared_generation=1;
  return 1;
 }
 u32 generation=unsafe_position<DevicePool>(pool).shared_generation+1;
 if(generation==0){
  zero_bytes(unsafe_position<DevicePool>(pool).shared_table,capacity*size_of<DeviceTableKey>());
  generation=1;
 }
 unsafe_position<DevicePool>(pool).shared_generation=generation;
 return generation;
}
void finish_device_graph(DeviceReadyGraph job,u32 outcome,address error,cfn<void,address,u32,address> finish) on cpu
 requires nonzero(finish) {
 finish(job.work,outcome,error);
}
void drain_device_pool(address pool,u32 outcome,address error,cfn<void,address,u32,address> finish) on cpu requires nonzero(finish) {
 let entry=address_of(unsafe_position<DevicePool>(pool).pending);
 while(unsafe_position<DevicePending>(entry).count>0u64){
  let job=take_ready_device_graph(unsafe_position<DevicePending>(entry));
  finish_device_graph(job,outcome,error,finish);
 }
}
address pool_device(address pool,u64 index) on cpu {
 return device_table_entry<DevicePhase>(unsafe_position<DevicePool>(pool).devices,index);
}

extern "C" address create_device_pool(address ceilings,u64 count) on cpu {
 let pool=device_heap(size_of<DevicePool>(),8);
 let devices=device_heap(count*size_of<DevicePhase>(),8);
 u64 frequency=0u64;
 QueryPerformanceFrequency(address_of(frequency));
 unsafe_position<DevicePool>(pool).devices=devices;
 unsafe_position<DevicePool>(pool).count=count;
 unsafe_position<DevicePool>(pool).frequency=frequency;
 u64 peer_stride=count*(size_of<DevicePeer>()+size_of<DeviceCapacity>());
 address scratch=peer_stride!=0u64 ? device_heap(count*peer_stride,0) : address();
 u64 index=0u64;
 while(index<count){
  let capacity=device_table_row<DeviceCapacity>(ceilings,index);
  let cell=pool_device(pool,index);
  unsafe_position<DevicePhase>(cell).ceiling=capacity;
  unsafe_position<DevicePhase>(cell).capacity=capacity;
  if(scratch!=address()){
   address base=unsafe_address(address_bits(scratch)+index*peer_stride);
   unsafe_position<DevicePhase>(cell).timings=base;
   unsafe_position<DevicePhase>(cell).peers=unsafe_address(address_bits(base)+count*size_of<DevicePeer>());
  }
  index+=1u64;
 }
 return pool;
}
extern "C" bool await_device_open(address pool,u64 index) on cpu {
 let lock=device_pool_lock(pool);
 AcquireSRWLockExclusive(lock);
 let device=pool_device(pool,index);
 while(device_pool_active(pool)&&unsafe_position<DevicePhase>(device).phase==0){wait_device_pool(pool);}
 bool open=device_pool_active(pool);
 ReleaseSRWLockExclusive(lock);
 return open;
}
void grow_device_pending(inout DevicePending pending) on cpu {
 let old=pending;
 u64 capacity=old.capacity==0u64 ? 16u64 : old.capacity*2u64;
 address rows=device_heap(capacity*size_of<DeviceReadyGraph>(),0);
 u64 index=0u64;
 while(index<old.count){
  u64 slot=pending_index(old,index);
  unsafe_position<DeviceReadyGraph>(device_table_entry<DeviceReadyGraph>(rows,index))=
   device_table_row<DeviceReadyGraph>(old.rows,slot);
  index+=1u64;
 }
 free_bytes(old.rows);
 pending=DevicePending(rows,0u64,old.count,capacity);
}
extern "C" void enqueue_device_work(address pool,DeviceReadyGraph work,cfn<void,address,u32,address> finish) on cpu requires nonzero(finish) {
 let lock=device_pool_lock(pool);
 AcquireSRWLockExclusive(lock);
 let state=unsafe_position<DevicePool>(pool);
 if(state.error!=address()){
  finish_device_graph(work,2,state.error,finish);
 }else{
  bool admits=false;
  u64 index=0u64;
  while(index<state.count){
   let cell=pool_device(pool,index);
   let device=unsafe_position<DevicePhase>(cell);
   if((device.phase==0||!admits)&&device_graph_fits(device.ceiling,work)){
    admits=true;
    if(device.phase==0){unsafe_position<DevicePhase>(cell).phase=1;}
   }
   index+=1u64;
  }
  if(admits){
   let pending=address_of(unsafe_position<DevicePool>(pool).pending);
   if(unsafe_position<DevicePending>(pending).count==unsafe_position<DevicePending>(pending).capacity){
    grow_device_pending(unsafe_position<DevicePending>(pending));
   }
   return_ready_device_graph(unsafe_position<DevicePending>(pending),work);
   notify_device_pool(pool);
  }else{finish_device_graph(work,1,address(),finish);}
 }
 ReleaseSRWLockExclusive(lock);
}
bool device_peer_fits(DevicePending pending,DeviceCapacity primary,DeviceCapacity peer) on cpu {
 u64 index=0u64;
 while(index<pending.count){
  let job=device_table_row<DeviceReadyGraph>(pending.rows,pending_index(pending,index));
  if(device_graph_fits(primary,job)&&device_graph_fits(peer,job)){return true;}
  index+=1u64;
 }
 return false;
}
u64 available_device_peers(address pool,u64 current,DevicePending pending,
 DeviceCapacity primary,address peers,address timings,u64 now) on cpu {
 let state=unsafe_position<DevicePool>(pool);
 u64 index=0u64;
 u64 total=0u64;
 while(index<state.count){
  if(index!=current){
   let device=unsafe_position<DevicePhase>(pool_device(pool,index));
   let capacity=device.phase==1?device.ceiling:device.capacity;
   if(device.phase>0&&device_peer_fits(pending,primary,capacity)){
    let prediction=predict_device_service(device.service,device.work);
    bool participating=device.phase!=3||prediction.known;
    if(participating){
     f64 wait=f64(0.0);
     if(device.phase==3){
      f64 elapsed=f64(now-device.start)*f64(1000000000.0)/f64(state.frequency);
      wait=max(prediction.nanos-elapsed,f64(0.0));
     }
     unsafe_position<DeviceCapacity>(device_table_entry<DeviceCapacity>(peers,total))=capacity;
     unsafe_position<DevicePeer>(device_table_entry<DevicePeer>(timings,total))=DevicePeer(device.service,wait);
     total+=1u64;
    }
   }
  }
  index+=1u64;
 }
 return total;
}
void finish_unadmitted_work(address pool,address pending,cfn<void,address,u32,address> finish) on cpu requires nonzero(finish) {
 let state=unsafe_position<DevicePool>(pool);
 u64 left=unsafe_position<DevicePending>(pending).count;
 while(left>0u64){
  left-=1u64;
  let job=take_ready_device_graph(unsafe_position<DevicePending>(pending));
  bool fits=false;
  u64 index=0u64;
  while(index<state.count&&!fits){
   let device=unsafe_position<DevicePhase>(pool_device(pool,index));
   let capacity=device.phase==2?device.capacity:device.ceiling;
   fits=device_graph_fits(capacity,job);
   index+=1u64;
  }
  if(fits){return_ready_device_graph(unsafe_position<DevicePending>(pending),job);}
  else{finish_device_graph(job,1,address(),finish);}
 }
}
extern "C" DeviceClaim claim_device_work(address pool,u64 index,u64 bytes,cfn<void,address,u32,address> finish) on cpu requires nonzero(finish) {
 let lock=device_pool_lock(pool);
 let cell=pool_device(pool,index);
 let timings=unsafe_position<DevicePhase>(cell).timings;
 let peers=unsafe_position<DevicePhase>(cell).peers;
 let pending=address_of(unsafe_position<DevicePool>(pool).pending);
 AcquireSRWLockExclusive(lock);
 let ceiling=unsafe_position<DevicePhase>(cell).ceiling;
 let capacity=DeviceCapacity(min(ceiling.bytes,bytes),ceiling.lanes);
 unsafe_position<DevicePhase>(cell).capacity=capacity;
 unsafe_position<DevicePhase>(cell).phase=2;
 notify_device_pool(pool);
 DeviceClaim claim=DeviceClaim(address(),0u64);
 while(device_pool_active(pool)){
  let jobs=unsafe_position<DevicePending>(pending);
  if(jobs.count!=0u64){
   let multi_device=unsafe_position<DevicePool>(pool).count>1u64;
   let now=multi_device ? device_ticks() : 0u64;
   let total=multi_device ? available_device_peers(pool,index,jobs,capacity,peers,timings,now) : 0u64;
   let selected=device_heap(jobs.count*size_of<DeviceReadyGraph>(),0);
   let service=unsafe_position<DevicePhase>(cell).service;
   address shared_table=address();
   u64 shared_mask=0u64;
   u32 shared_gen=0;
   if(jobs.count>8u64){
    shared_gen=prepare_shared_table(pool,jobs.count);
    shared_table=unsafe_position<DevicePool>(pool).shared_table;
    shared_mask=unsafe_position<DevicePool>(pool).shared_capacity-1u64;
   }
   let result=select_ready_device_work(unsafe_position<DevicePending>(pending),capacity,
       service,peers,timings,total,selected,shared_table,shared_mask,shared_gen);
   if(result.count!=0u64){
    unsafe_position<DevicePhase>(cell).phase=3;
    unsafe_position<DevicePhase>(cell).work=result.workload;
    unsafe_position<DevicePhase>(cell).start=now;
    claim=DeviceClaim(selected,result.count);
    notify_device_pool(pool);
    break;
   }
   free_bytes(selected);
   finish_unadmitted_work(pool,pending,finish);
  }
  wait_device_pool(pool);
 }
 ReleaseSRWLockExclusive(lock);
 return claim;
}
extern "C" void complete_device_work(address pool,u64 index,DeviceLoad load,f64 elapsed) on cpu {
 let lock=device_pool_lock(pool);
 AcquireSRWLockExclusive(lock);
 let cell=pool_device(pool,index);
 observe_device_service(unsafe_position<DevicePhase>(cell).service,load,elapsed);
 ReleaseSRWLockExclusive(lock);
}
extern "C" void fail_device_work(address pool,address error,cfn<void,address,u32,address> finish,cfn<void,address> release) on cpu
 requires nonzero(finish) requires nonzero(release) {
 let lock=device_pool_lock(pool);
 AcquireSRWLockExclusive(lock);
 let current=unsafe_position<DevicePool>(pool).error;
 if(current==address()){
  unsafe_position<DevicePool>(pool).error=error;
  drain_device_pool(pool,2,error,finish);
  notify_device_pool(pool);
 }else{
  release(error);
 }
 ReleaseSRWLockExclusive(lock);
}
extern "C" void close_device_pool(address pool,cfn<void,address,u32,address> finish) on cpu requires nonzero(finish) {
 let lock=device_pool_lock(pool);
 AcquireSRWLockExclusive(lock);
 unsafe_position<DevicePool>(pool).closing=true;
 drain_device_pool(pool,0,address(),finish);
 notify_device_pool(pool);
 ReleaseSRWLockExclusive(lock);
}
extern "C" void release_device_claim(DeviceClaim claim) on cpu {
 free_bytes(claim.jobs);
}
extern "C" void release_device_pool(address pool,cfn<void,address> release) on cpu requires nonzero(release) {
 let state=unsafe_position<DevicePool>(pool);
 if(state.error!=address()){release(state.error);}
 free_bytes(state.shared_table);
 free_bytes(state.pending.rows);
 if(state.count!=0u64){
  address scratch=unsafe_position<DevicePhase>(pool_device(pool,0u64)).timings;
  free_bytes(scratch);
 }
 free_bytes(state.devices);
 free_bytes(pool);
}
