module bootstrap.ir_reads;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;

enum ReadWorkKind:u32 {Expand=0;Emit=1;Demand=2;};
struct ReadWork {usize id;ReadWorkKind kind;};
struct ReadPrivate {usize id;usize first;usize end;};
struct ReadScratch {
 ReadStorage producers;
 ReadList work;
 ReadList shared;
 ReadList locals;
 ReadList pending;
};
usize read_producer(ReadStorage producers,usize reg) on cpu {
 return unsafe_position<usize>(read_row(producers,reg,size_of<usize>()));
}

struct ReadOperands {address scratch;bool deferred;};
extern "C" u32 read_operand(address context,usize reg) on cpu {
 ReadOperands operands=unsafe_position<ReadOperands>(context);
 if(operands.deferred){
  unsafe_position<ReadWork>(append_read(unsafe_position<ReadScratch>(operands.scratch).work,size_of<ReadWork>()))=ReadWork(reg,ReadWorkKind::Demand);
 }else{
  usize producer=read_producer(unsafe_position<ReadScratch>(operands.scratch).producers,reg);
  if(producer!=0u64){
   unsafe_position<ReadWork>(append_read(unsafe_position<ReadScratch>(operands.scratch).work,size_of<ReadWork>()))=ReadWork(producer-1u64,ReadWorkKind::Expand);
  }
 }
 return 1;
}

void append_read_operands(View inst,address scratch,bool deferred,Host host) on cpu
 requires nonzero(host.inspect) {
 ReadOperands context=ReadOperands(scratch,deferred);
 usize first=unsafe_position<ReadScratch>(scratch).work.count;
 visit_instruction(inst,host,address_of(context),c_function(read_operand));
 ReadList work=unsafe_position<ReadScratch>(scratch).work;
 usize end=work.count;
 while(first+1u64<end){
  end-=1u64;
  address left=read_row(work.storage,first,size_of<ReadWork>());
  address right=read_row(work.storage,end,size_of<ReadWork>());
  ReadWork previous=unsafe_position<ReadWork>(left);
  unsafe_position<ReadWork>(left)=unsafe_position<ReadWork>(right);
  unsafe_position<ReadWork>(right)=previous;
  first+=1u64;
 }
}

address pending_read_row(address scratch,usize id,usize stride) on cpu {
 address data=unsafe_position<ReadScratch>(scratch).pending.storage.data;
 return unsafe_address(address_bits(data)+id*stride);
}

address pending_read_value(address row,usize offset) on cpu {
 return unsafe_address(address_bits(row)+offset);
}

void read_expand(address scratch,usize id,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.queued) {
 address row=pending_read_row(scratch,id,host.slot_stride);
 if(unsafe_position<bool>(row)==false){return;}
 Node node=host.queued(pending_read_value(row,host.slot_offset));
 unsafe_position<ReadWork>(append_read(unsafe_position<ReadScratch>(scratch).work,size_of<ReadWork>()))=ReadWork(id,ReadWorkKind::Emit);
 append_read_operands(host.ir.inspect(node),scratch,false,host.ir);
}

// A deferred instruction owns all of its result slots until that same row is emitted.
void write_read_producers(inout Results outputs,ReadStorage producers,usize producer) on cpu {
 Word reg=next_result(outputs);
 while(reg.present!=0){
  unsafe_position<usize>(read_row(producers,reg.value,size_of<usize>()))=producer;
  reg=next_result(outputs);
 }
}

// The original block remains the output while each emitted instruction is its next row.
struct ReadOutput { address target; Span original; usize count; bool owned; };

bool record_read_output(address output,Node node,cfn<void,address,Span,usize> materialize_prefix) on cpu
 requires nonzero(materialize_prefix) {
 usize count=unsafe_position<ReadOutput>(output).count;
 unsafe_position<ReadOutput>(output).count=count+1u64;
 if(unsafe_position<ReadOutput>(output).owned){return true;}
 Span original=unsafe_position<ReadOutput>(output).original;
 if(count<original.count&&address_bits(original.data)+count*original.stride==address_bits(node.data)){
  return false;
 }
 unsafe_position<ReadOutput>(output).owned=true;
 materialize_prefix(unsafe_position<ReadOutput>(output).target,original,count);
 return true;
}

