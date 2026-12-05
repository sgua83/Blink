module bootstrap.device_graph_layout;
import bootstrap.names;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address storage) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

u64 obligation_sum(u64 left,u64 right) on cpu {
 u64 maximum=18446744073709551615u64;
 return left>maximum-right ? maximum : left+right;
}

struct PackedRequiredNode {
 u32 left;
 u32 right;
 u32 kind;
 u32 leaf_start;
 u32 leaf_count;
 u32 users;
};
struct DeviceExtent { u64 facts; u64 height; };

// Kind 4 is a completed disjunction whose additions a conjunction still checks.
// Kind 5 is a fact leaf with its own environment-scope job.
bool packed_join(u32 kind) on cpu { return kind==2 || kind==3; }
bool packed_fact_leaf(u32 kind) on cpu { return kind==1 || kind==4; }
bool packed_disjunction(u32 kind) on cpu { return kind==3 || kind==4; }

const u32 ENVELOPE_NONE=4294967295;
const u32 ENVELOPE_INLINE=2147483648;

struct EnvelopeOrder {
 DeviceEnvelopeInput input;
 address components;
};

address envelope_position<T>(address rows,u32 index) on cpu {
 return unsafe_address(address_bits(rows)+u64(index)*size_of<T>());
}

array<u32,7> envelope_fact(DeviceEnvelopeInput input,u32 index) on cpu {
 return unsafe_position<array<u32,7>>(envelope_position<array<u32,7>>(input.facts,index));
}

array<u32,8> envelope_code(DeviceEnvelopeInput input,u32 code) on cpu {
 return unsafe_position<array<u32,8>>(envelope_position<array<u32,8>>(input.codes,code));
}

address envelope_component(address components,u32 name) on cpu {
 return envelope_position<DeviceEnvelopeComponent>(components,name);
}

u32 envelope_find(address components,u32 input) on cpu {
 u32 name=input;
 while(true) {
  address at=envelope_component(components,name);
  u32 parent=unsafe_position<DeviceEnvelopeComponent>(at).parent;
  if(parent==name){return name;}
  u32 head=unsafe_position<DeviceEnvelopeComponent>(envelope_component(components,parent)).parent;
  unsafe_position<DeviceEnvelopeComponent>(at).parent=head;
  name=head;
 }
}

bool envelope_join(address components,u32 left,u32 right) on cpu {
 u32 a=envelope_find(components,left);
 u32 b=envelope_find(components,right);
 if(a==b){return false;}
 unsafe_position<DeviceEnvelopeComponent>(envelope_component(components,max(a,b))).parent=min(a,b);
 return true;
}

void envelope_refresh(address components,u32 names) on cpu {
 for(name in 0..names) {
  u32 root=envelope_find(components,name);
  unsafe_position<DeviceEnvelopeComponent>(envelope_component(components,name)).root=root;
 }
}

u32 envelope_root(address components,u32 name) on cpu {
 if(name>=ENVELOPE_INLINE){return name;}
 return unsafe_position<DeviceEnvelopeComponent>(envelope_component(components,name)).root;
}

u64 envelope_size(address components,u32 name) on cpu {
 return u64(unsafe_position<DeviceEnvelopeComponent>(envelope_component(components,name)).count);
}

array<u32,3> envelope_expression(EnvelopeOrder order,u32 index) on cpu {
 array<u32,7> fact=envelope_fact(order.input,index);
 array<u32,8> code=envelope_code(order.input,fact[2]);
 return array<u32,3>(code[5],envelope_root(order.components,code[6]),envelope_root(order.components,code[7]));
}

extern "C" bool envelope_expression_before(address left,address right,address context) on cpu {
 EnvelopeOrder order=unsafe_position<EnvelopeOrder>(context);
 array<u32,3> a=envelope_expression(order,unsafe_position<u32>(left));
 array<u32,3> b=envelope_expression(order,unsafe_position<u32>(right));
 for(field in 0..3) {
  if(a[field]!=b[field]){return a[field]<b[field];}
 }
 return false;
}

