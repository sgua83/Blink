module bootstrap.ir_pipeline;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import bootstrap.ir_tiles;
import bootstrap.stage_fusion;
import bootstrap.stage_fusion_tiles;
import bootstrap.stage_fusion_state;
import codec.builtin_type;
import codec.type_layout;

struct SelectionScratch { SelectionInput input; address indices; address slots; ReadStorage values; };

address selection_slot(address slots,usize index) on cpu {
 return unsafe_address(address_bits(slots)+u64(index)*size_of<SelectionSlot>());
}
address selection_byte(address bytes,usize index) on cpu {
 return unsafe_address(address_bits(bytes)+u64(index));
}
address selection_value(address values,usize index) on cpu {
 return unsafe_address(address_bits(values)+u64(index)*size_of<SelectionValue>());
}
void selection_indices(Span code,address indices,Host ir) on cpu requires nonzero(ir.inspect) {
 usize index=0u64;
 while(index<code.count){
  View value=ir.inspect(node_at(code,index,N_INSTRUCTION));
  if(value.tag==OP_INDEX_VALUE){unsafe_position<u8>(selection_byte(indices,value.a))=u8(1);}
  if(value.tag==OP_SCOPE||value.tag==OP_CLEANUP){selection_indices(value.first,indices,ir);}
  else if(value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){
   selection_indices(value.first,indices,ir);selection_indices(value.second,indices,ir);
  }
  index+=1u64;
 }
}
bool selection_float(Span registers,usize reg,Host ir) on cpu requires nonzero(ir.inspect) {
 u32 scalar=ir.inspect(node_at(registers,reg,24)).tag;return scalar==0||scalar==6;
}
bool selection_allowed(View value,SelectionInput input,address indices,address slots,Host ir) on cpu requires nonzero(ir.inspect) {
 u32 kind=value.tag;
 if(kind==OP_LOAD_LOCAL){return unsafe_position<SelectionSlot>(selection_slot(slots,value.b)).yes==0u64;}
 if(kind==OP_LOAD){return value.b==input.domain&&unsafe_position<u8>(selection_byte(indices,value.c))!=u8(0);}
 if(kind==OP_BINARY){return !selection_float(input.registers,value.b,ir);}
 if(kind==OP_CAST){return !selection_float(input.registers,value.a,ir)&&!selection_float(input.registers,value.b,ir);}
 if(kind==OP_INTEGER_DIVIDE){return ir.inspect(value.left).tag==0;}
 if(kind==OP_MATH){return value.b==0u64;}
 return kind==OP_CONSTANT||kind==OP_INDEX_VALUE||kind==OP_UNIFORM||kind==OP_BUFFER_STRIDE
  ||kind==OP_SELECT_VALUE||kind==OP_UNARY||kind==OP_STORE_LOCAL;
}
SelectionPlan selection_plan(Span yes,Span no,Span following,address work,Host ir) on cpu requires nonzero(ir.inspect) {
 SelectionPlan empty=SelectionPlan(address(),0u64);
 if(yes.count==0u64||no.count==0u64||following.count==0u64){return empty;}
 SelectionInput input=unsafe_position<SelectionScratch>(work).input;
 address indices=unsafe_position<SelectionScratch>(work).indices;
 address slots=unsafe_position<SelectionScratch>(work).slots;
 usize index=0u64;
 while(index<input.local_count){unsafe_position<SelectionSlot>(selection_slot(slots,index))=SelectionSlot(0u64,0u64);index+=1u64;}
 usize count=0u64;index=0u64;
 while(index<yes.count){
  View value=ir.inspect(node_at(yes,index,N_INSTRUCTION));
  if(!selection_allowed(value,input,indices,slots,ir)){return empty;}
  if(value.tag==OP_LOAD_LOCAL){unsafe_position<SelectionSlot>(selection_slot(slots,value.b))=SelectionSlot(0u64,1u64);}
  else if(value.tag==OP_STORE_LOCAL){
   address at=selection_slot(slots,value.a);SelectionSlot slot=unsafe_position<SelectionSlot>(at);
   if(slot.no!=0u64){return empty;}
   if(slot.yes==0u64){count+=1u64;}
   unsafe_position<SelectionSlot>(at)=SelectionSlot(value.b+1u64,0u64);
  }
  index+=1u64;
 }
 if(count==0u64||count>no.count||count>following.count){return empty;}
 usize matched=0u64;index=0u64;
 while(index<no.count){
  View value=ir.inspect(node_at(no,index,N_INSTRUCTION));
  if(!selection_allowed(value,input,indices,slots,ir)){return empty;}
  if(value.tag==OP_STORE_LOCAL){
   address at=selection_slot(slots,value.a);SelectionSlot slot=unsafe_position<SelectionSlot>(at);
   if(slot.yes==0u64){return empty;}
   if(slot.no==0u64){matched+=1u64;}
   unsafe_position<SelectionSlot>(at)=SelectionSlot(slot.yes,value.b+1u64);
  }
  index+=1u64;
 }
 if(count!=matched){return empty;}
 reserve_reads(unsafe_position<SelectionScratch>(work).values,count,size_of<SelectionValue>(),0);
 address values=unsafe_position<SelectionScratch>(work).values.data;
 index=0u64;
 while(index<count){
  View value=ir.inspect(node_at(following,index,N_INSTRUCTION));
  if(value.tag!=OP_LOAD_LOCAL){return empty;}
  address at=selection_slot(slots,value.b);SelectionSlot slot=unsafe_position<SelectionSlot>(at);
  if(slot.yes==0u64){return empty;}
  unsafe_position<SelectionValue>(selection_value(values,index))=SelectionValue(value.b,value.a,slot.yes-1u64,slot.no-1u64);
  unsafe_position<SelectionSlot>(at)=SelectionSlot(0u64,0u64);index+=1u64;
 }
 return SelectionPlan(values,count);
}
struct SelectionInspection {
 SelectionPlan plan; InstructionStorage arms; usize condition; u32 changed;
};
SelectionInspection selection_inspect(address instruction,Span following,address work,Host ir,SelectionHost host) on cpu requires nonzero(ir.inspect) requires nonzero(host.block) requires nonzero(host.storage) requires nonzero(host.start) requires nonzero(host.keep) requires nonzero(host.emit) requires nonzero(host.discard) requires nonzero(host.set_len) requires nonzero(host.release) {
 View value=ir.inspect(Node(instruction,N_INSTRUCTION));u32 changed=0;
 if(value.tag==OP_SCOPE||value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){
  InstructionStorage children=host.storage(instruction);
  changed=selection_block(children.first_code,work,ir,host);
  if(value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){changed=selection_block(children.second_code,work,ir,host)|changed;}
  if(value.tag==OP_BRANCH){
   SelectionPlan plan=selection_plan(host.block(children.first_code),host.block(children.second_code),following,work,ir);
   return SelectionInspection(plan,children,value.a,changed);
  }
 }
 return SelectionInspection(SelectionPlan(address(),0u64),InstructionStorage(address(),address(),address()),0u64,changed);
}
SelectionInspection selection_at(Span code,usize index,address work,Host ir,SelectionHost host) on cpu requires nonzero(ir.inspect) requires nonzero(host.block) requires nonzero(host.storage) requires nonzero(host.start) requires nonzero(host.keep) requires nonzero(host.emit) requires nonzero(host.discard) requires nonzero(host.set_len) requires nonzero(host.release) {
 address next=unsafe_address(address_bits(code.data)+u64(index+1u64)*u64(code.stride));
 Span following=Span(next,code.count-index-1u64,code.stride);
 return selection_inspect(node_at(code,index,N_INSTRUCTION).data,following,work,ir,host);
}
// All arm slots move to the output or are destroyed before B empties the arm.
void selection_move_arm(address owner,address arm,Host ir,SelectionHost host) on cpu
 requires nonzero(ir.inspect) requires nonzero(host.block)
 requires nonzero(host.keep) requires nonzero(host.discard) requires nonzero(host.set_len) {
 Span code=host.block(arm);
 usize index=0u64;
 while(index<code.count){
  Node instruction=node_at(code,index,N_INSTRUCTION);
  if(ir.inspect(instruction).tag==OP_STORE_LOCAL){host.discard(instruction.data,1u64);}
  else{host.keep(owner,instruction.data);}
  index+=1u64;
 }
 host.set_len(arm,0u64);
}
void selection_apply(address owner,address instruction,SelectionInspection edit,Host ir,SelectionHost host) on cpu
 requires nonzero(ir.inspect) requires nonzero(host.block)
 requires nonzero(host.keep) requires nonzero(host.emit) requires nonzero(host.discard) requires nonzero(host.set_len) {
 selection_move_arm(owner,edit.arms.first_code,ir,host);
 selection_move_arm(owner,edit.arms.second_code,ir,host);
 usize index=0u64;
 while(index<edit.plan.count){
  SelectionValue value=unsafe_position<SelectionValue>(selection_value(edit.plan.values,index));
  host.emit(owner,edit.condition,value);
  index+=1u64;
 }
 host.discard(instruction,edit.plan.count+1u64);
}
u32 selection_block(address owner,address work,Host ir,SelectionHost host) on cpu requires nonzero(ir.inspect) requires nonzero(host.block) requires nonzero(host.storage) requires nonzero(host.start) requires nonzero(host.keep) requires nonzero(host.emit) requires nonzero(host.discard) requires nonzero(host.set_len) requires nonzero(host.release) {
 Span code=host.block(owner);usize index=0u64;u32 changed=0;
 while(index<code.count){
  SelectionInspection result=selection_at(code,index,work,ir,host);
  changed=changed|result.changed;
  if(result.plan.count!=0u64){
   SelectionTail tail=host.start(owner,index);
   selection_apply(owner,node_at(tail.code,index,N_INSTRUCTION).data,result,ir,host);
   index+=result.plan.count+1u64;
   while(index<tail.code.count){
    SelectionInspection next=selection_at(tail.code,index,work,ir,host);
    address instruction=node_at(tail.code,index,N_INSTRUCTION).data;
    if(next.plan.count!=0u64){
     selection_apply(owner,instruction,next,ir,host);
    }else{host.keep(owner,instruction);}
    index+=next.plan.count+1u64;
   }
   host.release(tail);
   return 1;
  }
  index+=1u64;
 }
 return changed;
}
u32 selection_run(address code,SelectionInput input,Host ir,SelectionHost host) on cpu requires nonzero(ir.inspect) requires nonzero(host.block) requires nonzero(host.storage) requires nonzero(host.start) requires nonzero(host.keep) requires nonzero(host.emit) requires nonzero(host.discard) requires nonzero(host.set_len) requires nonzero(host.release) {
 ReadStorage indices=ReadStorage(address(),0u64);
 ReadStorage slots=ReadStorage(address(),0u64);
 reserve_reads(indices,input.registers.count,size_of<u8>(),READ_HEAP_ZERO);
 reserve_reads(slots,input.local_count,size_of<SelectionSlot>(),0);
 SelectionScratch work=SelectionScratch(input,indices.data,slots.data,ReadStorage(address(),0u64));
 selection_indices(host.block(code),indices.data,ir);
 u32 changed=selection_block(code,address_of(work),ir,host);
 release_reads(work.values);
 release_reads(slots);
 release_reads(indices);
 return changed;
}

