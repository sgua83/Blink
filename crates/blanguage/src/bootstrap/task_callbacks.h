module bootstrap.task_callbacks;
import codec.ir_dataflow;

struct InputHost {
 cfn<u32,address> frame;
 cfn<void,address,usize> parameter;
};
struct SelectionAddress { array<usize,2> words; };
struct SelectionInputs {
 Span components;
 Span registers;
 Node result;
 SelectionAddress input_words;
 SelectionAddress output_words;
};
struct SelectionLoad { SelectionAddress source; usize original; u32 word; u8 scalar; u32 returned; };
struct SelectionHost {
 Host ir;
 cfn<void,address,SelectionLoad> load;
};

extern "C" u32 callback_inputs(u32 frame,usize count,address context,InputHost host) on cpu
 requires nonzero(host.frame) requires nonzero(host.parameter);
extern "C" void selection_inputs(SelectionInputs inputs,address context,SelectionHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.load);
extern "C" void selection_ready(usize owners,u32 base,u32 stride,address context,cfn<void,address,usize,u32> emit) on cpu
 requires nonzero(emit);