void envelope_computed_roots(EnvelopeOrder order,address indices,u32 count) on cpu {
 while(count>1) {
  sort_rows<u32>(indices,u64(count),address_of(order),c_function(envelope_expression_before));
  bool changed=false;
  u32 previous=unsafe_position<u32>(indices);
  for(at in 1..count) {
   u32 index=unsafe_position<u32>(envelope_position<u32>(indices,at));
   array<u32,3> current=envelope_expression(order,index);
   array<u32,3> prior=envelope_expression(order,previous);
   if(current[0]==prior[0]&&current[1]==prior[1]&&current[2]==prior[2]) {
    changed=envelope_join(order.components,envelope_fact(order.input,previous)[0],
     envelope_fact(order.input,index)[0])||changed;
   }
   previous=index;
  }
  if(!changed){break;}
  envelope_refresh(order.components,order.input.names);
 }
}

array<u32,8> envelope_key(EnvelopeOrder order,u32 index) on cpu {
 array<u32,7> fact=envelope_fact(order.input,index);
 u32 code=fact[2];
 u32 root=envelope_root(order.components,fact[0]);
 if(code>=ENVELOPE_INLINE){return array<u32,8>(3,root,code,0,fact[3],fact[4],fact[5],fact[6]);}
 u32 kind=envelope_code(order.input,code)[0];
 if(kind==6||kind==9){return array<u32,8>(1,fact[0],code,fact[1],fact[3],fact[4],fact[5],fact[6]);}
 if(kind==0){return array<u32,8>(0,fact[0],0,0,0,0,0,0);}
 return array<u32,8>(2,root,code,0,0,0,0,0);
}

extern "C" bool envelope_fact_before(address left,address right,address context) on cpu {
 EnvelopeOrder order=unsafe_position<EnvelopeOrder>(context);
 array<u32,8> a=envelope_key(order,unsafe_position<u32>(left));
 array<u32,8> b=envelope_key(order,unsafe_position<u32>(right));
 for(field in 0..8) {
  if(a[field]!=b[field]){return a[field]<b[field];}
 }
 return false;
}

u64 envelope_product(u64 value,u64 multiplier) on cpu {
 if(multiplier==0u64){return 0u64;}
 u64 maximum=18446744073709551615u64;
 return value>maximum/multiplier ? maximum : value*multiplier;
}