bool pipeline_contains(Span span,inout usize at,usize binding) on cpu {
 while(at<span.count){
  usize current=word_at(span,at);
  if(current>=binding){return current==binding;}
  at+=1u64;
 }
 return false;
}
bool pipeline_cross(PipelineAccess left,PipelineAccess right) on cpu {
 usize lc=0u64;usize rc=0u64;usize lr=0u64;usize lw=0u64;usize rr=0u64;usize rw=0u64;
 while(lc<left.cross.count||rc<right.cross.count){
  usize binding;
  if(lc<left.cross.count){
   binding=word_at(left.cross,lc);
   if(rc<right.cross.count){usize other=word_at(right.cross,rc);if(other<binding){binding=other;}}
  }else{binding=word_at(right.cross,rc);}
  bool left_writes=pipeline_contains(left.writes,lw,binding);
  bool right_writes=pipeline_contains(right.writes,rw,binding);
  if((left_writes&&(right_writes||pipeline_contains(right.reads,rr,binding)))
     ||(right_writes&&pipeline_contains(left.reads,lr,binding))){return true;}
  if(lc<left.cross.count&&word_at(left.cross,lc)==binding){lc+=1u64;}
  if(rc<right.cross.count&&word_at(right.cross,rc)==binding){rc+=1u64;}
 }
 return false;
}
struct StageOrder { bool known; bool ordered; bool texture_read; bool texture_write; };

