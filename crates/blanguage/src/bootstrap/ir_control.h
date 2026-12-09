module bootstrap.ir_control;
import codec.ir_dataflow;

struct StoredPositionHost {
 Host ir;
 cfn<u32,address,usize> zero_offset;
 cfn<u32,address,address> matches_position;
};
extern "C" address stored_position(Span code,Span registers,u32 word,u32 scalar,address context,StoredPositionHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.zero_offset) requires nonzero(host.matches_position);

enum StoredTransfer:u32 { Continue=0; Exit=1; Break=2; };
enum StoredTruth:u32 { Both=0; Yes=1; No=2; };
struct StoredWriteHost {
 Host ir;
 cfn<u32,address> active;
 cfn<void,address,StoredTransfer> transfer;
 cfn<void,address,usize,Span,Span> branch;
 cfn<void,address,Span> scope;
 cfn<void,address,usize> write;
};
extern "C" void stored_write_paths(Span code,address context,StoredWriteHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.active) requires nonzero(host.transfer)
 requires nonzero(host.branch) requires nonzero(host.scope) requires nonzero(host.write);
extern "C" void stored_arms(address context,StoredTruth truth,cfn<void,address,u32,u32> arm) on cpu
 requires nonzero(arm);

struct InterferenceHost {
 Host ir;
 cfn<void,address,usize,Span,Span> branch;
 cfn<void,address,Span,Span> nested;
 cfn<void,address,usize> write;
};
extern "C" void iteration_interference(Span code,address context,InterferenceHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.branch) requires nonzero(host.nested) requires nonzero(host.write);

struct LoopPaths { address live; address exited; };
enum LoopPathOp:u32 { RecordBreak=0; Clear=1; Union=2; };
struct LoopPathHost {
 Host ir;
 address context;
 cfn<void,address,LoopPathOp,address,address,address> op;
 cfn<void,u32,usize,Span,Span,LoopPaths,LoopPathHost> enter;
};
struct InitialLoopEdit { address block; usize index; };
struct InitialLoopBodies { address first; address second; };
enum InitialLoopStackAction:u32 { Push=0; Pop=1; RecordBreak=2; };
struct InitialLoopEditor {
 Host ir; address context;
 cfn<Span,address> block;
 cfn<InitialLoopBodies,address,usize> bodies;
 cfn<InitialLoopEdit,address,InitialLoopStackAction,InitialLoopEdit> stack;
};
enum InitialLoopPhase:u32 { Begin=0; Scan=1; Explicit=2; Natural=3; Replace=4; Append=5; Done=6; };
struct InitialLoopCursor { InitialLoopEdit edit; InitialLoopPhase phase; u32 flow; u32 natural; };
enum InitialLoopNeed:u32 { Reserve=0; Explicit=1; Natural=2; RecordExit=3; Replace=4; Append=5; Complete=6; };
struct InitialLoopStep { InitialLoopCursor cursor; InitialLoopNeed need; };
extern "C" InitialLoopStep initial_loop_step(InitialLoopCursor cursor,u32 produced,usize inserted,InitialLoopEditor host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.block) requires nonzero(host.bodies)
 requires nonzero(host.stack);
extern "C" void loop_exit_paths(Span code,LoopPaths paths,LoopPathHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.op) requires nonzero(host.enter);
extern "C" void loop_path_branch(Span yes_code,Span no_code,LoopPaths parent,
 LoopPaths yes,LoopPaths no,LoopPathHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.op) requires nonzero(host.enter);
extern "C" void loop_path_scope(Span code,LoopPaths parent,LoopPaths child,LoopPathHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.op) requires nonzero(host.enter);
struct LoopBorrowEdge { usize level; usize input; u32 present; };
struct LoopBorrowHost {
 cfn<LoopBorrowEdge,address> inspect;
 cfn<address,address,usize> source;
 cfn<void,address,address> replace;
 cfn<void,address> retain;
};
extern "C" void project_loop_borrow(address context, usize scope, LoopBorrowHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.source)
 requires nonzero(host.replace) requires nonzero(host.retain);