extern "C" DeviceFactEnvelope device_fact_envelope(DeviceEnvelopeInput input) on cpu {
 let heap=GetProcessHeap();
 usize component_bytes=u64(input.names)*size_of<DeviceEnvelopeComponent>();
 usize bytes=component_bytes+u64(input.count)*size_of<u32>();
 address components=HeapAlloc(heap,0,bytes);
 if(components==address()){abort();}
 address indices=unsafe_address(address_bits(components)+component_bytes);
 EnvelopeOrder order=EnvelopeOrder(input,components);
 for(name in 0..input.names) {
  unsafe_position<DeviceEnvelopeComponent>(envelope_component(components,name))=
   DeviceEnvelopeComponent(name,name,0);
 }
 for(name in 0..input.names) {
  u32 root=unsafe_position<u32>(envelope_position<u32>(input.roots,name));
  if(root!=ENVELOPE_NONE){envelope_join(components,name,root);}
 }
 u32 expressions=0;
 for(index in 0..input.count) {
  array<u32,7> fact=envelope_fact(input,index);
  if(fact[2]==0) {
   envelope_join(components,fact[0],fact[1]);
  }else if(fact[2]<ENVELOPE_INLINE && envelope_code(input,fact[2])[5]!=ENVELOPE_NONE) {
   unsafe_position<u32>(envelope_position<u32>(indices,expressions))=index;
   expressions+=1;
  }
 }
 envelope_refresh(components,input.names);
 envelope_computed_roots(order,indices,expressions);

 for(name in 0..input.names) {
  u32 root=envelope_root(components,name);
  unsafe_position<DeviceEnvelopeComponent>(envelope_component(components,root)).count+=1;
 }
 u64 equalities=0u64;
 u64 equalities_per_join=0u64;
 u64 largest=0u64;
 for(name in 0..input.names) {
  u64 count=envelope_size(components,name);
  largest=max(largest,count);
  if(count>1u64) {
   equalities+=count*count;
   equalities_per_join+=count;
  }
 }
 u32 facts=0;
 u32 limits=0;
 for(index in 0..input.count) {
  array<u32,7> fact=envelope_fact(input,index);
  if(fact[2]==0 && (fact[0]!=fact[1] || envelope_size(components,envelope_root(components,fact[0]))!=1u64)) {
   continue;
  }
  if(fact[2]<ENVELOPE_INLINE) {
   u32 kind=envelope_code(input,fact[2])[0];
   if(kind==2||kind==3){limits=1;}
  }
  unsafe_position<u32>(envelope_position<u32>(indices,facts))=index;
  facts+=1;
 }
 sort_rows<u32>(indices,u64(facts),address_of(order),c_function(envelope_fact_before));
 u64 pair_rows=0u64;
 u64 projected_names=0u64;
 u64 original_bits=0u64;
 u64 bit_shapes=0u64;
 array<u32,8> previous=array<u32,8>(ENVELOPE_NONE,0,0,0,0,0,0,0);
 for(at in 0..facts) {
  u32 index=unsafe_position<u32>(envelope_position<u32>(indices,at));
  array<u32,8> key=envelope_key(order,index);
  bool same=true;
  for(field in 0..8) {
   if(key[field]!=previous[field]){same=false;break;}
  }
  if(same){continue;}
  u32 category=key[0];
  if(category<=1) {
   pair_rows+=1u64;
  }else{
   u64 count=envelope_size(components,key[1]);
   if(category==2) {
    projected_names+=count;
   }else{
    original_bits+=count;
    if(previous[0]!=category||previous[1]!=key[1]||previous[2]!=key[2]) {
     bit_shapes=obligation_sum(bit_shapes,count*count);
    }
   }
  }
  previous=key;
 }
 u64 known=obligation_sum(original_bits,envelope_product(bit_shapes,input.alternatives));
 u64 projection=obligation_sum(projected_names,known);
 u64 universe=obligation_sum(obligation_sum(equalities,pair_rows),projection);
 HeapFree(heap,0,components);
 return DeviceFactEnvelope(universe,projection,largest==0u64 ? 0u64 : largest-1u64,
  equalities_per_join,known,limits);
}


DeviceExtent device_extent(address scratch,usize index) on cpu {
 return unsafe_position<DeviceExtent>(unsafe_address(address_bits(scratch)+u64(index)*size_of<DeviceExtent>()));
}

u64 projected_extent(u64 facts,DeviceFactEnvelope envelope) on cpu {
 u64 copies=envelope.copies_per_fact;
 if(copies==0u64){return 0u64;}
 if(facts>envelope.projection/copies){return envelope.projection;}
 return facts*copies;
}

// Topology is private to the prepared device query. Recognize results that
// already follow from its leaf classifications before laying out live ranges.
void device_prune(address nodes,usize count,u32 environment) on cpu {
 usize at=0u64;
 while(at<count){
  address slot=unsafe_address(address_bits(nodes)+u64(at)*size_of<PackedRequiredNode>());
  PackedRequiredNode node=unsafe_position<PackedRequiredNode>(slot);
  if(packed_join(node.kind)){
   PackedRequiredNode left=unsafe_position<PackedRequiredNode>(unsafe_address(
    address_bits(nodes)+u64(node.left)*size_of<PackedRequiredNode>()));
   PackedRequiredNode right=unsafe_position<PackedRequiredNode>(unsafe_address(
    address_bits(nodes)+u64(node.right)*size_of<PackedRequiredNode>()));
   if((node.kind==2&&(left.kind==0||right.kind==0))||(node.kind==3&&left.kind==0&&right.kind==0)){
    unsafe_position<PackedRequiredNode>(slot).kind=0;
   }else if(node.kind==3&&environment==0&&
            ((packed_fact_leaf(left.kind)&&left.leaf_count==0)||(packed_fact_leaf(right.kind)&&right.leaf_count==0))){
    unsafe_position<PackedRequiredNode>(slot).kind=1;
    unsafe_position<PackedRequiredNode>(slot).leaf_count=0;
   }
  }
  at+=1u64;
 }
}

