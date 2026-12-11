module bootstrap.task_completion;
import codec.ir_dataflow;
import codec.builtin_type;

u32 marker_word(u32 base,usize owner) on cpu {
 return base+u32(owner)*u32(size_of<bool>());
}

usize ownership_component(Span components,u32 offset,Host ir) on cpu requires nonzero(ir.inspect) {
 usize component=0u64;
 while(component<components.count){
  if(ir.inspect(node_at(components,component,N_COMPONENT)).a==u64(offset)){break;}
  component+=1u64;
 }
 return component;
}

TaskOutputLocation output_at(Span outputs,usize index) on cpu {
 return unsafe_position<TaskOutputLocation>(node_at(outputs,index,0).data);
}

usize next_output(Span outputs,usize start,bool dataset) on cpu {
 usize index=start;
 while(index<outputs.count && (output_at(outputs,index).layout.data!=address())!=dataset){
  index+=1u64;
 }
 return index;
}

struct Code {
 NativeEmitter ir;
 address completed;
 address owner;
 address empty;
 usize bytes;
 cfn<void,address,address> take;
 cfn<usize,address,address> swap;
};

void close_group(Group group,usize condition,u32 skip_empty,Code code) on cpu
 requires nonzero(code.swap) requires nonzero(code.take) requires nonzero(code.ir.emit) {
 let block=(group==Group::Completed ? code.completed : code.owner);
 let size=code.swap(code.ir.context,block);
 if(skip_empty==0||size!=0u64){
  write_branch(code.ir.output,condition,NativeBlocks(block,code.empty,code.bytes,code.take));
  code.ir.emit(code.ir.context,code.ir.output);
 }
}

extern "C" Release resume_release(inout Cursor cursor,
 address result,u32 result_owns,Span outputs,usize out_low,usize out_high,usize completed,usize error_slot,
 address context,Host ir,cfn<usize,address,Packet,u8,u32> load,
 cfn<void,address,usize> initialize_guards,cfn<void,address,usize,usize> guard,
 NativeEmitter emit_ir,address completed_block,address owner_block,address empty_block,usize block_bytes,
 cfn<void,address,address> take,cfn<usize,address,address> swap) on cpu
 requires nonzero(ir.inspect) requires nonzero(swap) requires nonzero(take)
 requires nonzero(emit_ir.reg) requires nonzero(emit_ir.emit)
 requires nonzero(load) requires nonzero(initialize_guards) requires nonzero(guard) {
 let code=Code(emit_ir,completed_block,owner_block,empty_block,block_bytes,take,swap);
 let boolean=u8(u32(BuiltinScalar::Bool));
 while(true){
  if(cursor.phase==Phase::Begin){
   cursor.index=next_output(outputs,0u64,false);
   if(result_owns!=0 || cursor.index<outputs.count){
    code.swap(code.ir.context,code.completed);
    cursor.phase=Phase::Position;
    if(result_owns!=0){
     cursor.words[0]=out_low;
     cursor.words[1]=out_high;
     return Release(result,0,Need::Value);
    }
   }else{
    cursor.index=0u64;
    cursor.phase=Phase::Dataset;
   }
  }else if(cursor.phase==Phase::Position){
   if(cursor.index==outputs.count){
    close_group(Group::Completed,completed,1,code);
    cursor.index=0u64;
    cursor.phase=Phase::Dataset;
   }else{
    let position=output_at(outputs,cursor.index);
    let scalar=u8(u32(BuiltinScalar::U32));
    cursor.words[0]=load(context,Packet::Input,scalar,position.packet);
    cursor.words[1]=load(context,Packet::Input,scalar,position.packet+u32(size_of<u32>()));
    if(position.guard==address()){
     cursor.phase=Phase::AfterPosition;
     return Release(position.type.data,0,Need::Value);
    }
    cursor.owner=position.owner_offsets.count;
    cursor.phase=Phase::Owner;
   }
  }else if(cursor.phase==Phase::AfterPosition){
   cursor.index=next_output(outputs,cursor.index+1u64,false);
   cursor.phase=Phase::Position;
  }else if(cursor.phase==Phase::Owner){
   if(cursor.owner==0u64){
    cursor.phase=Phase::AfterPosition;
   }else{
    cursor.owner-=1u64;
    let output=output_at(outputs,cursor.index);
    let ty=unsafe_position<address>(node_at(output.owner_types,cursor.owner,0).data);
    let offset=unsafe_position<u32>(node_at(output.owner_offsets,cursor.owner,0).data);
    cursor.owner_test=load(context,Packet::Output,boolean,marker_word(output.base,cursor.owner));
    code.swap(code.ir.context,code.owner);
    cursor.phase=Phase::AfterOwner;
    return Release(ty,offset,Need::Value);
   }
  }else if(cursor.phase==Phase::AfterOwner){
   close_group(Group::Owner,cursor.owner_test,0,code);
   cursor.phase=Phase::Owner;
  }else if(cursor.phase==Phase::Dataset){
   cursor.index=next_output(outputs,cursor.index,true);
   if(cursor.index==outputs.count){
    let error=code.ir.reg(code.ir.context,u8(u32(BuiltinScalar::U64)));
    write_local(code.ir.output,OP_LOAD_LOCAL,error,error_slot);
    code.ir.emit(code.ir.context,code.ir.output);
    write_raise(code.ir.output,error);
    code.ir.emit(code.ir.context,code.ir.output);
    return Release(address(),0,Need::Complete);
   }
   let dataset=output_at(outputs,cursor.index);
   if(dataset.writes!=0){code.swap(code.ir.context,code.completed);}
   let layout=ir.inspect(dataset.layout);
   u32 part=0;
   while(part<4){
    let component=ir.inspect(node_at(layout.second,u64(part),N_COMPONENT));
    cursor.words[part]=load(context,Packet::Input,u8(component.c),dataset.packet+u32(component.a));
    part+=1;
   }
   let fields=ir.inspect(dataset.type).second;
   initialize_guards(context,fields.count);
   usize index=0u64;
   while(index<dataset.owner_offsets.count){
    let offset=unsafe_position<u32>(node_at(dataset.owner_offsets,index,0).data);
    let reg=load(context,Packet::Output,boolean,marker_word(dataset.base,index));
    guard(context,ownership_component(fields,offset,ir),reg);
    index+=1u64;
   }
   cursor.phase=dataset.writes!=0 ? Phase::CloseDataset : Phase::AfterDataset;
   return Release(dataset.type.data,0,Need::Dataset);
  }else{
   if(cursor.phase==Phase::CloseDataset){close_group(Group::Completed,completed,0,code);}
   cursor.index+=1u64;
   cursor.phase=Phase::Dataset;
  }
 }
}

