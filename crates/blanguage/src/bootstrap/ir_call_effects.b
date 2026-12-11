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

bool effect_call(Node source,address known,Host ir,cfn<u32,address,DependencyText> contains,u32 explicit_errors) on cpu
 requires nonzero(ir.inspect) requires nonzero(contains) {
 View call=ir.inspect(source);
 if(explicit_errors!=0 && call.b!=0u64){return true;}
 View target=ir.inspect(call.left);
 return target.tag==1 && contains(known,effect_text(target.first))!=0;
}

bool effect_body(Span code,address known,Host ir,cfn<u32,address,DependencyText> contains,u32 explicit_errors) on cpu
 requires nonzero(ir.inspect) requires nonzero(contains) {
 usize index=0u64;
 while(index<code.count) {
  View instruction=ir.inspect(node_at(code,index,N_INSTRUCTION));
  if(instruction.tag==OP_INVOKE){
   if(effect_call(instruction.left,known,ir,contains,explicit_errors)){return true;}
  }else if(effect_blocks(instruction.tag)){
   if(effect_body(instruction.first,known,ir,contains,explicit_errors)
      || effect_body(instruction.second,known,ir,contains,explicit_errors)){return true;}
  }
  index+=1u64;
 }
 return false;
}
DependencyText dependency_target(View instruction,Host ir) on cpu requires nonzero(ir.inspect) {
 Node node;
 if (instruction.tag==OP_INVOKE) { node=ir.inspect(instruction.left).left; }
 else if (instruction.tag==OP_FUNCTION_ADDRESS) { node=instruction.left; }
 else { return DependencyText(address(),0u64); }
 View target=ir.inspect(node);
 return target.tag==1 ? effect_text(target.first) : DependencyText(address(),0u64);
}

extern "C" void collect_dependencies(Span code,address output,Host ir,cfn<u32,address,DependencyText> add) on cpu
 requires nonzero(ir.inspect) requires nonzero(add) {
 usize index=0u64;
 while (index<code.count) {
  View instruction=ir.inspect(node_at(code,index,N_INSTRUCTION));
  index+=1u64;
  if (effect_blocks(instruction.tag)) {
   collect_dependencies(instruction.first,output,ir,add);
   collect_dependencies(instruction.second,output,ir,add);
  } else {
   DependencyText name=dependency_target(instruction,ir);
   if (name.data!=address()) { add(output,name); }
  }
 }
}

extern "C" void collect_program_dependencies(Span stages,address output,Host ir,cfn<u32,address,DependencyText> add) on cpu
 requires nonzero(ir.inspect) requires nonzero(add) {
 usize index=0u64;
 while (index<stages.count) {
  View stage=ir.inspect(node_at(stages,index,N_STAGE));
  index+=1u64;
  collect_dependencies(stage.first,output,ir,add);
  View operation=ir.inspect(stage.left);
  // CustomReduce, CustomScan and CustomSegmentedReduce lend the same value bodies.
  if (operation.tag>=2 && operation.tag<=4) {
   View reduction=ir.inspect(operation.left);
   if (reduction.first.count!=0u64) {
    collect_dependencies(ir.inspect(node_at(reduction.first,0u64,N_VALUE_CODE)).first,output,ir,add);
   }
   collect_dependencies(ir.inspect(reduction.left).first,output,ir,add);
   collect_dependencies(ir.inspect(reduction.right).first,output,ir,add);
  }
 }
}

void queue_dependency(inout ReadList pending,DependencyUnit unit,DependencyText owner) on cpu {
 if (unit.body.count!=0u64 && (owner.data==address() || compare_effect_name(unit.name,owner)==0)) {
  unsafe_position<Span>(append_read(pending,size_of<Span>()))=unit.body;
 }
}

void expand_dependency_body(Span code, address units, address required, DependencyText owner, Host ir,
    cfn<DependencyUnit, address, DependencyText> ensures memory(read) lookup,
    cfn<u32, address, DependencyText> insert, inout ReadList pending) on cpu
    requires nonzero(ir.inspect) requires nonzero(lookup) requires nonzero(insert) {
    usize index = 0u64;
    while (index < code.count) {
        View instruction = ir.inspect(node_at(code, index, N_INSTRUCTION));
        index += 1u64;
        if (effect_blocks(instruction.tag)) {
            expand_dependency_body(instruction.first, units, required, owner, ir, lookup, insert, pending);
            expand_dependency_body(instruction.second, units, required, owner, ir, lookup, insert, pending);
        } else {
            DependencyText name = dependency_target(instruction, ir);
            if (name.data != address() && insert(required, name) != 0) {
                queue_dependency(pending, lookup(units, name), owner);
            }
        }
    }
}

extern "C" void close_dependencies(address roots, usize count, address units, address required,
    DependencyText owner, Host ir,
    cfn<DependencyUnit, address, DependencyText> ensures memory(read) lookup,
    cfn<u32, address, DependencyText> insert) on cpu
    requires nonzero(ir.inspect) requires nonzero(lookup) requires nonzero(insert) {
    ReadList pending = ReadList(ReadStorage(address(), 0u64), 0u64);
    usize index = 0u64;
    while (index < count) {
        DependencyText name = unsafe_position<DependencyText>(
            unsafe_address(address_bits(roots) + index * size_of<DependencyText>()));
        queue_dependency(pending, lookup(units, name), owner);
        index += 1u64;
    }
    while (pending.count != 0u64) {
        pending.count -= 1u64;
        Span body = unsafe_position<Span>(read_row(pending.storage, pending.count, size_of<Span>()));
        expand_dependency_body(body, units, required, owner, ir, lookup, insert, pending);
    }
    release_reads(pending.storage);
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

extern "C" void infer_call_effects(address units, usize count, Host ir, u32 failures) on cpu
    requires nonzero(ir.inspect) {
    ReadStorage empty = ReadStorage(unsafe_address(0u64), 0u64);
    EffectGraph graph = EffectGraph(empty, count, ReadList(empty, 0u64));
    reserve_reads(graph.nodes, count, size_of<EffectNode>(), 0);
    usize index = 0u64;
    while (index < count) {
        EffectUnit row = unsafe_position<EffectUnit>(
            unsafe_address(address_bits(units) + index * size_of<EffectUnit>()));
        unsafe_position<EffectNode>(effect_node(graph, index)) = EffectNode(row, 0u64, count);
        index += 1u64;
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