bool device_extents(DeviceFrontierBuffers buffers,DeviceFactEnvelope envelope) on cpu {
 u64 maximum=18446744073709551615u64;
 u64 word_limit=4294967295u64;
 u64 environment=u64(buffers.environment);
 usize at=0u64;
 while(at<buffers.count){
  usize index=at;
  at+=1u64;
  if(unsafe_position<u8>(frontier_address<u8>(buffers.live,index))==u8(0)){continue;}
  PackedRequiredNode node=frontier_node(buffers,index);
  DeviceExtent extent=DeviceExtent(0u64,0u64);
  if(packed_fact_leaf(node.kind)){
   extent.facts=u64(node.leaf_count);
  }else if(node.kind==5){
   extent=DeviceExtent(u64(node.leaf_count),1u64);
  }else if(packed_join(node.kind)){
   DeviceExtent left=device_extent(buffers.extents,u64(node.left));
   DeviceExtent right=device_extent(buffers.extents,u64(node.right));
   extent.height=max(left.height,right.height)+1u64;
   if(node.kind==2){
    extent.facts=min(left.facts+right.facts,envelope.universe);
   }else{
    u64 left_alias=projected_extent(left.facts+environment,envelope);
    u64 right_alias=projected_extent(right.facts+environment,envelope);
    if(left_alias>maximum-left.facts||right_alias>maximum-right.facts){return false;}
    u64 left_terms=left.facts+left_alias;
    u64 right_terms=right.facts+right_alias;
    u64 overlap=min(left_terms,right_terms);
    u64 bounds=envelope.limits!=0 ? overlap : 0u64;
    u64 known_bits=min(obligation_sum(left_terms,right_terms),envelope.known_bits);
    u64 common=obligation_sum(obligation_sum(overlap,bounds),envelope.equalities_per_join);
    common=min(obligation_sum(common,known_bits),envelope.universe);
    extent.facts=max(common,max(left.facts,right.facts));
   }
  }
  if(extent.facts>=word_limit-1u64){return false;}
  unsafe_position<DeviceExtent>(frontier_address<DeviceExtent>(buffers.extents,index))=extent;
 }
 return true;
}

const u32 FRONTIER_END=4294967295;
struct FrontierMove {
 u32 after;
 u32 free_next;
 u32 free_begin;
 u32 free_count;
};
struct FrontierAllocation {
 u32 valid;
 u32 begin;
 u32 next;
 u32 end;
};

address frontier_address<T>(address base,usize at) on cpu {
 return unsafe_address(address_bits(base)+at*size_of<T>());
}

PackedRequiredNode frontier_node(DeviceFrontierBuffers buffers,usize at) on cpu {
 return unsafe_position<PackedRequiredNode>(frontier_address<PackedRequiredNode>(buffers.nodes,at));
}

DeviceFrontierNode frontier_plan(DeviceFrontierBuffers buffers,usize at) on cpu {
 return unsafe_position<DeviceFrontierNode>(frontier_address<DeviceFrontierNode>(buffers.plans,at));
}

DeviceFrontierLevel frontier_level(DeviceFrontierBuffers buffers,usize at) on cpu {
 return unsafe_position<DeviceFrontierLevel>(frontier_address<DeviceFrontierLevel>(buffers.levels,at));
}

FrontierMove frontier_move(DeviceFrontierBuffers buffers,u32 at) on cpu {
 return unsafe_position<FrontierMove>(frontier_address<FrontierMove>(buffers.moves,u64(at)));
}

void frontier_link(DeviceFrontierBuffers buffers,u32 at,u32 next) on cpu {
 unsafe_position<FrontierMove>(frontier_address<FrontierMove>(buffers.moves,u64(at))).free_next=next;
}

