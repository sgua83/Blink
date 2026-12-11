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

extern "C" SelectionCounts selection_inputs(Span components,Span registers,Node result,
 Host ir,address snapshot_words,address returned_words) on cpu
 requires nonzero(ir.inspect) {
 usize index=0u64;
 while(index<components.count && index<registers.count) {
  View field=ir.inspect(node_at(components,index,N_COMPONENT));
  unsafe_position<SelectionWord>(unsafe_address(address_bits(snapshot_words)+index*size_of<SelectionWord>()))=
   SelectionWord(word_at(registers,index),u32(field.a),u8(field.c));
  index+=1u64;
 }
 usize snapshot=index;
 let output=ir.inspect(result);
 index=0u64;
 while(index<output.second.count) {
  View field=ir.inspect(node_at(output.second,index,N_COMPONENT));
  unsafe_position<SelectionWord>(unsafe_address(address_bits(returned_words)+index*size_of<SelectionWord>()))=
   SelectionWord(index,u32(field.a),u8(field.c));
  index+=1u64;
 }
 return SelectionCounts(snapshot,index);
}

extern "C" void selection_ready(usize owners,u32 base,u32 stride,address words) on cpu {
 usize owner=0u64;
 while(owner<owners){
  unsafe_position<u32>(unsafe_address(address_bits(words)+owner*size_of<u32>()))=base+u32(owner)*stride;
  owner+=1u64;
 }
}