StageOrder pipeline_order(Span code,Host host) on cpu requires nonzero(host.inspect) {
 StageOrder order=StageOrder(true,false,false,false);
 usize index=0u64;
 while(index<code.count){
  View value=host.inspect(node_at(code,index,N_INSTRUCTION));u32 kind=value.tag;
  if(kind==OP_APPEND||kind==OP_SUBGROUP||kind==OP_PRINT||kind==OP_INVOKE
     ||kind==OP_TILE_LENGTH||kind==OP_TILE_LANE||kind==OP_TILE_PUBLISH||kind==OP_TILE_BARRIER
     ||kind==OP_TILE_COLLECTIVE||kind==OP_TILE_LOAD){return StageOrder(true,true,false,false);}
  if(kind==OP_LOAD_INDEXED||kind==OP_ATOMIC){
   View source=host.inspect(value.left);
   if(source.tag==3){return StageOrder(true,true,false,false);}
  }
  if(kind==OP_TEXTURE_SAMPLE){order.texture_read=true;}
  if(kind==OP_TEXTURE_STORE){order.texture_write=true;}
  if(kind==OP_SCOPE||kind==OP_BRANCH||kind==OP_LOOP_VALUE){
   let first=pipeline_order(value.first,host);
   let second=pipeline_order(value.second,host);
   if(first.ordered||second.ordered){return StageOrder(true,true,false,false);}
   order.texture_read=order.texture_read||first.texture_read||second.texture_read;
   order.texture_write=order.texture_write||first.texture_write||second.texture_write;
  }
  index+=1u64;
 }
 return order;
}

