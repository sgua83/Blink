module bootstrap.device_batch;
import bootstrap.names;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address storage) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address destination,address source,usize bytes) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct DeviceRepresentatives { u64 topology; u64 codes; u64 roots; u64 query; };
struct DeviceIdentityOrder { address requests; address representatives; u32 field; };

T device_table_row<T>(address data,u64 index) on cpu {
 return unsafe_position<T>(unsafe_address(address_bits(data)+index*size_of<T>()));
}
address device_table_entry<T>(address data,u64 index) on cpu {
 return unsafe_address(address_bits(data)+index*size_of<T>());
}
i32 compare_device_words(DeviceWords a,DeviceWords b) on cpu {
 if(a.words<b.words){return i32(-1);}
 if(a.words>b.words){return i32(1);}
 if(a.data==b.data){return i32(0);}
 u64 pairs=a.words/2u64;
 u64 pair=0u64;
 while(pair<pairs){
  u64 lw=device_table_row<u64>(a.data,pair);
  u64 rw=device_table_row<u64>(b.data,pair);
  if(lw!=rw){
   u32 l0=u32(lw);
   u32 r0=u32(rw);
   if(l0!=r0){return l0<r0 ? i32(-1) : i32(1);}
   u32 l1=u32(lw>>32u64);
   u32 r1=u32(rw>>32u64);
   return l1<r1 ? i32(-1) : i32(1);
  }
  pair+=1u64;
 }
 if((a.words&1u64)!=0u64){
  u64 last=pairs*2u64;
  u32 left=device_table_row<u32>(a.data,last);
  u32 right=device_table_row<u32>(b.data,last);
  if(left<right){return i32(-1);}
  if(left>right){return i32(1);}
 }
 return i32(0);
}
i32 compare_device_index(u64 a,u64 b) on cpu {
 if(a<b){return i32(-1);}
 if(a>b){return i32(1);}
 return i32(0);
}
i32 compare_device_requests(DeviceIdentityOrder order,u64 left,u64 right) on cpu {
 let a=device_table_row<DeviceBatchRequest>(order.requests,left);
 let b=device_table_row<DeviceBatchRequest>(order.requests,right);
 if(order.field==1){return compare_device_words(a.input[3],b.input[3]);}
 if(order.field==2){return compare_device_words(a.input[4],b.input[4]);}
 let before=device_table_entry<DeviceRepresentatives>(order.representatives,left);
 let after=device_table_entry<DeviceRepresentatives>(order.representatives,right);
 if(order.field==0){
  i32 names=compare_device_index(u64(device_table_row<u32>(a.input[0].data,4u64)),
   u64(device_table_row<u32>(b.input[0].data,4u64)));
  if(names!=0){return names;}
  i32 nodes=compare_device_words(a.input[1],b.input[1]);
  if(nodes!=0){return nodes;}
  i32 facts=compare_device_words(a.input[2],b.input[2]);
  if(facts!=0){return facts;}
  return compare_device_index(unsafe_position<DeviceRepresentatives>(before).codes,unsafe_position<DeviceRepresentatives>(after).codes);
 }
 i32 topology=compare_device_index(unsafe_position<DeviceRepresentatives>(before).topology,unsafe_position<DeviceRepresentatives>(after).topology);
 if(topology!=0){return topology;}
 i32 graph=compare_device_words(a.input[0],b.input[0]);
 if(graph!=0){return graph;}
 i32 roots=compare_device_index(unsafe_position<DeviceRepresentatives>(before).roots,unsafe_position<DeviceRepresentatives>(after).roots);
 if(roots!=0){return roots;}
 for(index in 0..4){
  i32 capacity=compare_device_index(u64(a.capacity[index]),u64(b.capacity[index]));
  if(capacity!=0){return capacity;}
 }
 return compare_device_words(a.outputs,b.outputs);
}
extern "C" bool device_request_before(address left,address right,address context) on cpu {
 let order=unsafe_position<DeviceIdentityOrder>(context);
 u64 a=unsafe_position<u64>(left);
 u64 b=unsafe_position<u64>(right);
 i32 key=compare_device_requests(order,a,b);
 return key!=0 ? key<0 : a<b;
}
void record_device_representative(address rows,u64 index,u32 field,u64 first) on cpu {
 let entry=device_table_entry<DeviceRepresentatives>(rows,index);
 if(field==0){unsafe_position<DeviceRepresentatives>(entry).topology=first;}
 else if(field==1){unsafe_position<DeviceRepresentatives>(entry).codes=first;}
 else if(field==2){unsafe_position<DeviceRepresentatives>(entry).roots=first;}
 else{unsafe_position<DeviceRepresentatives>(entry).query=first;}
}
void order_device_requests(DeviceIdentityOrder order,address scratch,u64 count) on cpu {
 u64 index_next_78=0u64;
 let index_end_78=count;
 while(index_next_78<index_end_78){
  let index=index_next_78;
  index_next_78+=1u64;unsafe_position<u64>(device_table_entry<u64>(scratch,index))=index;}
 sort_rows<u64>(scratch,count,address_of(order),c_function(device_request_before));
 u64 first=0u64;
 u64 at_next_81=0u64;
 let at_end_81=count;
 while(at_next_81<at_end_81){
  let at=at_next_81;
  at_next_81+=1u64;
  u64 next=device_table_row<u64>(scratch,at);
  if(at==0u64||compare_device_requests(order,first,next)!=0){first=next;}
  record_device_representative(order.representatives,next,order.field,first);
 }
}
void identify_device_queries(address requests,address representatives,u64 count,address scratch) on cpu {
 if(count<=1u64){
  if(count==1u64){
   unsafe_position<DeviceRepresentatives>(representatives)=DeviceRepresentatives(0u64,0u64,0u64,0u64);
  }
  return;
 }
 order_device_requests(DeviceIdentityOrder(requests,representatives,1),scratch,count);
 order_device_requests(DeviceIdentityOrder(requests,representatives,2),scratch,count);
 order_device_requests(DeviceIdentityOrder(requests,representatives,0),scratch,count);
 order_device_requests(DeviceIdentityOrder(requests,representatives,3),scratch,count);
}