void frontier_last_use(DeviceFrontierBuffers buffers,u32 id,u32 level) on cpu {
 DeviceFrontierNode node=frontier_plan(buffers,u64(id));
 if(level>node.last_use) {
  unsafe_position<DeviceFrontierNode>(frontier_address<DeviceFrontierNode>(buffers.plans,u64(id))).last_use=level;
 }
}

u32 frontier_output(address outputs,usize index) on cpu {
 return unsafe_position<u32>(frontier_address<u32>(outputs,index));
}

// The live postorder determines logical regions before any physical locations are assigned.
extern "C" u32 device_pruned_reachability(address nodes,usize count,u32 environment,
                                         address live,address outputs,usize output_count) on cpu {
 if(output_count==0u64){return 0;}
 device_prune(nodes,count,environment);
 usize highest=0u64;
 usize index=0u64;
 while(index<output_count){
  usize root=u64(frontier_output(outputs,index));
  if(root>=count){return 0;}
  unsafe_position<u8>(frontier_address<u8>(live,root))=u8(1);
  highest=max(highest,root);
  index+=1u64;
 }
 usize at=highest+1u64;
 while(at!=0u64){
  at-=1u64;
  if(unsafe_position<u8>(frontier_address<u8>(live,at))==u8(0)){continue;}
  PackedRequiredNode node=unsafe_position<PackedRequiredNode>(frontier_address<PackedRequiredNode>(nodes,at));
  if(packed_join(node.kind)){
   unsafe_position<u8>(frontier_address<u8>(live,u64(node.left)))=u8(1);
   unsafe_position<u8>(frontier_address<u8>(live,u64(node.right)))=u8(1);
  }
 }
 return 1;
}

bool frontier_nodes(DeviceFrontierBuffers buffers,u32 layers,DeviceFactEnvelope envelope) on cpu {
 u64 at=0u64;
 while(at<=u64(layers)){
  unsafe_position<DeviceFrontierLevel>(frontier_address<DeviceFrontierLevel>(buffers.levels,at))=
   DeviceFrontierLevel(0,0,FRONTIER_END);
  at+=1u64;
 }
 // Live children already have their own plan when a parent records their last use.
 at=0u64;
 while(at<buffers.count){
  if(unsafe_position<u8>(frontier_address<u8>(buffers.live,at))==u8(0)){
   unsafe_position<DeviceFrontierNode>(frontier_address<DeviceFrontierNode>(buffers.plans,at))=
    DeviceFrontierNode(FRONTIER_END,0,0,0,0,0,0);
   at+=1u64;
   continue;
  }
  PackedRequiredNode row=frontier_node(buffers,at);
  DeviceExtent extent=device_extent(buffers.extents,at);
  u32 level=u32(extent.height);
  DeviceFrontierNode plan=DeviceFrontierNode(level,level,0,0,0,0,0);
  if(packed_join(row.kind)){
   frontier_last_use(buffers,row.left,level);
   frontier_last_use(buffers,row.right,level);
  }
  if(level!=0){
   plan.facts_limit=u32(extent.facts);
   if(row.kind==3) {
    DeviceExtent a=device_extent(buffers.extents,u64(row.left));
    DeviceExtent b=device_extent(buffers.extents,u64(row.right));
    u64 p=projected_extent(max(a.facts,b.facts)+u64(buffers.environment),envelope);
    if(p>u64(FRONTIER_END)) { return false; }
    plan.projection_limit=u32(p);
   }
   address level_at=frontier_address<DeviceFrontierLevel>(buffers.levels,u64(level));
   unsafe_position<DeviceFrontierLevel>(level_at).count=frontier_level(buffers,u64(level)).count+1;
  }
  unsafe_position<DeviceFrontierNode>(frontier_address<DeviceFrontierNode>(buffers.plans,at))=plan;
  at+=1u64;
 }
 // Each output is read after the fence for its own level, before
 // ranges due to expire become available to the next level.
 return true;
}

