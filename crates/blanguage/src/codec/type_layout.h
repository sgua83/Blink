module codec.type_layout;
import codec.ir_dataflow;
import codec.builtin_type;
import codec.number_text;

struct MipExtent { u32 width; u32 height; u32 depth; };
extern "C" u32 mip_level_count(MipExtent base) on cpu;
extern "C" MipExtent mip_extent(MipExtent base, u32 level) on cpu;

struct StagedImageMip { MipExtent extent; u64 offset; u64 bytes; };
extern "C" u64 staged_image_mips(MipExtent base, u32 levels, u64 texel_bytes, u32 alignment,
    address context, cfn<void,address,u32,StagedImageMip> record) on cpu
    requires nonzero(alignment) requires nonzero(record);

enum ImageRowsStatus:u32 { Valid = 0; RowStride = 1; Range = 2; };
extern "C" ImageRowsStatus image_rows_status(u64 first, u32 width, u32 height, u32 row_stride, u32 count) on cpu;

struct ImagePageSource {
    u64 first;
    u32 width; u32 height; u32 row_stride;
    u32 count; u32 page_records; u32 texel_bytes;
};
struct ImagePageRegion {
    u64 byte_offset;
    u32 page; u32 first_in_page; u32 row_length;
    u32 column; u32 row; u32 width; u32 height;
};
extern "C" void image_page_regions(ImagePageSource source, address context,
    cfn<void,address,ImagePageRegion> record) on cpu
    requires nonzero(source.page_records) requires nonzero(source.row_stride) requires nonzero(record);

struct CpuTextureShape {
    u32 levels;
    u32 repeat_u; u32 repeat_v; u32 repeat_w;
    u32 format;
};
struct CpuTextureLevel { MipExtent extent; address pixels; };
struct CpuTextureDescription { u32 levels; u32 address_bits; address mips; u32 format; };
struct CpuTextureSource {
    address context;
    cfn<CpuTextureShape,address,usize> shape;
    cfn<CpuTextureLevel,address,usize,u32> mip;
};
extern "C" void describe_cpu_textures(usize count, CpuTextureSource source, address descriptions, address levels)
    on cpu requires nonzero(source.shape) requires nonzero(source.mip);

struct VectorLayout {
    u64 size;
    u32 alignment;
};

extern "C" VectorLayout vector(u32 scalar_size, u32 scalar_alignment, u64 count) on cpu;

struct FieldPlacement {
    u64 offset;
    u64 end;
    u32 alignment;
};

extern "C" FieldPlacement place(u32 size, u32 alignment, u32 field_size, u32 field_alignment)
    on cpu requires nonzero(field_alignment);
extern "C" u64 natural_size(u32 size, u32 alignment) on cpu requires nonzero(alignment);
extern "C" bool accepts_stride(u32 size, u32 alignment, u32 stride)
    on cpu requires nonzero(alignment);

struct ArrayLayout {
    u64 size;
    u64 stride;
};

extern "C" ArrayLayout fixed_array(u32 element_size, u32 alignment, u32 count)
    on cpu requires nonzero(alignment);

struct VariantLayout {
    u64 size;
    u32 alignment;
};

extern "C" VariantLayout tagged_variant(u32 payload_size, u32 payload_alignment) on cpu;

extern "C" u64 task_wait_size(u32 size, u32 alignment, usize sources) on cpu requires nonzero(alignment);
extern "C" FieldPlacement task_completion(u32 size, u32 payload_alignment, u32 header_size, u32 header_alignment)
    on cpu requires nonzero(header_alignment);

enum Property:u32 { Dataset=0; Resources=1; Arrays=3; Views=4; Borrows=5; Task=6; };
enum Child:u32 { Variant=0; Array=1; Field=2; };
struct TypeNode {
    u32 task; u32 cleanup; u32 dataset; u32 view; u32 array; u32 address;
    usize variants; usize fields; u32 count; u32 alignment;
};
struct TypeHost {
    cfn<TypeNode,address> ensures memory(read) inspect;
    cfn<address,address,Child,usize> ensures memory(read) child;
};
extern "C" u32 contains(address value, Property property, TypeHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child);