struct DeviceBatchOffsets {
 u32 node;
 u32 atom;
 u32 codes;
 u32 roots;
 u32 work;
 u32 plans;
 u32 arena;
};
bool is_inline_device_fact(u32 code) on cpu {
 return code>=2147483648 && code<2147483659;
}
array<u32,7> place_device_batch_fact(array<u32,7> source,u32 code_base) on cpu {
 array<u32,7> fact=source;
 if(fact[2]!=0 && !is_inline_device_fact(fact[2])){fact[2]+=code_base;}
 return fact;
}
array<u32,6> place_device_batch_node(array<u32,6> source,u32 atom_base) on cpu {
 array<u32,6> node=source;
 node[3]+=atom_base;
 return node;
}
array<u32,15> place_device_batch_graph(array<u32,15> source,DeviceBatchOffsets offsets) on cpu {
 array<u32,15> graph=source;
 graph[1]+=offsets.node;
 graph[3]+=offsets.roots;
 graph[5]+=offsets.work;
 graph[6]=offsets.plans;
 graph[7]+=offsets.work;
 graph[8]+=offsets.arena;
 graph[10]+=offsets.arena;
 graph[13]+=offsets.atom;
 return graph;
}
bool extract_device_reply_code(DeviceReplySpan span,u32 code,inout u32 request_code) on cpu {
 if(code==0 || is_inline_device_fact(code)){
  request_code=code;
  return true;
 }
 if(code<=span.code_base || code-span.code_base>span.code_count){return false;}
 request_code=code-span.code_base;
 return true;
}

