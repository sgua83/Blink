module bootstrap.stage_fusion;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.proof_facts;

struct BindingSpan {
    address data;
    u64 count;
};
// output contains left_count original bindings, with space for right.count more.
// The returned index starts the sorted union in that same output buffer.
extern "C" u64 merge_bindings(address output, u64 left_count, BindingSpan right) on cpu;

struct TileUsageInput {
    Span code;
    StorageHost source;
    StorageLayout layout;
    i64 first_phase;
};
struct TileUsageOutput { address context; cfn<address,address,usize> reserve; };
struct TileUsageResult { StorageFacts storage; usize count; };
extern "C" TileUsageResult collect_tile_usage(TileUsageInput input, TileUsageOutput output) on cpu
    requires nonzero(input.source.fields.inspect)
    requires nonzero(input.layout.reserve_groups) requires nonzero(output.reserve);

enum TileScratch:u32 { Rows=0; Members=1; Narrow=2; Wide=3; Cells=4; };
struct TileExtents { u64 narrow; u64 wide; };
struct TileLayoutResult { TileExtents extents; u64 count; };
struct TileLayoutInput {
    Span tiles;
    Span groups;
    Span publication_phases;
    address uses;
    u64 use_count;
    u32 wide;
    u32 publish;
};
struct TileLayoutHost {
    Host ir;
    address context;
    cfn<address,address,TileScratch,u64> reserve;
    cfn<address,address,u64> words;
};
extern "C" TileLayoutResult place_tile(TileLayoutInput input, TileLayoutHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.reserve)
    requires nonzero(host.words);


struct WriteEnd { u32 end; u32 present; };
struct StageGuarantee {
    u64 binding;
    u64 start;
    u64 end;
};
enum GuaranteeKind:u32 { Prefix=0; Element=1; };
struct GuaranteeCounts { u64 prefix; u64 element; };
struct GuaranteeHost {
    address context;
    cfn<StageGuarantee,address,GuaranteeKind,u64> field;
    cfn<void,address,GuaranteeKind,u64,u64> swap_slots;
    cfn<WriteEnd,address,u64,u64> seek;
    cfn<WriteEnd,address> next;
};

// Seek to the original writes of one binding whose starts precede the field end.
// Retain original guarantee order when compacting both lists.
extern "C" GuaranteeCounts retain_stage_guarantees(address writes, GuaranteeCounts counts, GuaranteeHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.swap_slots)
    requires nonzero(host.seek) requires nonzero(host.next);

struct LocalValue { u64 slot; u64 value; };

enum TilePrivateSpace:u64 { Register=0u64; Local=1u64; };
struct TilePrivateKey { TilePrivateSpace space; usize index; };
TilePrivateKey tile_private_at(Span slots,usize index) on cpu;


struct InstructionStorage { address first_code; address second_code; address payload; address input; };

