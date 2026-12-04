module bootstrap.ir_call_effects;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;

// Only these instruction views lend nested code to the effect passes.
bool effect_blocks(u32 kind) on cpu {
 return kind==OP_SCOPE || kind==OP_CLEANUP || kind==OP_BRANCH || kind==OP_LOOP_VALUE;
}

DependencyText effect_text(Span bytes) on cpu {
 return DependencyText(bytes.data,bytes.count);
}

i32 compare_effect_name(DependencyText left,DependencyText right) on cpu {
 usize count=left.length<right.length ? left.length : right.length;
 usize index=0u64;
 while(index<count){
  u8 a=unsafe_position<u8>(unsafe_address(address_bits(left.data)+u64(index)));
  u8 b=unsafe_position<u8>(unsafe_address(address_bits(right.data)+u64(index)));
  if(a!=b){return i32(a)-i32(b);}
  index+=1u64;
 }
 return i32(left.length>right.length)-i32(left.length<right.length);
}

bool effect_call(Node source,EffectRead host,u32 explicit_errors) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.contains) {
 View call=host.ir.inspect(source);
 if(explicit_errors!=0 && call.b!=0u64){return true;}
 View target=host.ir.inspect(call.left);
 return target.tag==1 && host.contains(host.known,effect_text(target.first))!=0;
}

bool effect_body(Span code,EffectRead host,u32 explicit_errors) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.contains) {
 usize index=0u64;
 while(index<code.count) {
  View instruction=host.ir.inspect(node_at(code,index,N_INSTRUCTION));
  if(instruction.tag==OP_INVOKE){
   if(effect_call(instruction.left,host,explicit_errors)){return true;}
  }else if(effect_blocks(instruction.tag)){
   if(effect_body(instruction.first,host,explicit_errors)
      || effect_body(instruction.second,host,explicit_errors)){return true;}
  }
  index+=1u64;
 }
 return false;
}
extern "C" void collect_dependencies(Span code,DependencyHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.add) {
 usize index=0u64;
 while(index<code.count) {
  address instruction=unsafe_address(address_bits(code.data)+u64(index)*u64(code.stride));
  DependencyNode item=host.inspect(instruction);
  if(address_bits(item.target)!=0u64){host.add(host.output,item.target);}
  collect_dependencies(item.first,host);
  collect_dependencies(item.second,host);
  index+=1u64;
 }
}

extern "C" void collect_program_dependencies(Span stages,
 cfn<DependencyStage,address> ensures memory(read) inspect,DependencyHost host) on cpu
 requires nonzero(inspect) requires nonzero(host.inspect) requires nonzero(host.add) {
 usize index=0u64;
 while(index<stages.count) {
  address stage=unsafe_address(address_bits(stages.data)+u64(index)*u64(stages.stride));
  DependencyStage item=inspect(stage);
  collect_dependencies(item.body,host);
  collect_dependencies(item.project,host);
  collect_dependencies(item.identity,host);
  collect_dependencies(item.combine,host);
  index+=1u64;
 }
}

bool dependency_local(DependencyUnit unit,DependencyOwner owner) on cpu {
 if(owner.present==0){return true;}
 if(unit.name.length!=owner.name.length){return false;}
 usize index=0u64;
 while(index<owner.name.length) {
  u8 left=unsafe_position<u8>(unsafe_address(address_bits(unit.name.data)+u64(index)));
  u8 right=unsafe_position<u8>(unsafe_address(address_bits(owner.name.data)+u64(index)));
  if(left!=right){return false;}
  index+=1u64;
 }
 return true;
}

extern "C" void seed_dependencies(DependencySeedHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.lookup) requires nonzero(host.push) {
 while(true) {
  address name=host.next(host.iterator);
  if(address_bits(name)==0u64){return;}
  DependencyUnit unit=host.lookup(host.units,name);
  if(unit.body.count!=0u64 && dependency_local(unit,host.owner)){host.push(host.pending,unit.body);}
 }
}

void expand_dependency_body(Span code,DependencyClosureHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.lookup) requires nonzero(host.insert)
 requires nonzero(host.push) requires nonzero(host.pop) {
 usize index=0u64;
 while(index<code.count) {
  address instruction=unsafe_address(address_bits(code.data)+u64(index)*u64(code.stride));
  DependencyNode item=host.inspect(instruction);
  if(address_bits(item.target)!=0u64 && host.insert(host.required,item.target)!=0) {
   DependencyUnit unit=host.lookup(host.units,item.target);
   if(unit.body.count!=0u64 && dependency_local(unit,host.owner)){host.push(host.pending,unit.body);}
  }
  expand_dependency_body(item.first,host);
  expand_dependency_body(item.second,host);
  index+=1u64;
 }
}

extern "C" void expand_dependencies(DependencyClosureHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.lookup) requires nonzero(host.insert)
 requires nonzero(host.push) requires nonzero(host.pop) {
 while(true) {
  DependencyWork item=host.pop(host.pending);
  if(item.present==0){return;}
  expand_dependency_body(item.body,host);
 }
}

extern "C" u32 frame_other(address roots,usize reg) on cpu {
 usize first=unsafe_position<usize>(roots);
 usize second=unsafe_position<usize>(unsafe_address(address_bits(roots)+u64(size_of<usize>())));
 return reg!=first && reg!=second ? 1 : 0;
}