DeviceSideExtent device_side_extent(address graphs,address nodes,address layers,address jobs,
 u32 layer_count,u32 lanes) on cpu {
 u64 maximum=0u64;
 for(level in 0..layer_count){
  array<u32,2> layer=device_table_row<array<u32,2>>(layers,u64(level));
  u64 size=0u64;
  for(index in 0..layer[1]){
   array<u32,2> job=device_table_row<array<u32,2>>(jobs,u64(layer[0])+u64(index));
   array<u32,15> graph=device_table_row<array<u32,15>>(graphs,u64(job[0]));
   array<u32,6> node=device_table_row<array<u32,6>>(nodes,u64(graph[1])+u64(job[1]));
   if(node[2]==5){continue;}
   u64 side=node[2]==3 ? u64(max(graph[4],1)) : u64(lanes);
   size+=side*2u64;
  }
  maximum=max(maximum,size);
 }
 if(maximum>4294967295u64){return DeviceSideExtent(0,false);}
 return DeviceSideExtent(u32(maximum),true);
}

struct DeviceBatchSize {
 array<u64,8> rows;
 array<u64,4> capacity;
 u64 outputs;
 u64 consumers;
};
struct DeviceLayerCursor { u32 next; u32 count; };
struct DeviceBatchLayer {
 address rows;
 address jobs;
 u32 width;
};

DeviceBatchSize size_device_batch(address requests,address representatives,u64 count) on cpu {
 DeviceBatchSize size=DeviceBatchSize(array<u64,8>(0u64,0u64,0u64,1u64,0u64,0u64,0u64,0u64),
  array<u64,4>(0u64,0u64,0u64,0u64),0u64,0u64);
 u64 index_next_170=0u64;
 let index_end_170=count;
 while(index_next_170<index_end_170){
  let index=index_next_170;
  index_next_170+=1u64;
  let request=device_table_row<DeviceBatchRequest>(requests,index);
  let representative=device_table_row<DeviceRepresentatives>(representatives,index);
  size.consumers+=request.outputs.words;
  if(representative.query==index){
   size.rows[0]+=1u64;
   if(representative.topology==index){
    size.rows[1]+=request.input[1].words/6u64;
    size.rows[2]+=request.input[2].words/7u64;
   }
   if(representative.codes==index){size.rows[3]+=request.input[3].words/8u64-1u64;}
   if(representative.roots==index){size.rows[4]+=request.input[4].words;}
   size.rows[5]+=request.plans.words/7u64;
   size.rows[6]=max(size.rows[6],request.layers.words/2u64);
   size.rows[7]+=request.jobs.words;
   for(field in 0..4){size.capacity[field]+=u64(request.capacity[field]);}
   size.outputs+=request.outputs.words;
  }
 }
 return size;
}

DeviceBatchLayer pack_device_layers(address requests,address representatives,u64 count,
 u32 layers,address headers,address jobs,address cursors) on cpu {
 for(level in 0..layers){
  unsafe_position<DeviceLayerCursor>(device_table_entry<DeviceLayerCursor>(cursors,u64(level)))=
   DeviceLayerCursor(0,0);
 }
 u64 index_next_198=0u64;
 let index_end_198=count;
 while(index_next_198<index_end_198){
  let index=index_next_198;
  index_next_198+=1u64;
  let representative=device_table_row<DeviceRepresentatives>(representatives,index);
  if(representative.query==index){
   let request=device_table_row<DeviceBatchRequest>(requests,index);
   u64 level_next_202=0u64;
   let level_end_202=request.layers.words/2u64;
   while(level_next_202<level_end_202){
    let level=level_next_202;
    level_next_202+=1u64;
    array<u32,2> local=device_table_row<array<u32,2>>(request.layers.data,level);
    address placed=device_table_entry<DeviceLayerCursor>(cursors,level);
    unsafe_position<DeviceLayerCursor>(placed).count+=local[1];
   }
  }
 }
 u32 next=0;
 u32 width=0;
 for(level in 0..layers){
  address placed=device_table_entry<DeviceLayerCursor>(cursors,u64(level));
  u32 length=unsafe_position<DeviceLayerCursor>(placed).count;
  unsafe_position<DeviceLayerCursor>(placed).next=next;
  unsafe_position<array<u32,2>>(device_table_entry<array<u32,2>>(headers,u64(level)))=array<u32,2>(next,length);
  width=max(width,length);
  next+=length;
 }
 u32 graph=0;
 u64 index_next_220=0u64;
 let index_end_220=count;
 while(index_next_220<index_end_220){
  let index=index_next_220;
  index_next_220+=1u64;
  let representative=device_table_row<DeviceRepresentatives>(representatives,index);
  if(representative.query==index){
   let request=device_table_row<DeviceBatchRequest>(requests,index);
   u64 level_next_224=0u64;
   let level_end_224=request.layers.words/2u64;
   while(level_next_224<level_end_224){
    let level=level_next_224;
    level_next_224+=1u64;
    array<u32,2> local=device_table_row<array<u32,2>>(request.layers.data,level);
    address placed=device_table_entry<DeviceLayerCursor>(cursors,level);
    u32 base=unsafe_position<DeviceLayerCursor>(placed).next;
    for(offset in 0..local[1]){
     u32 node=device_table_row<u32>(request.jobs.data,u64(local[0])+u64(offset));
     unsafe_position<array<u32,2>>(device_table_entry<array<u32,2>>(jobs,u64(base)+u64(offset)))=
      array<u32,2>(graph,node);
    }
    unsafe_position<DeviceLayerCursor>(placed).next+=local[1];
   }
   graph+=1;
  }
 }
 return DeviceBatchLayer(headers,jobs,width);
}