u32 frontier_jobs(DeviceFrontierBuffers buffers,u32 layers) on cpu {
 u32 jobs=0;
 for(level in 0..layers){
  address slot=frontier_address<DeviceFrontierLevel>(buffers.levels,u64(level));
  u32 count=frontier_level(buffers,u64(level)).count;
  unsafe_position<DeviceFrontierLevel>(slot).begin=jobs;
  unsafe_position<DeviceFrontierLevel>(slot).count=0;
  jobs+=count;
 }
 u64 index=0u64;
 while(index<buffers.count){
  DeviceFrontierNode node=frontier_plan(buffers,index);
  if(node.level==FRONTIER_END){index+=1u64;continue;}
  if(node.level!=0){
   DeviceFrontierLevel level=frontier_level(buffers,u64(node.level));
   u32 job=level.begin+level.count;
   unsafe_position<u32>(frontier_address<u32>(buffers.jobs,u64(job)))=u32(index);
   unsafe_position<DeviceFrontierLevel>(frontier_address<DeviceFrontierLevel>(
       buffers.levels,u64(node.level))).count=level.count+1;
  }
  u32 retiring=node.last_use+1;
  address slot=frontier_address<DeviceFrontierLevel>(buffers.levels,u64(retiring));
  u32 after=frontier_level(buffers,u64(retiring)).release_head;
  unsafe_position<FrontierMove>(frontier_address<FrontierMove>(buffers.moves,index))=
   FrontierMove(after,FRONTIER_END,0,0);
  if(node.facts_limit!=0) {
   unsafe_position<DeviceFrontierLevel>(slot).release_head=u32(index);
  }
  index+=1u64;
 }
 return jobs;
}

u32 frontier_release(DeviceFrontierBuffers buffers,u32 head,u32 id) on cpu {
 DeviceFrontierNode plan=frontier_plan(buffers,u64(id));
 u32 begin=plan.facts_begin;
 u32 count=plan.facts_limit;
 u32 before=FRONTIER_END;
 u32 next=head;
 while(next!=FRONTIER_END){
  FrontierMove item=frontier_move(buffers,next);
  if(item.free_begin>begin){break;}
  before=next;
  next=item.free_next;
 }
 if(next!=FRONTIER_END){
  FrontierMove item=frontier_move(buffers,next);
  if(begin+count==item.free_begin){
   count+=item.free_count;
   next=item.free_next;
  }
 }
 if(before!=FRONTIER_END) {
  FrontierMove prior=frontier_move(buffers,before);
  if(prior.free_begin+prior.free_count==begin){
   address slot=frontier_address<FrontierMove>(buffers.moves,u64(before));
   unsafe_position<FrontierMove>(slot).free_count=prior.free_count+count;
   unsafe_position<FrontierMove>(slot).free_next=next;
   return head;
  }
  frontier_link(buffers,before,id);
 }
 address slot=frontier_address<FrontierMove>(buffers.moves,u64(id));
 unsafe_position<FrontierMove>(slot).free_begin=begin;
 unsafe_position<FrontierMove>(slot).free_count=count;
 unsafe_position<FrontierMove>(slot).free_next=next;
 return before==FRONTIER_END ? id : head;
}

FrontierAllocation frontier_take(DeviceFrontierBuffers buffers,u32 initial_head,u32 end,u32 size) on cpu {
 u32 head=initial_head;
 if(size==0){return FrontierAllocation(1,0,head,end);}
 u32 prior=FRONTIER_END;
 u32 at=head;
 while(at!=FRONTIER_END){
  FrontierMove item=frontier_move(buffers,at);
  if(item.free_count>=size){
   if(item.free_count==size){
    if(prior==FRONTIER_END){head=item.free_next;}
    else{frontier_link(buffers,prior,item.free_next);}
   }else{
    address slot=frontier_address<FrontierMove>(buffers.moves,u64(at));
    unsafe_position<FrontierMove>(slot).free_begin=item.free_begin+size;
    unsafe_position<FrontierMove>(slot).free_count=item.free_count-size;
   }
   return FrontierAllocation(1,item.free_begin,head,end);
  }
  prior=at;
  at=item.free_next;
 }
 if(u64(end)+u64(size)>u64(FRONTIER_END)){return FrontierAllocation(0,0,head,end);}
 return FrontierAllocation(1,end,head,end+size);
}