struct EffectNode { EffectUnit unit; usize first_caller; usize last_caller; };
struct EffectEdge { usize caller; usize next; };
struct EffectGraph { ReadStorage nodes; usize count; ReadList edges; };

address effect_node(EffectGraph graph,usize index) on cpu {
 return read_row(graph.nodes,index,size_of<EffectNode>());
}

usize find_effect_node(EffectGraph graph,DependencyText name) on cpu {
 usize first=0u64;
 usize end=graph.count;
 while(first<end){
  usize middle=first+(end-first)/2u64;
  i32 order=compare_effect_name(unsafe_position<EffectNode>(effect_node(graph,middle)).unit.name,name);
  if(order==0){return middle;}
  if(order<0){first=middle+1u64;}else{end=middle;}
 }
 return graph.count;
}

void add_effect_reader(inout EffectGraph graph,usize callee,usize caller) on cpu {
 address row=effect_node(graph,callee);
 EffectNode target=unsafe_position<EffectNode>(row);
 if(target.last_caller==caller){return;}
 unsafe_position<EffectEdge>(append_read(graph.edges,size_of<EffectEdge>()))=EffectEdge(caller,target.first_caller);
 target.first_caller=graph.edges.count;
 target.last_caller=caller;
 unsafe_position<EffectNode>(row)=target;
}

bool frame_call_argument(View call,usize start,address roots,Host ir) on cpu
 requires nonzero(ir.inspect) {
 usize first=start;
 while(first<call.first.count){
  View argument=ir.inspect(node_at(call.first,first,N_ARGUMENT));
  u32 other=argument.tag==0
   ? visit_span(argument.first,roots,c_function(frame_other))
   : visit_reference(argument.left,ir,roots,c_function(frame_other));
  if(other==0){return true;}
  first+=1u64;
 }
 return false;
}

bool register_effect_body(Span code,inout EffectGraph graph,usize caller,Span roots,Host ir,u32 failures) on cpu
 requires nonzero(ir.inspect) {
 usize index=0u64;
 while(index<code.count){
  View instruction=ir.inspect(node_at(code,index,N_INSTRUCTION));
  index+=1u64;
  if(instruction.tag==OP_INVOKE){
   View call=ir.inspect(instruction.left);
   if(failures!=0 && call.b!=0u64){return true;}
   View target=ir.inspect(call.left);
   if(target.tag==1){
    usize callee=find_effect_node(graph,effect_text(target.first));
    usize argument=1u64;
    if(callee!=graph.count){
     EffectUnit called=unsafe_position<EffectNode>(effect_node(graph,callee)).unit;
     if(unsafe_position<u8>(called.flag)!=u8(0)){return true;}
     argument=called.roots.count==0u64 ? 0u64 : 1u64;
     add_effect_reader(graph,callee,caller);
    }
    if(roots.count!=0u64 && frame_call_argument(call,argument,roots.data,ir)){return true;}
    continue;
   }
  }
  if(roots.count!=0u64 && visit_instruction(instruction,ir,roots.data,c_function(frame_other))==0){return true;}
  if(effect_blocks(instruction.tag)
     && (register_effect_body(instruction.first,graph,caller,roots,ir,failures)
         || register_effect_body(instruction.second,graph,caller,roots,ir,failures))){return true;}
 }
 return false;
}

extern "C" void infer_call_effects(usize count,address cursor,cfn<EffectUnit,address> next,Host ir,u32 failures) on cpu
 requires nonzero(next) requires nonzero(ir.inspect) {
 ReadStorage empty=ReadStorage(unsafe_address(0u64),0u64);
 EffectGraph graph=EffectGraph(empty,count,ReadList(empty,0u64));
 reserve_reads(graph.nodes,count,size_of<EffectNode>(),0);
 usize index=0u64;
 while(index<count){
  unsafe_position<EffectNode>(effect_node(graph,index))=EffectNode(next(cursor),0u64,count);
  index+=1u64;
 }

 ReadList ready=ReadList(empty,0u64);
 index=0u64;
 while(index<count){
  EffectUnit unit=unsafe_position<EffectNode>(effect_node(graph,index)).unit;
  if(unsafe_position<u8>(unit.flag)!=u8(0)
     || (unit.roots.count!=0u64 && visit_span(unit.outputs,unit.roots.data,c_function(frame_other))==0)
     || register_effect_body(unit.code,graph,index,unit.roots,ir,failures)){
   unsafe_position<u8>(unit.flag)=u8(1);
   unsafe_position<usize>(append_read(ready,size_of<usize>()))=index;
  }
  index+=1u64;
 }

 index=0u64;
 while(index<ready.count){
  usize callee=unsafe_position<usize>(read_row(ready.storage,index,size_of<usize>()));
  usize reader=unsafe_position<EffectNode>(effect_node(graph,callee)).first_caller;
  index+=1u64;
  while(reader!=0u64){
   EffectEdge edge=unsafe_position<EffectEdge>(read_row(graph.edges.storage,reader-1u64,size_of<EffectEdge>()));
   EffectUnit unit=unsafe_position<EffectNode>(effect_node(graph,edge.caller)).unit;
   if(unsafe_position<u8>(unit.flag)==u8(0)){
    unsafe_position<u8>(unit.flag)=u8(1);
    unsafe_position<usize>(append_read(ready,size_of<usize>()))=edge.caller;
   }
   reader=edge.next;
  }
 }
 release_reads(ready.storage);
 release_reads(graph.edges.storage);
 release_reads(graph.nodes);
}