struct DeviceBatchPlacement {
 DeviceBatchOffsets offsets;
 u64 first_output;
};
address device_batch_address(address allocation,u64 bytes) on cpu {
 return unsafe_address(address_bits(allocation)+bytes);
}
void write_device_words(address output,u64 begin,DeviceWords source) on cpu {
 if(source.words!=0u64){
  RtlMoveMemory(device_table_entry<u32>(output,begin),source.data,source.words*4u64);
 }
}
DevicePackedBatch allocate_device_batch(DeviceBatchSize size) on cpu {
 let strides=array<u64,8>(15u64,6u64,7u64,8u64,1u64,7u64,2u64,2u64);
 u64 words=0u64;
 for(index in 0..8){words+=size.rows[index]*strides[index];}
 u64 output_begin=words*4u64;
 u64 reply_begin=(output_begin+size.outputs*size_of<array<u32,2>>()+7u64)&18446744073709551608u64;
 u64 end_replies=reply_begin+size.outputs*size_of<DeviceReplySpan>();
 u64 consumer_begin=(end_replies+7u64)&18446744073709551608u64;
 u64 bytes=consumer_begin+size.consumers*size_of<DeviceBatchRecipient>();
 address allocation=HeapAlloc(GetProcessHeap(),0,bytes);
 if(allocation==address()){abort();}
 let first=DeviceWords(allocation,0u64);
 let empty=array<DeviceWords,8>(first,first,first,first,first,first,first,first);
 DevicePackedBatch batch=DevicePackedBatch(allocation,empty,size.capacity,0,
  device_batch_address(allocation,output_begin),device_batch_address(allocation,reply_begin),
  device_batch_address(allocation,consumer_begin),size.outputs,size.consumers);
 u64 offset=0u64;
 for(index in 0..8){
  u64 words_here=size.rows[index]*strides[index];
  batch.input[index]=DeviceWords(device_batch_address(allocation,offset),words_here);
  offset+=words_here*4u64;
 }
 return batch;
}