u64 frontier_class_words(DeviceFrontierBuffers buffers,PackedRequiredNode node) on cpu {
 if(node.kind==5){return 0u64;}
 u64 names=u64(buffers.names);
 if(node.kind==3){
  DeviceExtent left=device_extent(buffers.extents,u64(node.left));
  DeviceExtent right=device_extent(buffers.extents,u64(node.right));
  // Each side indexes its original facts in its own sparse table.
  return 6u64*names+4u64+2u64*(left.facts+right.facts)+2u64;
 }
 u64 left=packed_disjunction(frontier_node(buffers,u64(node.left)).kind) ? names : 0u64;
 u64 right=packed_disjunction(frontier_node(buffers,u64(node.right)).kind) ? names : 0u64;
 return left+right;
}

extern "C" DeviceFrontierLayout device_region_frontier_layout(DeviceFrontierBuffers buffers,DeviceFactEnvelope envelope,
                                                               address outputs,usize output_count) on cpu {
 DeviceFrontierLayout rejected=DeviceFrontierLayout(0,0,0,0,0,0,0,0);
 if(output_count==0u64){return rejected;}
 if(!device_extents(buffers,envelope)){return rejected;}
 u64 depth=0u64;
 u64 facts=0u64;
 usize index=0u64;
 while(index<output_count){
  usize root=u64(frontier_output(outputs,index));
  if(root>=buffers.count){return rejected;}
  DeviceExtent extent=device_extent(buffers.extents,root);
  depth=max(depth,extent.height);
  facts=max(facts,extent.facts);
  index+=1u64;
 }
 if(depth+2u64>u64(FRONTIER_END)){return rejected;}
 u32 layers=u32(depth)+1;
 if(!frontier_nodes(buffers,layers,envelope)){return rejected;}
 u32 jobs=frontier_jobs(buffers,layers);
 DeviceFrontierLayout layout=DeviceFrontierLayout(1,0,0,0,layers,jobs,0,0);
 u32 head=FRONTIER_END;
 for(layer in 0..layers) {
  DeviceFrontierLevel level=frontier_level(buffers,u64(layer));
  u32 expired=level.release_head;
  while(expired!=FRONTIER_END){
   u32 after=frontier_move(buffers,expired).after;
   head=frontier_release(buffers,head,expired);
   expired=after;
  }
  u64 projection=0u64;
  u64 classes=0u64;
  layout.widest=max(layout.widest,level.count);
  for(job in level.begin..level.begin+level.count){
   u32 id=unsafe_position<u32>(frontier_address<u32>(buffers.jobs,u64(job)));
   DeviceFrontierNode plan=frontier_plan(buffers,u64(id));
   FrontierAllocation next=frontier_take(buffers,head,layout.facts,plan.facts_limit);
   if(next.valid==0){return rejected;}
   plan.facts_begin=next.begin;
   head=next.next;
   layout.facts=next.end;
   plan.projection_begin=u32(projection);
   plan.class_begin=u32(classes);
   projection+=2u64*u64(plan.projection_limit);
   classes+=frontier_class_words(buffers,frontier_node(buffers,u64(id)));
   if(projection>u64(FRONTIER_END)||classes>u64(FRONTIER_END)){return rejected;}
   unsafe_position<DeviceFrontierNode>(frontier_address<DeviceFrontierNode>(buffers.plans,u64(id)))=plan;
  }
  layout.projection=max(layout.projection,u32(projection));
  layout.class_words=max(layout.class_words,u32(classes));
 }
 if(u64(layout.facts)+u64(layout.projection)>u64(FRONTIER_END)){return rejected;}
 layout.root_facts=u32(facts);
 return layout;
}

