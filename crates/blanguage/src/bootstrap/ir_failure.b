module bootstrap.ir_failure;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;
import bootstrap.ir_call_effects;

bool failure_token<const N:u32 in {20}>(DependencyText text,read array<u8,N> expected) on cpu {
 if(text.length!=usize(N)){return false;}
 u32 index=0;
 while(index<N){
  if(unsafe_position<u8>(unsafe_address(address_bits(text.data)+u64(index)))!=expected[index]){return false;}
  index+=1;
 }
 return true;
}
void collect_status_reads(Span code,usize slot,FoldHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.insert) {
 usize index=0u64;
 while(index<code.count){
  View instruction=host.ir.inspect(node_at(code,index,N_INSTRUCTION));
  if(instruction.tag==OP_LOAD_LOCAL && instruction.b==slot){host.insert(host.reads,instruction.a);}
  if(effect_blocks(instruction.tag)){
   collect_status_reads(instruction.first,slot,host);
   collect_status_reads(instruction.second,slot,host);
  }
  index+=1u64;
 }
}
bool consumed_status(View instruction,FoldHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.contains) {
 View call=host.ir.inspect(instruction.left);
 View target=host.ir.inspect(call.left);
 if(target.tag!=0 || compare_effect_name(effect_text(target.first),host.runtime)!=0
    || !failure_token(effect_text(target.second),"blink_error_consumed") || call.first.count==0u64){
  return false;
 }
 View argument=host.ir.inspect(node_at(call.first,0u64,N_ARGUMENT));
 return argument.tag==0 && host.contains(host.reads,word_at(argument.first,0u64))!=0;
}
void replace_status_reads(Span code,FoldHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.contains) requires nonzero(host.replace) {
 usize index=0u64;
 while(index<code.count){
  Node node=node_at(code,index,N_INSTRUCTION);
  View instruction=host.ir.inspect(node);
  if(instruction.tag==OP_LOAD_LOCAL && host.contains(host.reads,instruction.a)!=0){
   host.replace(node.data,instruction.a,0);
  }else if(instruction.tag==OP_INVOKE && consumed_status(instruction,host)){
   host.replace(node.data,word_at(instruction.first,0u64),1);
  }else if(effect_blocks(instruction.tag)){
   replace_status_reads(instruction.first,host);
   replace_status_reads(instruction.second,host);
  }
  index+=1u64;
 }
}
extern "C" void fold_empty_status(Span code,usize slot,FoldHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.insert) requires nonzero(host.contains) requires nonzero(host.replace) {
 collect_status_reads(code,slot,host);
 replace_status_reads(code,host);
}

LowerNeed lower_done(u32 flags) on cpu {
 return LowerNeed(0,flags,unsafe_address(0u64),Word(0,0u64),LowerBranch(0,0u64,0u64,0,0u64,0u64));
}
LowerNeed lower_give(address state,LowerCursor cursor,LowerNeed need) on cpu {
 unsafe_position<LowerCursor>(state)=cursor;return need;
}
LowerNeed lower_continue(address state,LowerCursor original,address block,address output,LowerHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.reg) requires nonzero(host.capture) requires nonzero(host.set_error) requires nonzero(host.original) requires nonzero(host.cleanup_body) requires nonzero(host.cleanup_scope) requires nonzero(host.fold) requires nonzero(host.constant) requires nonzero(host.load) requires nonzero(host.store) requires nonzero(host.compare)
 requires nonzero(host.effects.ir.inspect) requires nonzero(host.effects.contains) {
 LowerCursor cursor=original;
 while(true){
  if(cursor.phase==3){cursor.flags|=1;cursor.node=host.next(block);cursor.phase=0;}
  LowerNode node=cursor.node;
  if(node.present==0){return lower_done(cursor.flags);}
  if(cursor.phase==0){
   if(node.kind==1){
    if(!effect_body(node.body,host.effects,1)){
     host.fold(node.first,node.slot);host.cleanup_scope(block,output,node.first);
     cursor.flags|=1;cursor.node=host.next(block);continue;
    }
    host.capture(block,node.source,node.payload,1);
    usize zero=host.reg(block,0);usize error=host.reg(block,0);usize failed=host.reg(block,1);
    host.constant(block,output,zero,0u64);host.store(block,output,node.slot,zero);
    host.cleanup_body(block,output,node.first);host.load(block,output,error,node.slot);
    host.compare(block,output,failed,error,zero);
    u32 kind=node.continuation==2 ? 2 : 1;if(kind==2){cursor.flags|=2;}
    cursor.phase=3;
    return lower_give(state,cursor,LowerNeed(2,0,unsafe_address(0u64),Word(1,failed),LowerBranch(kind,error,node.slot,1,0u64,0u64)));
   }
   if(node.kind==3||node.kind==4||node.kind==5){
    cursor.phase=1;
    return lower_give(state,cursor,LowerNeed(1,0,node.first,Word(0,0u64),LowerBranch(0,0u64,0u64,0,0u64,0u64)));
   }
  }
  if(cursor.phase==1&&node.kind!=3){
   cursor.phase=2;
   return lower_give(state,cursor,LowerNeed(1,0,node.second,Word(0,0u64),LowerBranch(0,0u64,0u64,0,0u64,0u64)));
  }
  bool lower=false;
  if(node.kind==2 && node.continuation!=0){
   View instruction=host.effects.ir.inspect(Node(node.source,N_INSTRUCTION));
   lower=effect_call(instruction.left,host.effects,1);
  }
  if(!lower){host.original(block,output);cursor.node=host.next(block);cursor.phase=0;continue;}
  usize error=node.error.value;
  if(node.error.present==0){error=host.reg(block,0);host.set_error(node.error_slot,error);}
  host.capture(block,node.source,node.payload,0);host.original(block,output);
  if(node.continuation==2){cursor.flags|=2;}
  cursor.phase=3;
  return lower_give(state,cursor,LowerNeed(2,0,unsafe_address(0u64),Word(0,error),LowerBranch(node.continuation,error,node.slot,0,0u64,0u64)));
 }
}
extern "C" void cleanup_success_facts(Span code,usize slot,address facts,CleanupFactsHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.error) requires nonzero(host.zero) {
 usize index=0u64;
 while(index<code.count){
  View inst=host.ir.inspect(node_at(code,index,N_INSTRUCTION));
  if(inst.tag==OP_LOAD_LOCAL && inst.b==slot){
   host.zero(facts,inst.a);
  }else if(inst.tag==OP_INVOKE){
   CleanupError error=host.error(inst.left.data);
   if(error.present!=0 && error.slot==slot){host.zero(facts,error.reg);}
  }else if(inst.tag==OP_SCOPE || inst.tag==OP_CLEANUP){
   cleanup_success_facts(inst.first,slot,facts,host);
  }else if(inst.tag==OP_BRANCH || inst.tag==OP_LOOP_VALUE){
   cleanup_success_facts(inst.first,slot,facts,host);
   cleanup_success_facts(inst.second,slot,facts,host);
  }
  index+=1u64;
 }
}