void write_device_tables(DevicePackedBatch batch,DeviceBatchRequest request,DeviceRepresentatives rep,
 address previous,u64 index,inout array<u32,8> written,inout DeviceBatchPlacement placement) on cpu {
 if(rep.codes==index){
  placement.offsets.codes=written[3]-1;
  let code_tail=DeviceWords(device_table_entry<u32>(request.input[3].data,8u64),request.input[3].words-8u64);
  write_device_words(batch.input[3].data,u64(written[3])*8u64,code_tail);
  written[3]+=u32(code_tail.words/8u64);
 }else{
  placement.offsets.codes=device_table_row<DeviceBatchPlacement>(previous,rep.codes).offsets.codes;
 }
 if(rep.roots==index){
  placement.offsets.roots=written[4];
  write_device_words(batch.input[4].data,u64(written[4]),request.input[4]);
  written[4]+=u32(request.input[4].words);
 }else{
  placement.offsets.roots=device_table_row<DeviceBatchPlacement>(previous,rep.roots).offsets.roots;
 }
 if(rep.topology==index){
  placement.offsets.node=written[1];
  placement.offsets.atom=written[2];
  u64 node_count=request.input[1].words/6u64;
  u64 atom_count=request.input[2].words/7u64;
  u64 row_next_300=0u64;
  let row_end_300=node_count;
  while(row_next_300<row_end_300){
   let row=row_next_300;
   row_next_300+=1u64;
   let node=device_table_row<array<u32,6>>(request.input[1].data,row);
   address target=device_table_entry<array<u32,6>>(batch.input[1].data,u64(written[1])+row);
   unsafe_position<array<u32,6>>(target)=place_device_batch_node(node,placement.offsets.atom);
  }
  u64 row_next_305=0u64;
  let row_end_305=atom_count;
  while(row_next_305<row_end_305){
   let row=row_next_305;
   row_next_305+=1u64;
   let fact=device_table_row<array<u32,7>>(request.input[2].data,row);
   address target=device_table_entry<array<u32,7>>(batch.input[2].data,u64(written[2])+row);
   unsafe_position<array<u32,7>>(target)=place_device_batch_fact(fact,placement.offsets.codes);
  }
  written[1]+=u32(node_count);
  written[2]+=u32(atom_count);
 }else{
  let prior=device_table_row<DeviceBatchPlacement>(previous,rep.topology);
  placement.offsets.node=prior.offsets.node;
  placement.offsets.atom=prior.offsets.atom;
 }
}

DevicePackedBatch pack_device_batch(address requests,address representatives,u64 count,
 address placements,address layer_cursors) on cpu {
 let size=size_device_batch(requests,representatives,count);
 DevicePackedBatch batch=allocate_device_batch(size);
 unsafe_position<array<u32,8>>(batch.input[3].data)=
  array<u32,8>(0,0,0,0,0,4294967295,4294967295,4294967295);
 array<u32,8> written=array<u32,8>(0,0,0,1,0,0,0,0);
 u32 work=0;
 u32 arena=0;
 u64 next_output=0u64;
 u64 index_next_330=0u64;
 let index_end_330=count;
 while(index_next_330<index_end_330){
  let index=index_next_330;
  index_next_330+=1u64;
  let request=device_table_row<DeviceBatchRequest>(requests,index);
  let rep=device_table_row<DeviceRepresentatives>(representatives,index);
  DeviceBatchPlacement placement;
  if(rep.query==index){
   placement=DeviceBatchPlacement(DeviceBatchOffsets(0,0,0,0,work,written[5],arena),next_output);
   write_device_tables(batch,request,rep,placements,index,written,placement);
   let graph=device_table_row<array<u32,15>>(request.input[0].data,0u64);
   let packed=place_device_batch_graph(graph,placement.offsets);
   unsafe_position<array<u32,15>>(device_table_entry<array<u32,15>>(batch.input[0].data,u64(written[0])))=packed;
   u32 code_count=u32(request.input[3].words/8u64-1u64);
   u64 slot_next_341=0u64;
   let slot_end_341=request.outputs.words;
   while(slot_next_341<slot_end_341){
    let slot=slot_next_341;
    slot_next_341+=1u64;
    u32 root=device_table_row<u32>(request.outputs.data,slot);
    unsafe_position<array<u32,2>>(device_table_entry<array<u32,2>>(batch.roots,next_output+slot))=
     array<u32,2>(written[0],root);
    unsafe_position<DeviceReplySpan>(device_table_entry<DeviceReplySpan>(batch.replies,next_output+slot))=
     DeviceReplySpan(graph[12],placement.offsets.codes,code_count,0u64,0u64);
   }
   write_device_words(batch.input[5].data,u64(written[5])*7u64,request.plans);
   written[5]+=u32(request.plans.words/7u64);
   written[0]+=1;
   work+=request.capacity[1];
   arena+=request.capacity[2];
   next_output+=request.outputs.words;
  }else{
   placement=device_table_row<DeviceBatchPlacement>(placements,rep.query);
  }
  unsafe_position<DeviceBatchPlacement>(device_table_entry<DeviceBatchPlacement>(placements,index))=placement;
  u64 slot_next_358=0u64;
  let slot_end_358=request.outputs.words;
  while(slot_next_358<slot_end_358){
   let slot=slot_next_358;
   slot_next_358+=1u64;
   let span=device_table_entry<DeviceReplySpan>(batch.replies,placement.first_output+slot);
   unsafe_position<DeviceReplySpan>(span).count+=1u64;
  }
 }
 u64 output=0u64;
 u64 end=0u64;
 while(output<batch.outputs){
  let span=device_table_entry<DeviceReplySpan>(batch.replies,output);
  end+=unsafe_position<DeviceReplySpan>(span).count;
  unsafe_position<DeviceReplySpan>(span).begin=end;
  output+=1u64;
 }
 u64 request_index=count;
 while(request_index>0u64){
  request_index-=1u64;
  let request=device_table_row<DeviceBatchRequest>(requests,request_index);
  let first=device_table_row<DeviceBatchPlacement>(placements,request_index).first_output;
  u64 slot=request.outputs.words;
  while(slot>0u64){
   slot-=1u64;
   let span=device_table_entry<DeviceReplySpan>(batch.replies,first+slot);
   unsafe_position<DeviceReplySpan>(span).begin-=1u64;
   let recipient=device_table_entry<DeviceBatchRecipient>(batch.recipients,unsafe_position<DeviceReplySpan>(span).begin);
   unsafe_position<DeviceBatchRecipient>(recipient)=DeviceBatchRecipient(first+slot,request_index,slot);
  }
 }
 let layers=pack_device_layers(requests,representatives,count,u32(size.rows[6]),
  batch.input[6].data,batch.input[7].data,layer_cursors);
 batch.widest=layers.width;
 return batch;
}


