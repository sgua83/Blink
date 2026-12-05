module bootstrap.ir_dataflow;
import codec.ir_dataflow;

// One original instruction vocabulary, shared by the actual IR consumers.
// Operation identities follow the original IR SubgroupOp.
enum SubgroupOperation:u32 {
    Lane=0; Size=1; Id=2; Elect=3; Any=4; All=5; Count=6; PrefixCount=7;
    BroadcastFirst=8; Shuffle=9; ShuffleXor=10; ShuffleUp=11; ShuffleDown=12;
    Sum=13; ExclusiveSum=14; Min=15; Max=16; BitAnd=17; BitOr=18; BitXor=19;
    ExclusiveBitAnd=20; ExclusiveBitOr=21; ExclusiveBitXor=22;
};
extern "C" u32 has_function_exit(Span code,Host host) on cpu requires nonzero(host.inspect);
extern "C" u32 parallel_frame_operand(address context,usize reg) on cpu;
extern "C" u32 parallel_frame_used(Span code,Span frame,Host host) on cpu requires nonzero(host.inspect);
extern "C" u32 parallel_scope_required(Span code,Host host) on cpu requires nonzero(host.inspect);
struct Word { u32 present; usize value; };
struct Results { Span first; Span second; usize a; usize b; usize inline_count; usize index; };
struct Locals {
 Node source; u32 mode; u32 writing; usize phase; usize entry; usize alias;
 usize position; usize end; u32 active;
};
Results view_results(View value,Host host) on cpu requires nonzero(host.inspect);
struct RegisterDefinition { address instruction; usize top; };
extern "C" RegisterDefinition register_definition(Span code,usize reg,Host host) on cpu
 requires nonzero(host.inspect);
Locals view_locals(View value,u32 writing,Host host) on cpu requires nonzero(host.inspect);

extern "C" Results results(Node source,Host host) on cpu requires nonzero(host.inspect);
extern "C" Word next_result(inout Results state) on cpu;
enum ResultRole:u32 { Value=0; Quotient=1; Remainder=2; };
struct OriginResults { Results outputs; usize count; ResultRole role; };
struct OriginResult { usize reg; ResultRole role; };
OriginResults origin_results(read View value,Host host) on cpu requires nonzero(host.inspect);
OriginResult next_origin_result(inout OriginResults state) on cpu;
extern "C" void result_origins(Node source,Host host,address context,
 cfn<u32,address,usize,usize,usize,ResultRole> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit);

extern "C" bool accessed(usize access,u32 writing) on cpu;
extern "C" Locals locals(Node source,u32 writing,Host host) on cpu requires nonzero(host.inspect);
extern "C" void visit_local_writes(Span code,Host host,address context,cfn<void,address,usize> visit) on cpu
 requires nonzero(host.inspect) requires nonzero(visit);
extern "C" Word next_local(inout Locals state,Host host) on cpu requires nonzero(host.inspect);
enum TransferSearch:u32 { LoopLocal=0; LoopAndExit=1; FunctionExit=2; };
struct RangePart { u32 more; u32 local; usize begin; usize end; };
struct ReadStorage {address data;usize capacity;};
struct ReadList {ReadStorage storage;usize count;};
const u32 READ_HEAP_ZERO=8;

Node empty_node() on cpu;
Word absent() on cpu;
Word found(usize value) on cpu;
bool block_transfers(Span code,TransferSearch search,Host host) on cpu
 requires nonzero(host.inspect);
RangePart alias_range(Node source,usize index,Host host) on cpu requires nonzero(host.inspect);
void move_ir_row(Span code,usize target,usize source) on cpu;
void swap_ir_rows(Span code,usize left,usize right) on cpu;
void reserve_reads(inout ReadStorage storage,usize needed,usize stride,u32 flags) on cpu;
address read_row(ReadStorage storage,usize index,usize stride) on cpu;
address append_read(inout ReadList rows,usize stride) on cpu;
void release_reads(ReadStorage storage) on cpu;
