module bootstrap.call_arguments_memory;
import bootstrap.borrow_storage;
import codec.ir_dataflow;
import bootstrap.ordered_tree;
import bootstrap.call_arguments_types;

struct RegionBytes { u32 word; u32 offset; u32 size; };
struct KnownSlice { address data; usize count; usize stride; usize access_offset; };
struct RegionLayout { usize stride; usize word_offset; usize offset_offset; usize size_offset; };
struct RegionSlice { address data; usize count; };
enum RegionSeedKind:u32 { Positions=0; Resource=1; External=2; };
u32 impl_seed_memory_regions(PartSlice parts, usize limit, RegionSeedKind kind, u32 materialize, address out_bytes) on cpu;
struct RegionProjectInput {
    PartSlice parts;
    address words;
    u32 parent_size;
    address regions_data;
    usize parent_count;
    RegionLayout region_layout;
};
u32 impl_project_memory_regions(RegionProjectInput input, address output,
    cfn<void,address,usize,RegionBytes> emit) on cpu requires nonzero(emit);
enum RegionWriteKind:u32 { Unrelated=0; Position=1; Resource=2; Selected=3; };
struct RegionWriteFacts { RegionWriteKind kind; u32 word; u32 target; u32 offset; u32 size; };
u8 impl_region_written_bytes(RegionWriteFacts facts, u32 width) on cpu;
enum WritePositionKind:u32 { None=0; Ranges=1; All=2; Pair=3; Indexed=4; };
struct WritePositionView {
    WritePositionKind kind;
    u32 present;
    address first;
    address second;
    usize count;
};
u8 impl_project_address_write_bytes(address position, u32 width, usize position_stride, address context,
    cfn<WritePositionView,address,address> inspect,
    cfn<RegionWriteFacts,address,address,usize> region) on cpu
    requires nonzero(inspect) requires nonzero(region);
enum EffectSourceKind:u32 { End=0; Position=1; External=2; Other=3; };
struct EffectSourceView { EffectSourceKind kind; u32 writable; };
u32 impl_collect_memory_effect_sources(CallAccess request, address context,
    cfn<EffectSourceView,address> next,
    cfn<u32,address,u32,u32,CallAccess,u32> step) on cpu
    requires nonzero(next) requires nonzero(step);
enum MemoryIrRowKind:u32 { Local=0; Data=1; };
enum MemoryIrOutput:u32 { Call=0; Pointer=1; };
struct MemoryIrRow { MemoryIrRowKind kind; CallAccess access; usize base; usize length; };
struct OptionalMemoryAccess { CallAccess access; u32 present; };
OptionalMemoryAccess impl_merge_external_memory_access(OptionalMemoryAccess left, OptionalMemoryAccess right) on cpu;
enum MemoryAliasRoot:u32 { Other=0; Local=1; Data=2; Borrow=3; };
struct MemoryAliasOrigin { MemoryAliasRoot kind; usize base; usize length; address borrow; };
struct MemoryAliasCollector {
    address keys;
    address parent;
    address context;
    cfn<u32,address,MemoryIrRow> needed;
};
struct IrMemorySourceView { EffectSourceKind kind; u32 writable; MemoryAliasOrigin origin; };
struct ClosedMemoryOrigin { MemoryAliasOrigin origin; CallAccess access; };
struct BorrowAliasSource { EffectSourceKind kind; MemoryAliasOrigin origin; address when; };
OptionalMemoryAccess impl_collect_ir_memory_sources(address known, OptionalMemoryAccess external, CallAccess request,
    address context, cfn<IrMemorySourceView,address> next, cfn<u32,address> external_check,
    cfn<u32,address> active, cfn<void,address,MemoryAliasCollector> borrow) on cpu
    requires nonzero(next) requires nonzero(external_check) requires nonzero(active) requires nonzero(borrow);
OptionalMemoryAccess impl_collect_closed_ir_memory(address known, address origins, usize count,
    OptionalMemoryAccess external, OptionalMemoryAccess incoming,
    cfn<void,address,MemoryAliasCollector> borrow) on cpu requires nonzero(borrow);