bool pipeline_same_field(PipelineField left,PipelineField right) on cpu {
 return left.present==right.present&&left.binding==right.binding&&left.word==right.word;
}
bool pipeline_fusible(address previous,address current,inout StageOrder previous_order,
 inout StageOrder current_order,PipelineFusion host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.access) {
 if(previous_order.ordered){return false;}
 View left_ir=host.ir.inspect(Node(previous,N_STAGE));
 if(host.ir.inspect(left_ir.left).tag!=0){return false;}
 View right_ir=host.ir.inspect(Node(current,N_STAGE));
 if(host.ir.inspect(right_ir.left).tag!=0){return false;}
 PipelineAccess left=host.access(previous);
 PipelineAccess right=host.access(current);
 if(left.domain!=right.domain||right.boundary!=0
    ||!pipeline_same_field(left.prefix,right.prefix)||!pipeline_same_field(left.selection,right.selection)
    ||pipeline_cross(left,right)){return false;}
 if(!previous_order.known){
  previous_order=pipeline_order(left_ir.first,host.ir);
  if(previous_order.ordered){return false;}
 }
 current_order=pipeline_order(right_ir.first,host.ir);
 // Distinct shader bindings can name overlapping views of the same image.
 return !current_order.ordered
     &&!(previous_order.texture_write&&(current_order.texture_read||current_order.texture_write))
     &&!(previous_order.texture_read&&current_order.texture_write);
}
usize pipeline_fuse(Span stages,u32 record,inout ReadList joined,PipelineFusion host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.access)
 requires nonzero(host.truncate) requires nonzero(host.rewrite.inspect)
 requires nonzero(host.layout) requires nonzero(host.commit) {
 usize index=0u64;
 usize kept=0u64;
 usize last_join=0u64;
 StageOrder previous_order=StageOrder(false,false,false,false);
 while(index<stages.count){
  bool merged=false;
  StageOrder current_order=StageOrder(false,false,false,false);
  if(kept!=0u64){
   usize target=kept-1u64;
   address previous=node_at(stages,target,N_STAGE).data;
   address current=node_at(stages,index,N_STAGE).data;
   if(pipeline_fusible(previous,current,previous_order,current_order,host)){
    FusionLayout layout=host.layout(previous,current);
    RewriteOffsets offsets=layout.offsets;
    rewrite_offsets(layout.code,host.rewrite,offsets);
    host.commit(host.context,target,index,offsets.locals);
    previous_order.texture_read=previous_order.texture_read||current_order.texture_read;
    previous_order.texture_write=previous_order.texture_write||current_order.texture_write;
    if(record!=0&&last_join!=kept){
     unsafe_position<usize>(append_read(joined,size_of<usize>()))=target;
     last_join=kept;
    }
    merged=true;
   }
  }
  if(!merged){
   if(index!=kept){swap_ir_rows(stages,kept,index);}
   kept+=1u64;
   previous_order=current_order;
  }
  index+=1u64;
 }
 host.truncate(host.context,kept);
 return kept;
}
usize pipeline_remove_empty(Span stages,PipelineProgram host) on cpu
 requires nonzero(host.fusion.ir.inspect) requires nonzero(host.fusion.access)
 requires nonzero(host.fusion.truncate) requires nonzero(host.removed) {
 PipelineFusion fusion=host.fusion;
 usize index=0u64;
 usize kept=0u64;
 u32 carry=0;
 while(index<stages.count){
  address owner=node_at(stages,index,N_STAGE).data;
  View stage=fusion.ir.inspect(Node(owner,N_STAGE));
  if(stage.first.count==0u64&&fusion.ir.inspect(stage.left).tag==0){
   carry=carry|fusion.access(owner).boundary;
   host.removed(fusion.context,index);
  }else{
   if(carry!=0&&fusion.access(owner).boundary==0){
    unsafe_position<u8>(unsafe_address(address_bits(owner)+u64(host.boundary_offset)))=u8(1);
   }
   carry=0;
   if(index!=kept){swap_ir_rows(stages,kept,index);}
   kept+=1u64;
  }
  index+=1u64;
 }
 fusion.truncate(fusion.context,kept);
 return kept;
}
extern "C" void optimize_program(Span stages,PipelineProgram host) on cpu
 requires nonzero(host.fusion.ir.inspect)
 requires nonzero(host.fusion.access) requires nonzero(host.fusion.truncate)
 requires nonzero(host.fusion.rewrite.inspect) requires nonzero(host.fusion.layout)
 requires nonzero(host.fusion.commit) requires nonzero(host.batch) requires nonzero(host.removed)
 requires nonzero(host.origin) {
 usize empty_word=0u64;
 Span empty=Span(address_of(empty_word),0u64,size_of<usize>());
 ReadList joined=ReadList(ReadStorage(address(),0u64),0u64);
 usize fused=pipeline_fuse(stages,0,joined,host.fusion);
 if(host.batch(host.fusion.context,0,empty)==0){release_reads(joined.storage);return;}
 usize retained=pipeline_remove_empty(Span(stages.data,fused,stages.stride),host);
 if(retained!=fused){
  host.origin(host.fusion.context);
  pipeline_fuse(Span(stages.data,retained,stages.stride),1,joined,host.fusion);
  address joined_data=joined.count==0u64 ? address_of(empty_word) : joined.storage.data;
  host.batch(host.fusion.context,1,Span(joined_data,joined.count,size_of<usize>()));
 }
 release_reads(joined.storage);
}
extern "C" void optimize_stage(PipelineStageHost host,u32 has_tiles) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.custom)
 requires nonzero(host.optimize_value)
 requires nonzero(host.flow) requires nonzero(host.eliminate)
 requires nonzero(host.resize_root) requires nonzero(host.trim_publication)
 requires nonzero(host.rewrite.inspect) requires nonzero(host.access) requires nonzero(host.commit_bindings)
 requires nonzero(host.select_source)
 requires nonzero(host.selection.block) requires nonzero(host.selection.storage)
 requires nonzero(host.selection.start) requires nonzero(host.selection.keep) requires nonzero(host.selection.emit)
 requires nonzero(host.selection.discard) requires nonzero(host.selection.set_len) requires nonzero(host.selection.release)
 requires nonzero(host.compact) {
 View stage=host.ir.inspect(Node(host.context,N_STAGE));
 u32 operation=host.ir.inspect(stage.left).tag;
 if(operation==2||operation==3||operation==4){
  PipelineValues values=host.custom(host.context);
  if(address_bits(values.project)!=0u64){host.optimize_value(values.project);}
  host.optimize_value(values.identity);host.optimize_value(values.combine);return;
 }
 host.flow(host.context);
 Span words=Span(address(),0u64,size_of<TileUse>());
 while(true){
  host.eliminate(host.context);
  StageCode source=host.select_source(host.context);
  u32 changed=0;
  if(has_tiles!=0){
   release_tile_uses(words.data);
   Span code=host.selection.block(source.code);
   TileUsageInput input=TileUsageInput(code,StorageHost(source.tiles,source.input.registers,host.ir),address(),-i64(1));
   TileUsageResult usage=collect_tile_usage(input);
   words=Span(usage.uses,usage.count,size_of<TileUse>());
   changed=pipeline_prune(source,words,usage.storage.preserve,host);
  }
  if(selection_run(source.code,source.input,host.ir,host.selection)!=0){changed=1;host.flow(host.context);}
  if(changed==0){break;}
 }
 if(operation==0){
  StageCode final_source=host.select_source(host.context);
  pipeline_commit_bindings(final_source,words,host);
 }
 release_tile_uses(words.data);
 host.compact(host.context);
}

