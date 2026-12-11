module bootstrap.task_callbacks;
import codec.ir_dataflow;

struct SelectionWord { usize original; u32 word; u8 scalar; };
struct SelectionCounts { usize snapshot; usize returned; };

extern "C" u32 callback_inputs(u32 frame,usize count,address context,
 cfn<u32,address> frame_input,cfn<void,address,usize> parameter) on cpu
 requires nonzero(frame_input) requires nonzero(parameter);
extern "C" SelectionCounts selection_inputs(Span components,Span registers,Node result,
 Host ir,address snapshot_words,address returned_words) on cpu
 requires nonzero(ir.inspect);
extern "C" void selection_ready(usize owners,u32 base,u32 stride,address words) on cpu;