void read_emit(address output,address scratch,usize id,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.queued) requires nonzero(host.emit) requires nonzero(host.materialize_prefix) {
 address row=pending_read_row(scratch,id,host.slot_stride);
 if(unsafe_position<bool>(row)==false){return;}
 address value=pending_read_value(row,host.slot_offset);
 Node node=host.queued(value);
 Results outputs=results(node,host.ir);
 write_read_producers(outputs,unsafe_position<ReadScratch>(scratch).producers,0u64);
 unsafe_position<bool>(row)=false;
 bool owned=record_read_output(output,node,host.materialize_prefix);
 host.emit(unsafe_position<ReadOutput>(output).target,value,owned);
}

void drain_reads(address output,address scratch,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.queued) requires nonzero(host.emit) requires nonzero(host.materialize_prefix) {
 while(unsafe_position<ReadScratch>(scratch).work.count!=0u64){
  unsafe_position<ReadScratch>(scratch).work.count-=1u64;
  ReadList work=unsafe_position<ReadScratch>(scratch).work;
  ReadWork task=unsafe_position<ReadWork>(read_row(work.storage,work.count,size_of<ReadWork>()));
  if(task.kind==ReadWorkKind::Emit){read_emit(output,scratch,task.id,host);}
  else if(task.kind==ReadWorkKind::Demand){
   // The preceding operand can retire this definition before it is needed.
   usize producer=read_producer(unsafe_position<ReadScratch>(scratch).producers,task.id);
   if(producer!=0u64){read_expand(scratch,producer-1u64,host);}
  }else{read_expand(scratch,task.id,host);}
 }
}

void read_demand(address output,address scratch,usize id,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.queued) requires nonzero(host.emit) requires nonzero(host.materialize_prefix) {
 read_expand(scratch,id,host);
 drain_reads(output,scratch,host);
}

void queue_read(address input,address scratch,View inst,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.save) {
 usize id=unsafe_position<ReadScratch>(scratch).pending.count;
 Results outputs=view_results(inst,host.ir);
 usize producer=id+1u64;
 write_read_producers(outputs,unsafe_position<ReadScratch>(scratch).producers,producer);
 reserve_reads(unsafe_position<ReadScratch>(scratch).pending.storage,id+1u64,host.slot_stride,0);
 address row=pending_read_row(scratch,id,host.slot_stride);
 host.save(input,pending_read_value(row,host.slot_offset));
 unsafe_position<bool>(row)=true;
 unsafe_position<ReadScratch>(scratch).pending.count=id+1u64;
}

void finish_shared_reads(address output,address scratch,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.queued) requires nonzero(host.emit) requires nonzero(host.materialize_prefix) {
 ReadList shared=unsafe_position<ReadScratch>(scratch).shared;
 usize index=0u64;
 while(index<shared.count){
  read_demand(output,scratch,unsafe_position<usize>(read_row(shared.storage,index,size_of<usize>())),host);
  index+=1u64;
 }
 unsafe_position<ReadScratch>(scratch).shared.count=0u64;
}

void finish_overlapping_reads(address output,address scratch,usize first,usize end,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.queued) requires nonzero(host.emit) requires nonzero(host.materialize_prefix) {
 ReadList locals=unsafe_position<ReadScratch>(scratch).locals;
 usize kept=0u64;
 usize index=0u64;
 while(index<locals.count){
  ReadPrivate row=unsafe_position<ReadPrivate>(read_row(locals.storage,index,size_of<ReadPrivate>()));
  if(unsafe_position<bool>(pending_read_row(scratch,row.id,host.slot_stride))){
   if(row.first<end&&first<row.end){read_demand(output,scratch,row.id,host);}
   else{
    unsafe_position<ReadPrivate>(read_row(locals.storage,kept,size_of<ReadPrivate>()))=row;
    kept+=1u64;
   }
  }
  index+=1u64;
 }
 unsafe_position<ReadScratch>(scratch).locals.count=kept;
}