enum PipelineRootAction:u32 { Keep=0; Drop=1; Trim=2; };
struct PipelineRootEdit { PipelineRootAction action; usize count; };
PipelineRootEdit optimize_root(address instruction,u32 preserve_scope,Span words,Span registers,Host ir,RewriteHost rewrite) on cpu
 requires nonzero(ir.inspect) requires nonzero(rewrite.inspect) {
 RewriteView root=rewrite.inspect(RewriteNode(instruction,N_INSTRUCTION));
 if(root.tag!=OP_TILE_PUBLISH&&root.tag!=OP_TILE_COLLECTIVE){return PipelineRootEdit(PipelineRootAction::Keep,0u64);}
 usize count=root.first.count;
 if(root.tag==OP_TILE_PUBLISH){
  usize tile=unsafe_position<usize>(root.a);
  usize read=0u64;count=0u64;
  while(read<root.first.count){
   u32 word=unsafe_position<u32>(rewrite_word_at(root.second,read));
   usize reg=unsafe_position<usize>(rewrite_word_at(root.first,read));
   u32 bytes=scalar_storage_bits(ir.inspect(node_at(registers,reg,24)).tag)/8;u32 part=0;bool keep=false;
   while(part<(bytes+3)/4){
    if(tile_word_read(words,TileKey(1u64,tile,word+part*4))){keep=true;break;}
    part+=1;
   }
   if(keep){
    if(count!=read){
     unsafe_position<u32>(rewrite_word_at(root.second,count))=word;
     unsafe_position<usize>(rewrite_word_at(root.first,count))=reg;
    }
    count+=1u64;
   }
   read+=1u64;
  }
 }
 if(count==0u64&&preserve_scope==0){return PipelineRootEdit(PipelineRootAction::Drop,0u64);}
 if(count!=root.first.count){return PipelineRootEdit(PipelineRootAction::Trim,count);}
 return PipelineRootEdit(PipelineRootAction::Keep,count);
}

