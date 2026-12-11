module bootstrap.task_callbacks;
import codec.ir_dataflow;

extern "C" u32 callback_inputs(u32 frame,usize count,address context,
 cfn<u32,address> frame_input,cfn<void,address,usize> parameter) on cpu
 requires nonzero(frame_input) requires nonzero(parameter) {
 if(frame!=0){
  u32 failed=frame_input(context);
  if(failed!=0){return failed;}
 }
 usize index=0u64;
 while(index<count){
  parameter(context,index);
  index+=1u64;
 }
 return 0;
}

void selection_load(Span fields, Span registers, SelectionAddress address_words, address context,
 Host ir, cfn<void,address,SelectionLoad> load) on cpu
    requires nonzero(ir.inspect) requires nonzero(load) {
    usize index=0u64;
    while(index<fields.count && index<registers.count) {
        View field=ir.inspect(node_at(fields,index,N_COMPONENT));
        load(context,SelectionLoad(address_words,word_at(registers,index),u32(field.a),u8(field.c),0));
        index+=1u64;
    }
}

extern "C" void selection_inputs(SelectionInputs inputs,address context,Host ir,
 cfn<void,address,SelectionLoad> load) on cpu
    requires nonzero(ir.inspect) requires nonzero(load) {
    selection_load(inputs.components,inputs.registers,inputs.input_words,context,ir,load);
    let result=ir.inspect(inputs.result);
    usize index=0u64;
    while(index<result.second.count) {
        View field=ir.inspect(node_at(result.second,index,N_COMPONENT));
        load(context,SelectionLoad(inputs.output_words,index,u32(field.a),u8(field.c),1));
        index+=1u64;
    }
}

extern "C" void selection_ready(usize owners,u32 base,u32 stride,address context,cfn<void,address,usize,u32> emit) on cpu
 requires nonzero(emit) {
 usize owner=0u64;
 while(owner<owners){
  emit(context,owner,base+u32(owner)*stride);
  owner+=1u64;
 }
}