extern "C" LowerNeed lower_failure_start(address state,address block,address output,LowerHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.reg) requires nonzero(host.capture) requires nonzero(host.set_error) requires nonzero(host.original) requires nonzero(host.cleanup_body) requires nonzero(host.cleanup_scope) requires nonzero(host.fold) requires nonzero(host.constant) requires nonzero(host.load) requires nonzero(host.store) requires nonzero(host.compare)
 requires nonzero(host.effects.ir.inspect) requires nonzero(host.effects.contains) {
 return lower_continue(state,LowerCursor(host.next(block),0,0),block,output,host);
}
extern "C" LowerNeed lower_failure_child(address state,address block,address output,u32 nested,LowerHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.reg) requires nonzero(host.capture) requires nonzero(host.set_error) requires nonzero(host.original) requires nonzero(host.cleanup_body) requires nonzero(host.cleanup_scope) requires nonzero(host.fold) requires nonzero(host.constant) requires nonzero(host.load) requires nonzero(host.store) requires nonzero(host.compare)
 requires nonzero(host.effects.ir.inspect) requires nonzero(host.effects.contains) {
 LowerCursor cursor=unsafe_position<LowerCursor>(state);cursor.flags|=nested;
 return lower_continue(state,cursor,block,output,host);
}
extern "C" LowerNeed lower_failure_branch(address state,address block,address output,LowerHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.reg) requires nonzero(host.capture) requires nonzero(host.set_error) requires nonzero(host.original) requires nonzero(host.cleanup_body) requires nonzero(host.cleanup_scope) requires nonzero(host.fold) requires nonzero(host.constant) requires nonzero(host.load) requires nonzero(host.store) requires nonzero(host.compare)
 requires nonzero(host.effects.ir.inspect) requires nonzero(host.effects.contains) {
 return lower_continue(state,unsafe_position<LowerCursor>(state),block,output,host);
}
extern "C" FailureBranchNeed failure_branch_prepare(address block,address yes,LowerBranch branch,LowerHost host) on cpu
 requires nonzero(host.reg) requires nonzero(host.raise) requires nonzero(host.load) requires nonzero(host.constant) requires nonzero(host.compare) requires nonzero(host.join) requires nonzero(host.store) {
 if(branch.kind==1){host.raise(block,yes,branch.error);}
 else if(branch.kind==2){return FailureBranchNeed(1,Word(0,0u64),branch);}
 else if(branch.kind==3){
  usize previous=host.reg(block,0);usize joined=host.reg(block,0);
  usize zero=host.reg(block,0);usize present=host.reg(block,1);
  host.load(block,yes,previous,branch.slot);host.constant(block,yes,zero,0u64);
  host.compare(block,yes,present,previous,zero);
  return FailureBranchNeed(2,Word(1,present),LowerBranch(4,branch.error,branch.slot,0,previous,joined));
 }else if(branch.kind==4){host.join(block,yes,branch.joined,branch.previous,branch.error);host.store(block,yes,branch.slot,branch.joined);}
 return FailureBranchNeed(0,Word(0,0u64),branch);
}
extern "C" void failure_branch_finish(address block,address output,address yes,address no,Word test,LowerBranch branch,LowerHost host) on cpu
 requires nonzero(host.reg) requires nonzero(host.constant) requires nonzero(host.compare) requires nonzero(host.store) requires nonzero(host.finish_if) {
 if(branch.kind==4){host.store(block,no,branch.slot,branch.error);}
 usize condition=test.value;
 if(test.present==0){usize zero=host.reg(block,0);condition=host.reg(block,1);host.constant(block,output,zero,0u64);host.compare(block,output,condition,test.value,zero);}
 host.finish_if(block,output,condition,yes,no);
}