struct NumericNode {
    address name;usize length;u32 function;u32 enumeration;usize variants;
    u32 view;u32 array;usize fields;usize components;
};
struct NumericHost {
    TypeHost types;
    cfn<NumericNode,address> ensures memory(read) inspect;
    cfn<u32,address,usize> ensures memory(read) scalar;
};
extern "C" u32 numeric(address value,NumericHost host) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.inspect) requires nonzero(host.scalar);

struct TypePart { address value; u32 offset; };
struct FieldHost {
    TypeHost types;
    cfn<TypePart,address,usize> ensures memory(read) part;
};
extern "C" void task_output_owners(address value, u32 base, FieldHost host, address context,
    cfn<void,address,u32,address> emit) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.part) requires nonzero(emit);

struct Text { address bytes; usize length; };
struct PathEntry { Text name; TypePart part; u32 discriminant; };
struct PathHost {
    FieldHost fields;
    cfn<PathEntry,address,Child,usize> ensures memory(read) entry;
    cfn<u32,address,u32> ensures memory(read) tag;
};
extern "C" TypePart field(address value, Text path, address words, usize word_count,
    u32 active, PathHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.part)
    requires nonzero(host.entry) requires nonzero(host.tag);


u8 path_byte(Text text, usize index) on cpu;
bool same_name(Text a, Text b) on cpu;
PathEntry named_entry(address value, Text name, Child kind, usize count,
    cfn<PathEntry,address,Child,usize> ensures memory(read) entry) on cpu requires nonzero(entry);

extern "C" void linear_positions(u32 base, u32 stride, u64 count, address context,
    cfn<void,address,u64,u32> emit) on cpu requires nonzero(emit);
extern "C" VectorLayout ray_hit_fields(address context,
    cfn<void,address,Text,u32,BuiltinType> emit) on cpu requires nonzero(emit);
extern "C" address field_layout_at(address value, u32 offset, address expected, PathHost host,
    cfn<u32,address,address> ensures memory(read) equal) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.entry) requires nonzero(equal);

struct LengthPair { u64 left; u64 right; };
struct LengthHost {
    cfn<u64,address,u64> ensures memory(read) fixed_count;
    cfn<LengthPair,address,u64> ensures memory(read) relation;
    cfn<u64,address,u64,u64> fixed_binding;
    cfn<address,address> allocate;
};

extern "C" u32 same_length(LengthPair query, u64 relations, address context, LengthHost host) on cpu
    requires nonzero(host.fixed_count) requires nonzero(host.relation)
    requires nonzero(host.fixed_binding) requires nonzero(host.allocate);

enum SlotOperation : u32 {
    Map = 0; Reduce = 1; CustomReduce = 2; CustomScan = 3; CustomSegmentedReduce = 4;
    SegmentedReduce = 5; ScanExclusive = 6; Compact = 7; StableSort = 8;
};
struct StageSlots {
    SlotOperation operation;
    u32 prefix;
    u32 selection;
    usize source;
    usize target;
};
struct ExecutionBuffers { usize indirect; usize auxiliary; };

extern "C" ExecutionBuffers device_slots(address stages, usize count, usize buffers,
    cfn<StageSlots,address,usize> ensures memory(read) stage) on cpu requires nonzero(stage);

struct StageSpan { address data; usize count; };
enum StageInstruction : u32 { Ordinary = 0; Tile = 1; Append = 2; Storage = 3; Collective = 4; Block = 5; Subgroup = 6; };
// Collective uses operand for the operator and first for the original results.
// Block uses first and second for the original instruction spans.
struct StageInstructionFields {
    StageInstruction kind;
    u32 operand;
    usize index;
    StageSpan first;
    StageSpan second;
};
extern "C" u64 tile_scratch_bytes(u32 width, StageSpan code, address registers,
    cfn<StageInstructionFields,StageSpan,usize> ensures memory(read) inspect,
    cfn<BuiltinScalar,address,StageSpan,usize> ensures memory(read) scalar_type) on cpu
    requires nonzero(inspect) requires nonzero(scalar_type);
