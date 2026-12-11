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
address stored_call_position(Span arguments,u32 word,u32 scalar,address context,
 Host ir,cfn<u32,address,usize> zero_offset,cfn<u32,address,address> matches_position) on cpu
 requires nonzero(ir.inspect) requires nonzero(zero_offset) requires nonzero(matches_position) {
 usize index=0u64;
 while(index<arguments.count){
  View argument=ir.inspect(node_at(arguments,index,N_ARGUMENT));
  index+=1u64;
  if(argument.tag!=ARGUMENT_REFERENCE||!accessed(argument.a,1)){continue;}
  View reference=ir.inspect(argument.left);
  if(reference.first.count!=0u64&&zero_offset(context,word_at(reference.first,0u64))==0){continue;}
  View storage=ir.inspect(reference.left);
  if(storage.tag!=STORAGE_INDEXED){continue;}
  usize part=0u64;
  while(part<argument.second.count){
   View field=ir.inspect(node_at(argument.second,part,N_COMPONENT));
   part+=1u64;
   if(field.c==u64(scalar)&&u32(reference.a)+u32(field.a)==word){
    if(matches_position(context,storage.left.data)!=0){return storage.left.data;}
    break;
   }
  }
 }
 return unsafe_address(0u64);
}

extern "C" address stored_position(Span code,Span registers,u32 word,u32 scalar,address context,
 Host ir,cfn<u32,address,usize> zero_offset,cfn<u32,address,address> matches_position) on cpu
 requires nonzero(ir.inspect) requires nonzero(zero_offset) requires nonzero(matches_position) {
 usize index=0u64;
 while(index<code.count){
  View instruction=ir.inspect(node_at(code,index,N_INSTRUCTION));
  index+=1u64;
  u32 kind=instruction.tag;
  if(kind==OP_STORE_INDEXED){
   if(instruction.c==u64(word)
      &&ir.inspect(node_at(registers,instruction.b,N_SCALAR)).tag==scalar
      &&zero_offset(context,instruction.a)!=0
      &&matches_position(context,instruction.left.data)!=0){
    return instruction.left.data;
   }
  }else if(kind==OP_INVOKE){
   View call=ir.inspect(instruction.left);
   address found=stored_call_position(call.first,word,scalar,context,ir,zero_offset,matches_position);
   if(found!=unsafe_address(0u64)){return found;}
  }else if(kind==OP_BRANCH||kind==OP_LOOP_VALUE||kind==OP_SCOPE){
   address found=stored_position(instruction.first,registers,word,scalar,context,ir,zero_offset,matches_position);
   if(found!=unsafe_address(0u64)){return found;}
   if(kind!=OP_SCOPE){
    found=stored_position(instruction.second,registers,word,scalar,context,ir,zero_offset,matches_position);
    if(found!=unsafe_address(0u64)){return found;}
   }
  }
 }
 return unsafe_address(0u64);
}

extern "C" void stored_write_paths(Span code,address context,Host ir,
 cfn<void,address,StoredTransfer> transfer,cfn<u32,address,usize,Span,Span> branch,
 cfn<u32,address,Span> scope,cfn<void,address,address> write) on cpu
 requires nonzero(ir.inspect) requires nonzero(transfer)
 requires nonzero(branch) requires nonzero(scope) requires nonzero(write) {
 usize index=0u64;
 while(index<code.count){
  Node current=node_at(code,index,N_INSTRUCTION);
  View instruction=ir.inspect(current);
  u32 kind=instruction.tag;
  if(kind==OP_CONTINUE_VALUE){transfer(context,StoredTransfer::Continue);return;}
  if(kind==OP_EXIT_VALUE){transfer(context,StoredTransfer::Exit);return;}
  if(kind==OP_BREAK_VALUE){transfer(context,StoredTransfer::Break);return;}
  if(kind==OP_BRANCH){if(branch(context,instruction.a,instruction.first,instruction.second)==0){return;}}
  else if(kind==OP_SCOPE){if(scope(context,instruction.first)==0){return;}}
  else{write(context,current.data);}
  index+=1u64;
 }
}

extern "C" void stored_arms(address context,StoredTruth truth,Span yes,Span no,
 cfn<void,address,Span,u32,u32> arm) on cpu requires nonzero(arm) {
 if(truth!=StoredTruth::No){arm(context,yes,1,u32(truth==StoredTruth::Both));}
 if(truth!=StoredTruth::Yes){arm(context,no,0,0);}
}

extern "C" void iteration_interference(Span code,address context,Host ir,
 cfn<void,address,usize,Span,Span> branch,cfn<void,address,address> write) on cpu
 requires nonzero(ir.inspect) requires nonzero(branch) requires nonzero(write) {
 usize index=0u64;
 while(index<code.count){
  Node current=node_at(code,index,N_INSTRUCTION);
  View instruction=ir.inspect(current);
  u32 kind=instruction.tag;
  if(kind==OP_BRANCH){branch(context,instruction.a,instruction.first,instruction.second);}
  else if(kind==OP_SCOPE||kind==OP_LOOP_VALUE){
   iteration_interference(instruction.first,context,ir,branch,write);
   if(instruction.second.count!=0u64){iteration_interference(instruction.second,context,ir,branch,write);}
  }
  else if(kind==OP_STORE||kind==OP_STORE_INDEXED||kind==OP_INVOKE||kind==OP_ATOMIC||kind==OP_APPEND){
   write(context,current.data);
  }
  index+=1u64;
 }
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
