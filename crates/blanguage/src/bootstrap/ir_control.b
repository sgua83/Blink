module bootstrap.ir_control;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;

InitialLoopEdit next_initial_loop_edit(InitialLoopEdit start,usize inserted,InitialLoopEditor host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.block) requires nonzero(host.bodies)
 requires nonzero(host.stack) {
 InitialLoopEdit empty=InitialLoopEdit(address(),0u64);
 InitialLoopEdit cursor=InitialLoopEdit(start.block,start.index+inserted);
 while(cursor.block!=address()){
  Span code=host.block(cursor.block);
  usize index=cursor.index;
  while(index<code.count){
   u32 kind=host.ir.inspect(node_at(code,index,N_INSTRUCTION)).tag;
   if(kind==OP_CONTINUE_VALUE){return InitialLoopEdit(cursor.block,index);}
   if(kind==OP_BREAK_VALUE){host.stack(host.context,InitialLoopStackAction::RecordBreak,empty);}
   if(kind==OP_BRANCH||kind==OP_SCOPE){
    InitialLoopBodies bodies=host.bodies(cursor.block,index);
    host.stack(host.context,InitialLoopStackAction::Push,InitialLoopEdit(cursor.block,index+1u64));
    if(kind==OP_BRANCH){host.stack(host.context,InitialLoopStackAction::Push,InitialLoopEdit(bodies.second,0u64));}
    cursor=InitialLoopEdit(bodies.first,0u64);
    break;
   }
   index+=1u64;
  }
  if(index==code.count){cursor=host.stack(host.context,InitialLoopStackAction::Pop,empty);}
 }
 return cursor;
}

extern "C" InitialLoopStep initial_loop_step(InitialLoopCursor cursor,u32 produced,usize inserted,InitialLoopEditor host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.block) requires nonzero(host.bodies)
 requires nonzero(host.stack) {
 InitialLoopCursor c=cursor;
 if(c.phase==InitialLoopPhase::Begin){
  c.phase=InitialLoopPhase::Scan;
  c.flow=1;
  if(c.natural!=0){return InitialLoopStep(c,InitialLoopNeed::Reserve);}
 }
 if(c.phase==InitialLoopPhase::Explicit||c.phase==InitialLoopPhase::Natural){
  c.flow|=produced;
  c.phase=c.phase==InitialLoopPhase::Explicit ? InitialLoopPhase::Replace : InitialLoopPhase::Append;
  if((produced&1)!=0){return InitialLoopStep(c,InitialLoopNeed::RecordExit);}
 }
 if(c.phase==InitialLoopPhase::Replace){
  c.phase=InitialLoopPhase::Scan;
  return InitialLoopStep(c,InitialLoopNeed::Replace);
 }
 if(c.phase==InitialLoopPhase::Append){
  c.phase=InitialLoopPhase::Done;
  return InitialLoopStep(c,InitialLoopNeed::Append);
 }
 if(c.phase==InitialLoopPhase::Scan){
  c.edit=next_initial_loop_edit(c.edit,inserted,host);
  if(c.edit.block!=address()){
   c.phase=InitialLoopPhase::Explicit;
   return InitialLoopStep(c,InitialLoopNeed::Explicit);
  }
  if(c.natural!=0){
   c.phase=InitialLoopPhase::Natural;
   return InitialLoopStep(c,InitialLoopNeed::Natural);
  }
 }
 return InitialLoopStep(c,InitialLoopNeed::Complete);
}

extern "C" void loop_path_branch(Span yes_code,Span no_code,LoopPaths parent,
 LoopPaths yes,LoopPaths no,LoopPathHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.op) requires nonzero(host.enter) {
 loop_exit_paths(yes_code,yes,host);
 loop_exit_paths(no_code,no,host);
 host.op(host.context,LoopPathOp::Union,parent.live,yes.live,no.live);
 host.op(host.context,LoopPathOp::Union,parent.exited,parent.exited,yes.exited);
 host.op(host.context,LoopPathOp::Union,parent.exited,parent.exited,no.exited);
}

extern "C" void loop_path_scope(Span code,LoopPaths parent,LoopPaths child,LoopPathHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.op) requires nonzero(host.enter) {
 loop_exit_paths(code,child,host);
 host.op(host.context,LoopPathOp::Union,parent.live,child.live,child.exited);
}

extern "C" void loop_exit_paths(Span code,LoopPaths paths,LoopPathHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.op) requires nonzero(host.enter) {
 usize i=0u64;
 while(i<code.count){
  View instruction=host.ir.inspect(node_at(code,i,N_INSTRUCTION));
  i+=1u64;
  u32 kind=instruction.tag;
  if(kind==OP_BREAK_VALUE){host.op(host.context,LoopPathOp::RecordBreak,paths.live,address(),address());}
  else if(kind==OP_CONTINUE_VALUE){host.op(host.context,LoopPathOp::Clear,paths.live,address(),address());}
  else if(kind==OP_EXIT_VALUE){host.op(host.context,LoopPathOp::Union,paths.exited,paths.exited,paths.live);}
  else if(kind==OP_BRANCH&&(block_transfers(instruction.first,TransferSearch::LoopAndExit,host.ir)
                         ||block_transfers(instruction.second,TransferSearch::LoopAndExit,host.ir))){
   host.enter(1,instruction.a,instruction.first,instruction.second,paths,host);
  }else if(kind==OP_SCOPE&&block_transfers(instruction.first,TransferSearch::LoopLocal,host.ir)){
   host.enter(0,0u64,instruction.first,instruction.first,paths,host);
  }
 }
}