extern "C" u32 tile_uses(StageSpan code, u32 has_tiles,
    cfn<StageInstructionFields,StageSpan,usize> ensures memory(read) inspect,
    address output, cfn<void,address,usize> include) on cpu
    requires nonzero(inspect) requires nonzero(include);

// Operation bits follow the existing SubgroupOp discriminants. The two
// following bits describe use of Append and non-32-bit subgroup results.
const u32 SUBGROUP_APPEND=8388608;
const u32 SUBGROUP_EXTENDED=16777216;
const u32 SUBGROUP_BUILTINS=7;
const u32 APPEND_OPERATIONS=456; // Elect, Count, PrefixCount, BroadcastFirst.

struct SubgroupFlags {
 u32 basic; u32 vote; u32 arithmetic; u32 ballot;
 u32 shuffle; u32 shuffle_relative; u32 extended_types;
};
extern "C" SubgroupFlags subgroup_flags(u32 used) on cpu;
struct StageSubgroupSource { StageSpan code; address registers; };
struct StageSubgroupHost {
    cfn<StageInstructionFields,StageSpan,usize> ensures memory(read) inspect;
    cfn<BuiltinScalar,address,usize> ensures memory(read) scalar_type;
};
extern "C" u32 subgroup_uses(StageSubgroupSource source, u32 initial, u32 append_only,
    StageSubgroupHost host) on cpu requires nonzero(host.inspect) requires nonzero(host.scalar_type);
extern "C" u32 program_subgroup_uses(StageSpan stages, u32 append_only,
    cfn<StageSubgroupSource,StageSpan,usize> ensures memory(read) stage,
    StageSubgroupHost host) on cpu
    requires nonzero(stage) requires nonzero(host.inspect) requires nonzero(host.scalar_type);

enum CodeQuery : u32 { FloatOnly=0; Atomics=4; Shader=5; Program=7; };
struct CodeRequirements { u32 subgroup; u32 atomic64; u32 remaining_floats; };

extern "C" CodeRequirements code_requirements(Span code, Span registers, RegisterHost host, CodeRequirements initial, CodeQuery query) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.scalar);
extern "C" u32 float_operation_remaining(View operation, u32 requested, RegisterHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.scalar);

// The mask uses the original ScalarCode positions, including for a single requested scalar.
extern "C" u32 float_preserve(Node source,u32 requested,RegisterHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.scalar);

struct RayCode { array<Span,4> parts; };
struct RayResultRange { usize start; usize end; };
struct RayMemory {
    cfn<address,address,usize,usize> resize;
    cfn<void,address,usize> release;
};

const u32 RAY_POSITIONS = 1;
const u32 RAY_OBJECT_TO_WORLD = 2;
const u32 RAY_WORLD_TO_OBJECT = 4;
struct RayQuery { Span fields; usize result; u32 ordinal; u32 used; };
struct RayUsage { Span rows; u32 position_fetch; };

// The returned rows belong to the supplied allocator. The shader caller sorts
// these declarations for lookup and retains them through the last emission.
extern "C" RayUsage shader_ray_usage(RayCode code, Host source, RayMemory memory) on cpu
    requires nonzero(source.inspect)
    requires nonzero(memory.resize) requires nonzero(memory.release);

// 0 stops at the visitor, 1 completes, 2 identifies an invalid result range.
extern "C" u32 visit_ray_results(RayCode code, Span ranges, Host source, RayMemory memory,
    cfn<RayResultRange,Span,usize> ensures memory(read) range_at, address context, cfn<u32,address,usize,usize> visit) on cpu
    requires nonzero(source.inspect)
    requires nonzero(memory.resize) requires nonzero(memory.release) requires nonzero(range_at) requires nonzero(visit);

