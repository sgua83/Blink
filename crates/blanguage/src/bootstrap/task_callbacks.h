module bootstrap.task_callbacks;
import codec.ir_dataflow;

extern "C" u32 callback_inputs(u32 frame,usize count,address context,
 cfn<u32,address> frame_input,cfn<void,address,usize> parameter) on cpu
 requires nonzero(frame_input) requires nonzero(parameter);
extern "C" void selection_inputs(Span components,Span registers,Node result,
 usize in_low,usize in_high,usize out_low,usize out_high,address context,Host ir,
 cfn<void,address,usize,usize,usize,u32,u8,u32> load) on cpu
 requires nonzero(ir.inspect) requires nonzero(load);
extern "C" void selection_ready(usize owners,u32 base,u32 stride,address context,cfn<void,address,usize,u32> emit) on cpu
 requires nonzero(emit);