void impl_collect_memory_borrow_aliases(MemoryAliasCollector collector, address context,
    cfn<BorrowAliasSource,address> next, cfn<u32,address> possible,
    cfn<void,address,MemoryAliasCollector> borrow) on cpu
    requires nonzero(collector.needed) requires nonzero(next) requires nonzero(possible) requires nonzero(borrow);
void impl_project_memory_aliases(MemoryAliasOrigin origin, cfn<void,address,MemoryAliasCollector> borrow,
    address context, cfn<u32,address,MemoryIrRow> needed, address output_records) on cpu
    requires nonzero(borrow) requires nonzero(needed);
struct MemoryIrLocal { usize end; usize length; };
struct MemoryIrRows { address known; usize known_count; address locals_data; usize locals_count; CallAccess external; u32 external_present; };
usize impl_materialize_ir_memory(MemoryIrRows rows, MemoryIrOutput format, address out_rows) on cpu;
enum MemoryIrOwner:u32 { Instruction=0; Argument=1; };
void impl_publish_ir_memory(codec.ir_dataflow::Span code, address context,
    codec.ir_dataflow::Host ir,
    cfn<codec.ir_dataflow::Span,address,address> call,
    cfn<void,address,address,MemoryIrOwner,usize> pointer,
    cfn<codec.ir_dataflow::Span,address,u32> child) on cpu
    requires nonzero(ir.inspect) requires nonzero(call) requires nonzero(pointer) requires nonzero(child);
enum ResourceIdentityKind:u32 { Unknown=0; Data=1; Element=2; Projection=3; };
struct ResourceIdentityView { ResourceIdentityKind kind; address key; address parent; };
u32 impl_same_position_resource(address left, address right, usize sources_stride, usize inputs_stride,
    cfn<ResourceIdentityView,address> ensures memory(read) inspect,
    cfn<u32,ResourceIdentityKind,address,address> ensures memory(read) equal) on cpu
    requires nonzero(sources_stride) requires nonzero(inputs_stride)
    requires nonzero(inspect) requires nonzero(equal);
struct ConflictStep { KnownSlice held; u32 present; };
u32 impl_memory_access_conflicts(BorrowEdgeGroup accessed, address path, CallAccess access, RegionLayout region_layout,
    address context, cfn<u32,address> possible,
    cfn<ConflictStep,address,address,address> select, cfn<u32,address,usize> descendant,
    cfn<RegionSlice,address> regions, cfn<u8,address,usize> region_bytes) on cpu
    requires nonzero(accessed.stride) requires nonzero(possible) requires nonzero(select)
    requires nonzero(descendant) requires nonzero(regions) requires nonzero(region_bytes);
void impl_push_memory_effect_record(address records, usize width, address record) on cpu
    requires nonzero(width);
void impl_append_memory_effect_records(address records, address source, usize width) on cpu
    requires nonzero(width);
void impl_drop_memory_effect_records(address records, cfn<void,address,usize> release) on cpu
    requires nonzero(release);
struct MemoryEffectCoverage {
    KnownSlice known;
    u32 width;
    CallAccess request;
    CallAccess external;
    u32 external_present;
    u32 outside_element;
};
u8 impl_memory_effect_bytes(MemoryEffectCoverage effect, address context,
    cfn<u8,address,usize,u32> project) on cpu requires nonzero(project);
struct WrittenValueFacts {
    KnownSlice known;
    RegionLayout region_layout;
    u64 mask;
    u64 bias;
    u32 width;
    u32 integer;
    CallAccess external;
};
struct WrittenValueSource { RegionSlice regions; u32 proof; u8 bytes; };
struct WrittenValueBits { u64 changed; u64 kept; u64 ordered; u32 exact; u32 partial_integer; };
u32 impl_written_memory_value(WrittenValueFacts facts, address context,
    cfn<WrittenValueSource,address,usize> project,
    cfn<u32,address,usize,u8,u32> region_check,
    cfn<void,address,WrittenValueBits> merge) on cpu
    requires nonzero(project) requires nonzero(region_check) requires nonzero(merge);
