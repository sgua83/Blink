module bootstrap.task_completion;
import codec.ir_dataflow;

enum Phase:u32 { Begin=0; Position=1; AfterPosition=2; Owner=3; AfterOwner=4; Dataset=5; AfterDataset=6; CloseDataset=7; };
enum Packet:u32 { Input=0; Output=1; };
enum Group:u32 { Completed=0; Owner=1; };
struct Cursor {
 Phase phase; usize index; usize owner; usize owner_test; array<usize,4> words;
};
struct Completion {
 address result; u32 result_owns; Span outputs;
 array<usize,2> output; usize completed; usize error_slot;
};
struct TaskOutputLocation {
 Node type; Node layout; address guard; u32 packet; u32 writes; u32 base; Span owner_offsets; Span owner_types;
};
struct Code {
 address builder;
 address output;
 address completed;
 address owner;
 address empty;
 usize bytes;
 cfn<void,address,address> take;
 cfn<usize,address,address> swap;
 cfn<usize,address,u8> register;
 cfn<void,address,address> emit;
};
struct ReleaseHost {
 Host ir;
 cfn<usize,address,Packet,u8,u32> load;
 cfn<void,address,usize> initialize_guards;
 cfn<void,address,usize,usize> guard;
};
enum Need:u32 { Value=0; Dataset=1; Complete=2; };
struct Release { address type; u32 offset; Need need; };
extern "C" Release resume_release(inout Cursor cursor,Completion completion,address context,ReleaseHost host,Code code) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(code.swap) requires nonzero(code.take)
 requires nonzero(code.register) requires nonzero(code.emit)
 requires nonzero(host.load) requires nonzero(host.initialize_guards) requires nonzero(host.guard);