u32 pipeline_prune(StageCode source,Span words,u32 preserve,PipelineStageHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.rewrite.inspect) requires nonzero(host.selection.block)
 requires nonzero(host.resize_root) requires nonzero(host.trim_publication) {
 Span code=host.selection.block(source.code);
 usize read=0u64;usize kept=0u64;u32 changed=0;
 while(read<code.count){
  address instruction=node_at(code,read,N_INSTRUCTION).data;
  PipelineRootEdit edit=optimize_root(instruction,preserve,words,source.input.registers,host.ir,host.rewrite);
  if(edit.action==PipelineRootAction::Trim){host.trim_publication(instruction,edit.count);}
  if(edit.action!=PipelineRootAction::Drop){
   if(read!=kept){swap_ir_rows(code,read,kept);}
   kept+=1u64;
  }
  if(edit.action!=PipelineRootAction::Keep){changed=1;}
  read+=1u64;
 }
 if(kept!=code.count){host.resize_root(source.code,kept);}
 return changed;
}

const u64 PIPELINE_BINDINGS_PER_WORD=32u64;
u64 pipeline_flag_shift(usize binding) on cpu {
 return (binding%PIPELINE_BINDINGS_PER_WORD)*2u64;
}
void pipeline_mark(address owner,usize binding,u8 mode) on cpu {
 usize word=binding/PIPELINE_BINDINGS_PER_WORD;
 reserve_reads(unsafe_position<ReadStorage>(owner),word+1u64,size_of<u64>(),READ_HEAP_ZERO);
 address at=read_row(unsafe_position<ReadStorage>(owner),word,size_of<u64>());
 unsafe_position<u64>(at)=unsafe_position<u64>(at)|(u64(mode)<<pipeline_flag_shift(binding));
}
u8 pipeline_access(usize access) on cpu {
 return (accessed(access,0) ? u8(1) : u8(0))|(accessed(access,1) ? u8(2) : u8(0));
}
void pipeline_alias(Node source,address flags,u8 mode,Host host) on cpu requires nonzero(host.inspect) {
 View alias=host.inspect(source);if(alias.tag==1){pipeline_mark(flags,alias.a,mode);}
}
void pipeline_indexed(Node source,address flags,u8 mode,Host host) on cpu requires nonzero(host.inspect) {
 View value=host.inspect(source);
 if(value.tag==0){pipeline_mark(flags,value.a,mode);}
 else if(value.tag==2){
  usize index=0u64;
  while(index<value.second.count){pipeline_alias(node_at(value.second,index,N_MEMORY_ALIAS),flags,mode,host);index+=1u64;}
 }
}
void pipeline_reference(Node source,address flags,u8 mode,Host host) on cpu requires nonzero(host.inspect) {
 View reference=host.inspect(source);View storage=host.inspect(reference.left);
 if(storage.tag==1){pipeline_indexed(storage.left,flags,mode,host);}
}
void pipeline_code_access(Span code,address flags,Host host) on cpu requires nonzero(host.inspect) {
 usize index=0u64;
 while(index<code.count){
  View value=host.inspect(node_at(code,index,N_INSTRUCTION));u32 kind=value.tag;
  if(kind==OP_INVOKE){
   View call=host.inspect(value.left);usize argument=0u64;
   while(argument<call.first.count){
    View parameter=host.inspect(node_at(call.first,argument,N_ARGUMENT));
    if(parameter.tag==1){pipeline_reference(parameter.left,flags,pipeline_access(parameter.a),host);}
    argument+=1u64;
   }
   usize effect=0u64;
   while(effect<call.second.count){
    View memory=host.inspect(node_at(call.second,effect,N_MEMORY_EFFECT));
    pipeline_alias(memory.left,flags,pipeline_access(memory.a),host);effect+=1u64;
   }
  }else if(kind==OP_APPEND){pipeline_mark(flags,value.b,u8(3));pipeline_mark(flags,value.c,u8(2));}
  else if(kind==OP_ATOMIC){
   View op=host.inspect(value.right);
   u8 mode=(op.tag!=1 ? u8(1) : u8(0))|(op.tag!=0 ? u8(2) : u8(0));
   pipeline_indexed(value.left,flags,mode,host);
  }else if(kind==OP_LOAD_INDEXED||kind==OP_STORE_INDEXED){pipeline_indexed(value.left,flags,kind==OP_LOAD_INDEXED ? u8(1) : u8(2),host);}
  else if(kind==OP_LOAD){pipeline_mark(flags,value.b,u8(1));}
  else if(kind==OP_STORE){pipeline_mark(flags,value.a,u8(2));}
  if(kind==OP_SCOPE||kind==OP_BRANCH||kind==OP_LOOP_VALUE||kind==OP_CLEANUP){
   pipeline_code_access(value.first,flags,host);pipeline_code_access(value.second,flags,host);
  }
  index+=1u64;
 }
}
void pipeline_tile_access(Span tiles,address flags,Host ir,Span words) on cpu
 requires nonzero(ir.inspect) {
 usize index=0u64;
 while(index<tiles.count){
  View tile=ir.inspect(node_at(tiles,index,N_TILE));
  if(tile.tag==0){
   usize component=0u64;bool needed=false;
   while(component<tile.first.count&&!needed){
    View field=ir.inspect(node_at(tile.first,component,N_COMPONENT));usize part=0u64;
    while(part<(field.b+3u64)/4u64){
     if(tile_word_read(words,TileKey(0u64,tile.a,u32(tile.b+field.a+part*4u64)))){needed=true;break;}
     part+=1u64;
    }
    component+=1u64;
   }
   if(needed){pipeline_mark(flags,tile.a,u8(1));}
  }
  index+=1u64;
 }
}
void pipeline_commit_bindings(StageCode source,Span words,PipelineStageHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.selection.block)
 requires nonzero(host.access) requires nonzero(host.commit_bindings) {
 PipelineAccess info=host.access(host.context);
 ReadStorage access=ReadStorage(address(),0u64);
 address owner=address_of(access);
 pipeline_code_access(host.selection.block(source.code),owner,host.ir);
 pipeline_tile_access(source.tiles,owner,host.ir,words);
 if(info.prefix.present!=0){pipeline_mark(owner,info.prefix.binding,u8(1));}
 if(info.selection.present!=0){pipeline_mark(owner,info.selection.binding,u8(1));}
 ReadList reads=ReadList(ReadStorage(address(),0u64),0u64);
 ReadList writes=ReadList(ReadStorage(address(),0u64),0u64);
 ReadList cross=ReadList(ReadStorage(address(),0u64),0u64);
 usize word=0u64;
 while(word<access.capacity){
  u64 flags=unsafe_position<u64>(read_row(access,word,size_of<u64>()));
  usize binding=word*PIPELINE_BINDINGS_PER_WORD;
  while(flags!=0u64){
   if((flags&1u64)!=0u64){unsafe_position<usize>(append_read(reads,size_of<usize>()))=binding;}
   if((flags&2u64)!=0u64){unsafe_position<usize>(append_read(writes,size_of<usize>()))=binding;}
   flags=flags>>2;
   binding+=1u64;
  }
  word+=1u64;
 }
 usize at=0u64;
 while(at<info.cross.count){
  usize binding=word_at(info.cross,at);
  usize cross_word=binding/PIPELINE_BINDINGS_PER_WORD;
  if(cross_word<access.capacity){
   u64 flags=unsafe_position<u64>(read_row(access,cross_word,size_of<u64>()));
   if(((flags>>pipeline_flag_shift(binding))&3u64)!=0u64){
    unsafe_position<usize>(append_read(cross,size_of<usize>()))=binding;
   }
  }
  at+=1u64;
 }
 usize empty_word=0u64;
 Span reads_span=Span(reads.count==0u64 ? address_of(empty_word) : reads.storage.data,reads.count,size_of<usize>());
 Span writes_span=Span(writes.count==0u64 ? address_of(empty_word) : writes.storage.data,writes.count,size_of<usize>());
 Span cross_span=Span(cross.count==0u64 ? address_of(empty_word) : cross.storage.data,cross.count,size_of<usize>());
 host.commit_bindings(host.context,reads_span,writes_span,cross_span);
 release_reads(cross.storage);
 release_reads(writes.storage);
 release_reads(reads.storage);
 release_reads(access);
}