extern "C" DevicePackedBatch join_device_graphs(address requests,u64 count) on cpu {
 u64 layers=0u64;
 u64 index_next_373=0u64;
 let index_end_373=count;
 while(index_next_373<index_end_373){
  let index=index_next_373;
  index_next_373+=1u64;
  let request=device_table_row<DeviceBatchRequest>(requests,index);
  layers=max(layers,request.layers.words/2u64);
 }
 u64 representatives_bytes=count*size_of<DeviceRepresentatives>();
 u64 placements_bytes=count*size_of<DeviceBatchPlacement>();
 u64 order_bytes=count*size_of<u64>();
 address workspace=HeapAlloc(GetProcessHeap(),8,representatives_bytes+placements_bytes+order_bytes+
  layers*size_of<DeviceLayerCursor>());
 if(workspace==address()){abort();}
 address placements=device_batch_address(workspace,representatives_bytes);
 address order=device_batch_address(placements,placements_bytes);
 address cursors=device_batch_address(order,order_bytes);
 identify_device_queries(requests,workspace,count,order);
 let batch=pack_device_batch(requests,workspace,count,placements,cursors);
 HeapFree(GetProcessHeap(),0,workspace);
 return batch;
}

extern "C" void release_device_batch(DevicePackedBatch batch) on cpu {
 HeapFree(GetProcessHeap(),0,batch.allocation);
}

extern "C" u32 restore_device_reply(DeviceReplySpan span,address rows,u32 count) on cpu {
 if(count>span.maximum){return 1;}
 for(index in 0..count){
  address slot=device_table_entry<array<u32,7>>(rows,u64(index));
  u32 code=unsafe_position<array<u32,7>>(slot)[2];
  u32 local=0;
  if(!extract_device_reply_code(span,code,local)){return 2;}
  unsafe_position<array<u32,7>>(slot)[2]=local;
 }
 return 0;
}

extern "C" DeviceSideExtent device_layer_sides(DevicePackedBatch batch,u32 lanes) on cpu {
 return device_side_extent(batch.input[0].data,batch.input[1].data,batch.input[6].data,
  batch.input[7].data,u32(batch.input[6].words/2u64),lanes);
}