enum StorageInstruction : u32 { Ordinary = 0; Read = 1; Components = 2; Collective = 3; Publish = 4; Barrier = 5; Preserve = 6; Block = 7; };
struct StorageStep {
    StorageInstruction kind;
    u32 byte;
    usize tile;
    u32 bytes;
    StageSpan first;
    StageSpan second;
};
struct StorageTile { u64 storage; usize owner; u32 start; u32 bytes; StageSpan components; };
struct StoragePart { u32 byte; u32 bytes; };
struct StorageHost {
    address stage;
    cfn<StorageStep,address,StageSpan,usize> ensures memory(read) step;
    cfn<StorageTile,address,usize> ensures memory(read) tile;
    cfn<StoragePart,StageSpan,usize> ensures memory(read) component;
    cfn<StoragePart,address,StageSpan,usize> ensures memory(read) result;
};
struct TileGroup { u64 storage; usize owner; u32 first; u32 end; };
struct StorageLayout {
    address publication_phases;
    address group_storage;
    cfn<address,address,usize> reserve_groups;
};
struct StorageOutput {
    address context;
    cfn<void,address,u64,usize,u32,i64> read;
    StorageLayout layout;
};
struct StorageFacts { u32 preserve; usize group_count; };
extern "C" StorageFacts storage_facts(StageSpan code, StorageHost host, i64 phase, StorageOutput output) on cpu
    requires nonzero(host.step) requires nonzero(host.tile)
    requires nonzero(host.component) requires nonzero(host.result)
    requires nonzero(output.read) requires nonzero(output.layout.reserve_groups);

// Typed consumers lend the selected plan, input iterator and one output storage to this call.
struct ExecutionArgumentLayout { usize datasets; usize relations; usize stages; usize uniforms; u32 bytes; };
struct ExecutionArgumentShape { u32 layout; u32 count; u32 fixed; u32 expected; };
struct ExecutionArgumentInput { usize binding; u32 present; };
enum ExecutionArgumentStatus:u32 {
    Valid=0;DatasetCount=1;Layout=2;FixedCount=3;SameLength=4;Selection=5;Tile=6;
    Compact=7;Sort=8;Scan=9;CustomScan=10;CustomSegmentedReduce=11;SegmentedReduce=12;
    UniformCount=13;UniformType=14;UniformRange=15;
};
struct ExecutionArgumentStage {
    usize domain; usize selection; u32 has_selection;
    ExecutionArgumentStatus operation; usize source; usize flags; usize target; u32 has_prefix;
};
struct ExecutionArgumentUniform { usize components; usize ranges; u32 offset; };
struct ExecutionArgumentField { u32 scalar; u32 offset; u64 bias; };
struct ExecutionArgumentRange { usize component; address intervals; usize count; };
struct ExecutionArgumentInterval { u64 lower; u64 upper; };
struct ExecutionArgumentScalar { u64 bits; u32 scalar; u32 size; };
struct ExecutionArgumentHost {
    cfn<address,address,usize> allocate;
    cfn<ExecutionArgumentShape,address,usize> shape;
    cfn<LengthPair,address,usize> relation;
    cfn<ExecutionArgumentStage,address,usize> stage;
    cfn<ExecutionArgumentInput,address> input;
    cfn<ExecutionArgumentUniform,address,usize> uniform;
    cfn<ExecutionArgumentField,address,usize,usize> field;
    cfn<ExecutionArgumentScalar,address,usize> value;
    cfn<ExecutionArgumentRange,address,usize,usize> range;
    cfn<ExecutionArgumentInterval,address,usize> interval;
};
struct ExecutionArgumentResult { ExecutionArgumentStatus status; usize index; };
extern "C" ExecutionArgumentResult prepare_execution_arguments(ExecutionArgumentLayout layout, usize shapes, usize values,
    address context, ExecutionArgumentHost host) on cpu
    requires nonzero(host.allocate) requires nonzero(host.shape) requires nonzero(host.relation)
    requires nonzero(host.stage) requires nonzero(host.input) requires nonzero(host.uniform)
    requires nonzero(host.field) requires nonzero(host.value) requires nonzero(host.range) requires nonzero(host.interval);
extern "C" void write_execution_scalar(address words, usize offset, ExecutionArgumentScalar value) on cpu;
