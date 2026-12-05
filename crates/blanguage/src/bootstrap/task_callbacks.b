module bootstrap.task_callbacks;
import codec.ir_dataflow;

extern "C" u32 callback_inputs(u32 frame,usize count,address context,InputHost host) on cpu
 requires nonzero(host.frame) requires nonzero(host.parameter) {
 if(frame!=0){
  u32 failed=host.frame(context);
  if(failed!=0){return failed;}
 }
 usize index=0u64;
 while(index<count){
  host.parameter(context,index);
  index+=1u64;
 }
 return 0;
}


void selection_load(Span fields, Span registers, SelectionAddress address_words, address context, SelectionHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.load) {
    usize index=0u64;
    while(index<fields.count && index<registers.count) {
        View field=host.ir.inspect(node_at(fields,index,N_COMPONENT));
        host.load(context,SelectionLoad(address_words,word_at(registers,index),u32(field.a),u8(field.c),0));
        index+=1u64;
    }
}

extern "C" void selection_inputs(SelectionInputs inputs,address context,SelectionHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.load) {
    let packet=host.ir.inspect(inputs.packet);
    selection_load(packet.second,inputs.registers,inputs.input_words,context,host);
    let result=host.ir.inspect(inputs.result);
    usize index=0u64;
    while(index<result.second.count) {
        View field=host.ir.inspect(node_at(result.second,index,N_COMPONENT));
        host.load(context,SelectionLoad(inputs.output_words,index,u32(field.a),u8(field.c),1));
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
