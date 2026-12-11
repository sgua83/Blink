module bootstrap.task_completion;
import codec.ir_dataflow;

enum Phase:u32 { Begin=0; Position=1; AfterPosition=2; Owner=3; AfterOwner=4; Dataset=5; AfterDataset=6; CloseDataset=7; };
enum Packet:u32 { Input=0; Output=1; };
enum Group:u32 { Completed=0; Owner=1; };
struct Cursor {
 Phase phase; usize index; usize owner; usize owner_test; array<usize,4> words;
};
struct TaskOutputLocation {
 Node type; Node layout; address guard; u32 packet; u32 writes; u32 base; Span owner_offsets; Span owner_types;
};
enum Need:u32 { Value=0; Dataset=1; Complete=2; };
struct Release { address type; u32 offset; Need need; };
extern "C" Release resume_release(inout Cursor cursor,
 address result,u32 result_owns,Span outputs,usize out_low,usize out_high,usize completed,usize error_slot,
 address context,Host ir,cfn<usize,address,Packet,u8,u32> load,
 cfn<void,address,usize> initialize_guards,cfn<void,address,usize,usize> guard,
 NativeEmitter emit_ir,address completed_block,address owner_block,address empty_block,usize block_bytes,
 cfn<void,address,address> take,cfn<usize,address,address> swap) on cpu
 requires nonzero(ir.inspect) requires nonzero(swap) requires nonzero(take)
 requires nonzero(emit_ir.reg) requires nonzero(emit_ir.emit)
 requires nonzero(load) requires nonzero(initialize_guards) requires nonzero(guard);