void read_finish(address output,address scratch,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.queued) requires nonzero(host.emit) requires nonzero(host.materialize_prefix) {
 usize count=unsafe_position<ReadScratch>(scratch).pending.count;
 usize index=0u64;
 while(index<count){
  read_demand(output,scratch,index,host);
  index+=1u64;
 }
 // Every occupied slot was consumed, so the child or next phase can reuse the allocation.
 unsafe_position<ReadScratch>(scratch).pending.count=0u64;
 unsafe_position<ReadScratch>(scratch).shared.count=0u64;
 unsafe_position<ReadScratch>(scratch).locals.count=0u64;
}

bool binding_written(Span writes,usize binding) on cpu {
 usize index=0u64;
 while(index<writes.count){
  if(word_at(writes,index)==binding){return true;}
  index+=1u64;
 }
 return false;
}

void schedule_read_block(address input,address output,address scratch,Span writes,usize tail,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.math_outgoing)
 requires nonzero(host.next) requires nonzero(host.sample) requires nonzero(host.children)
 requires nonzero(host.save) requires nonzero(host.queued) requires nonzero(host.emit) requires nonzero(host.materialize_prefix) requires nonzero(host.append) {
 while(true){
  Node node=host.next(input,tail);
  if(address_bits(node.data)==0u64){break;}
  View inst=host.ir.inspect(node);
  u32 tag=inst.tag;
  if(tag==OP_TEXTURE_SAMPLE){
   usize registers=host.sample(input,inst);
   reserve_reads(unsafe_position<ReadScratch>(scratch).producers,registers,size_of<usize>(),READ_HEAP_ZERO);
   continue;
  }
  if(tag==OP_CONSTANT||tag==OP_INDEX_VALUE||tag==OP_UNARY||tag==OP_BINARY||tag==OP_INTEGER_DIVIDE||
     tag==OP_CAST||tag==OP_SELECT_VALUE||(tag==OP_MATH&&host.math_outgoing(u32(inst.b))==0u64)){
   queue_read(input,scratch,inst,host);
  }else if(tag==OP_LOAD_LOCAL||tag==OP_LOAD_LOCAL_INDEXED){
   usize end=inst.b+1u64;
   if(tag==OP_LOAD_LOCAL_INDEXED){end=inst.b+inst.c;}
   usize id=unsafe_position<ReadScratch>(scratch).pending.count;
   unsafe_position<ReadPrivate>(append_read(unsafe_position<ReadScratch>(scratch).locals,size_of<ReadPrivate>()))=ReadPrivate(id,inst.b,end);
   queue_read(input,scratch,inst,host);
  }else if(tag==OP_VIEW_LOAD||(tag==OP_LOAD&&!binding_written(writes,inst.b))){
   usize id=unsafe_position<ReadScratch>(scratch).pending.count;
   unsafe_position<usize>(append_read(unsafe_position<ReadScratch>(scratch).shared,size_of<usize>()))=id;
   queue_read(input,scratch,inst,host);
  }else{
   if(tag==OP_STORE_LOCAL||tag==OP_STORE_LOCAL_INDEXED){
    finish_shared_reads(output,scratch,host);
    usize end=inst.a+1u64;
    if(tag==OP_STORE_LOCAL_INDEXED){end=inst.a+inst.b;}
    finish_overlapping_reads(output,scratch,inst.a,end,host);
    append_read_operands(inst,scratch,true,host.ir);
    drain_reads(output,scratch,host);
   }else if(tag==OP_STORE||tag==OP_STORE_INDEXED||tag==OP_LOAD_INDEXED||tag==OP_LOAD){
    finish_shared_reads(output,scratch,host);
    append_read_operands(inst,scratch,true,host.ir);
    drain_reads(output,scratch,host);
   }else if(tag!=OP_UNIFORM){
    // A child borrows the emptied scheduler after the parent finishes every producer.
    read_finish(output,scratch,host);
    if(tag==OP_BRANCH||tag==OP_LOOP_VALUE||tag==OP_SCOPE){
     node=host.children(input,scratch,ReadChildren(tag,inst.a,inst.first,inst.second));
    }
   }
   bool owned=record_read_output(output,node,host.materialize_prefix);
   host.append(input,unsafe_position<ReadOutput>(output).target,owned);
  }
 }
 read_finish(output,scratch,host);
}

