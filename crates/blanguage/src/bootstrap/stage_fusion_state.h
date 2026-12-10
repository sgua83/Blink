module bootstrap.stage_fusion_state;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;

struct LocalValue { u64 slot; u64 value; };
struct InstructionStorage { address first_code; address second_code; address payload; };

enum VfRegMap:u32 { Aliases=0; Locals=1; };
enum VfAction:u32 { Discard=0; Keep=1; Stop=2; };
enum VfReuseKind:u32 { Expression=0; LocalRead=1; IndexedStoreRead=2; IndexedRead=3; };
enum VfRole:u32 { Value=0; Quotient=1; Remainder=2; };
struct VfExpression { u32 kind; u32 operation; u64 first; u64 second; u64 third; u64 count; };
struct VfOptional { u64 value; u32 present; };
struct VfDivision { u64 instruction; u64 quotient; u64 remainder; u32 mask; };
struct VfMemory { u64 value; address producer; u32 present; };
struct VfReuse { address producer; VfReuseKind kind; VfRole role; u32 paired; };
struct VfResultLocation { u64 index; u64 count; ResultRole role; };
struct VfOriginHost {
    u64 stride;
    cfn<void,address,u64,address,VfReuse> capture;
    cfn<void,address> discard;
};
struct VfOriginWriter {
    address sink;
    cfn<void,address,address,VfResultLocation> collect;
    cfn<void,address,address,VfReuseKind> attach;
};
struct VfBlockInput { address code; Span registers; Span inputs; RewriteSpan outputs; };
struct VfReductionRows { Span registers; array<RewriteSpan,6> roots; };
enum ReductionConsumer:u32 { Packed=0; CpuRange=1; Shader=2; };
struct ReductionEnds { usize invariant_end; usize initialize_end; usize project_end; };
struct VfInputOrigins {
    address reads;
    address inputs;
    cfn<void,address,address> accept;
    cfn<void,address,address,u32,u64> finish_input;
};
struct VfRows { usize data; u64 count; u64 capacity; };
struct VfRegisters { VfRows aliases; VfRows locals; };
struct VfHost {
    Host values;
    cfn<InstructionStorage,address> storage;
    RewriteHost rewrite;
    cfn<Span,address> instruction_span;
    cfn<void,address,u64> truncate;
    cfn<void,address,address,address> pair_origin;
    VfOriginHost origin;
};
struct VfPath { VfRows rows; u32 reached; };
struct VfFlow { VfPath next; VfPath exits; };
struct VfValues { VfRegisters registers; VfRows memory; };

address span_item_at(Span code, u64 index) on cpu;
VfRows vf_empty_rows() on cpu;
void vf_reserve(inout VfRows rows, u64 needed, u64 stride) on cpu;
void vf_release(VfRows rows) on cpu;
void vf_move_rows(address target, address source, VfRegMap map) on cpu;
VfRows vf_copy_rows(VfRows original, usize stride) on cpu;
void vf_release_registers(address values) on cpu;
void vf_merge_aliases(address target, address source) on cpu;
VfOptional vf_get(address values, VfRegMap map, u64 slot) on cpu;
void vf_put(address values, VfRegMap map, u64 slot, u64 value) on cpu;
void vf_remove_range(address values, u64 start, u64 end) on cpu;
extern "C" void vf_remove_local(address values, usize slot) on cpu;
extern "C" u64 vf_value_root(address values, u64 reg) on cpu;
void vf_rebind_roots(address registers, RewriteSpan roots) on cpu;
VfPath vf_no_path() on cpu;
VfPath vf_snapshot(address values) on cpu;
address vf_registers(address values) on cpu;
void vf_clear_memory(address values) on cpu;
VfMemory vf_memory_get(address values, u64 binding, u64 index, u32 word) on cpu;
void vf_memory_insert(address values, u64 binding, u64 index, u32 word, u64 value, address producer) on cpu;
void vf_memory_forget(address values, u64 binding, bool store, u64 index, u32 word) on cpu;
void vf_forget_indexed(View indexed, address values, bool memory, Host ir) on cpu
    requires nonzero(ir.inspect);
void vf_forget_call(Node source, address values, VfHost host) on cpu
    requires nonzero(host.values.inspect);
void vf_merge(inout VfPath left, VfPath right) on cpu;
bool vf_resume(address values, inout VfFlow flow, VfFlow step, bool keep_exits) on cpu;
VfValues vf_empty_values() on cpu;
VfValues vf_fork_values(address values) on cpu;
VfValues vf_take_values(address values) on cpu;
void vf_release_values(address values) on cpu;