enum VfRegMap:u32 { Aliases=0; Locals=1; };
enum VfDivisionChoice:u32 { Quotient=1; Remainder=2; Both=3; };
enum VfAction:u32 { Discard=0; Keep=1; Stop=2; };
enum VfReuseKind:u32 { Expression=0; LocalRead=1; IndexedStoreRead=2; IndexedRead=3; };
enum VfRole:u32 { Value=0; Quotient=1; Remainder=2; };
struct VfExpression { u32 kind; u32 operation; u64 first; u64 second; u64 third; u64 count; };
struct VfOptional { u64 value; u32 present; };
struct VfDivision { u64 instruction; u64 quotient; u64 remainder; u32 mask; };
struct VfMemory { u64 value; u64 origin; u32 present; };
struct VfReuse { address origin; VfReuseKind kind; VfRole role; u32 paired; };
struct VfResultLocation { u64 index; u64 count; ResultRole role; };
struct VfOriginHost {
    u64 stride;
    cfn<address,address,u64,u64> resize;
    cfn<void,address,u64,address,VfReuse> capture;
    cfn<void,address> discard;
};
struct VfOriginWriter {
    address sink;
    cfn<void,address,address,VfResultLocation> collect;
    cfn<void,address,address,VfReuseKind> attach;
};
struct VfReduction { address parts; Span registers; address roots; };
struct VfReductionOrigins {
    address reads;
    address inputs;
    cfn<void,address,address> accept;
    cfn<void,address,address,u32,u64> finish_input;
};
struct VfRows { usize data; u64 count; u64 capacity; };
struct VfRegisters { VfRows aliases; VfRows locals; };
struct VfExpressions { VfRows entries; VfRows arguments; VfRows buckets; };
struct VfPath { VfRows rows; u32 reached; };
struct VfFlow { VfPath next; VfPath exits; };
struct VfMemoryHost {
    usize stride;
    usize origin_offset;
    cfn<address,address,u64,u64> resize;
    cfn<void,address,address,u64> move_rows;
    cfn<void,address,address> capture_origin;
    cfn<void,address,address> copy_origin;
    cfn<void,address> drop_origin;
};
struct VfHost {
    Host values;
    cfn<InstructionStorage,address> storage;
    RewriteHost rewrite;
    cfn<Span,address> instruction_span;
    cfn<void,address,address> swap_instructions;
    cfn<void,address,u64> truncate;
    cfn<address,address,u64,u64> resize_rows;
    cfn<address,address,u64,u64> scratch;
    cfn<void,address,VfDivisionChoice,u64,u64> rewrite_division;
    cfn<void,address,address,address,address,u64,u64,u64> pair;
    VfOriginHost origin;
    VfMemoryHost memory;
};
// All pointers borrow this invocation's actual nodes or native owning containers.
extern "C" u64 value_root(address values,u64 reg) on cpu;
extern "C" void value_rebind_roots(address registers,RewriteSpan roots) on cpu;
extern "C" void value_release_registers(address values,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize);
extern "C" void value_release_memory(address state,VfMemoryHost memory) on cpu
    requires nonzero(memory.resize) requires nonzero(memory.drop_origin);
extern "C" void value_release_expressions(address state,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize);
extern "C" void value_order_origins(address state,u64 stride) on cpu;
extern "C" void value_retain_origins(RewriteSpan code,address state,Host read,RewriteHost write,
    u64 stride,VfOriginWriter writer) on cpu requires nonzero(read.inspect) requires nonzero(write.inspect)
    requires nonzero(writer.collect) requires nonzero(writer.attach);
extern "C" bool value_take_input_origins(address state,u64 result,address sink,VfOriginHost host,
    cfn<void,address,address> accept) on cpu requires nonzero(host.discard) requires nonzero(accept);
extern "C" void value_release_origins(address state,cfn<address,address,u64,u64> resize,VfOriginHost host) on cpu
    requires nonzero(resize) requires nonzero(host.resize) requires nonzero(host.discard);
extern "C" VfFlow value_block(address block,address values,address expressions,address context,
    Span registers,VfHost host,bool keep_expressions) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect) requires nonzero(host.resize_rows) requires nonzero(host.scratch)
    requires nonzero(host.rewrite_division) requires nonzero(host.pair)
    requires nonzero(host.origin.capture) requires nonzero(host.origin.resize)
    requires nonzero(host.memory.resize) requires nonzero(host.memory.move_rows)
    requires nonzero(host.memory.capture_origin) requires nonzero(host.memory.drop_origin) requires nonzero(host.memory.copy_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.swap_instructions) requires nonzero(host.truncate);
extern "C" void value_discard_flow(VfFlow flow,cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize);

extern "C" void value_reduction(VfReduction input,VfHost host,VfOriginWriter writer,VfReductionOrigins origins) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect) requires nonzero(host.resize_rows) requires nonzero(host.scratch)
    requires nonzero(host.rewrite_division) requires nonzero(host.pair)
    requires nonzero(host.origin.capture) requires nonzero(host.origin.resize) requires nonzero(host.origin.discard)
    requires nonzero(host.memory.resize) requires nonzero(host.memory.move_rows)
    requires nonzero(host.memory.capture_origin) requires nonzero(host.memory.drop_origin) requires nonzero(host.memory.copy_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.swap_instructions) requires nonzero(host.truncate)
    requires nonzero(writer.collect) requires nonzero(writer.attach)
    requires nonzero(origins.accept) requires nonzero(origins.finish_input);