extern "C" bool place_read_block(address input,address pending,Span original,address scratch,Span writes,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.math_outgoing)
 requires nonzero(host.next) requires nonzero(host.sample) requires nonzero(host.children)
 requires nonzero(host.save) requires nonzero(host.queued) requires nonzero(host.emit)
 requires nonzero(host.materialize_prefix) requires nonzero(host.append) {
 ReadOutput output=ReadOutput(pending,original,0u64,address_bits(original.data)==0u64);
 schedule_read_block(input,address_of(output),scratch,writes,0u64,host);
 return output.owned;
}

extern "C" bool place_reads(address input,address pending,Span original,Span writes,ReadPhases phases,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.math_outgoing)
 requires nonzero(host.next) requires nonzero(host.sample) requires nonzero(host.children)
 requires nonzero(host.save) requires nonzero(host.queued) requires nonzero(host.emit) requires nonzero(host.materialize_prefix)
 requires nonzero(host.append) {
 ReadStorage empty=ReadStorage(address(),0u64);
 ReadList list=ReadList(empty,0u64);
 ReadScratch scratch=ReadScratch(empty,list,list,list,list);
 ReadOutput output=ReadOutput(pending,original,0u64,address_bits(original.data)==0u64);
 // Every operand is an index in the original register table. Texture lowering
 // is its only producer during placement and publishes each new length.
 reserve_reads(scratch.producers,phases.registers,size_of<usize>(),READ_HEAP_ZERO);
 usize phase=0u64;
 while(phase<phases.ends.count){
  address end=unsafe_address(address_bits(phases.ends.data)+phase*phases.ends.stride);
  usize tail=phases.instructions-unsafe_position<usize>(end);
  // All pending definitions are emitted before the next phase starts.
  schedule_read_block(input,address_of(output),address_of(scratch),writes,tail,host);
  unsafe_position<usize>(end)=output.count;
  phase+=1u64;
 }
 schedule_read_block(input,address_of(output),address_of(scratch),writes,0u64,host);
 release_reads(scratch.producers);
 release_reads(scratch.work.storage);
 release_reads(scratch.shared.storage);
 release_reads(scratch.locals.storage);
 release_reads(scratch.pending.storage);
 return output.owned;
}

extern "C" bool place_read_children(address context,address scratch,ReadChildren children,ReadChildBlocks output) on cpu
 requires nonzero(output.place) requires nonzero(output.materialize) requires nonzero(output.blocks.take) {
    NativeBlocks blocks=output.blocks;
    usize first_offset=children.tag==OP_BRANCH ? 16u64 : 8u64;
    bool first=output.place(context,scratch,first_offset,children.first,blocks.first);
    if(children.tag==OP_SCOPE){
        if(first){write_scope(output.instruction,blocks.first,blocks.take);}
        return first;
    }
    bool second=output.place(context,scratch,16u64+blocks.bytes,children.second,blocks.second);
    if(!first&&!second){return false;}
    if(!first){output.materialize(blocks.first,children.first);}
    if(!second){output.materialize(blocks.second,children.second);}
    if(children.tag==OP_BRANCH){write_branch(output.instruction,children.test,blocks);}
    else{write_loop(output.instruction,children.test,blocks);}
    return true;
}
