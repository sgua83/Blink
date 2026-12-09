module codec.type_layout;
import codec.scalar_ranges;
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
enum Child:u32 { Variant=0; Array=1; Field=2; View=3; };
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

enum IndexedKind:u32 { None=0; Array=1; Vector=2; };
struct IndexedType { address element; u32 count; IndexedKind kind; };
extern "C" IndexedType indexed_type(address value,NumericHost host) on cpu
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
struct ScalarFieldLayout { u32 size; u32 scalar; u32 offset; usize count; };
struct PathHost {
    FieldHost fields;
    cfn<PathEntry,address,Child,usize> ensures memory(read) entry;
    cfn<u32,address,u32> ensures memory(read) tag;
    cfn<ScalarFieldLayout,address> ensures memory(read) scalar_layout;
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
struct ValueLayoutSink {
    cfn<void,address,Text,u32,u32> begin;
    cfn<void,address,BuiltinScalar,u32> scalar;
    cfn<address,address,Text,u32> field;
    cfn<void,address> finish;
};
extern "C" u32 intrinsic_value(BuiltinLayout layout, BuiltinScalar scalar, usize rows, usize columns,
    address value, ValueLayoutSink sink) on cpu
    requires nonzero(sink.begin) requires nonzero(sink.scalar) requires nonzero(sink.field)
    requires nonzero(sink.finish);

extern "C" address field_layout_at(address value, u32 offset, address expected, PathHost host,
    cfn<u32,address,address> ensures memory(read) equal) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.entry) requires nonzero(equal);

struct LengthQuery { Span buffers; Span relations; usize left; usize right; };
extern "C" u32 same_length(LengthQuery query, Host source) on cpu
    requires nonzero(source.inspect);

struct DeviceSlotNeeds { bool intermediate; bool prefix; bool selection; bool in_place_scan; };
struct ExecutionBuffers { usize indirect; usize auxiliary; };
bool sorting_operation(View operation) on cpu;
void record_device_slots(inout DeviceSlotNeeds needs, View stage, View operation) on cpu;
ExecutionBuffers finish_device_slots(DeviceSlotNeeds needs, usize buffers) on cpu;

extern "C" ExecutionBuffers device_slots(Span stages, usize buffers, Host host) on cpu
    requires nonzero(host.inspect);
extern "C" u32 program_sorting(Span stages, Host host) on cpu requires nonzero(host.inspect);

extern "C" u64 tile_scratch_bytes(u32 width, Span code, Span registers, Host host) on cpu
    requires nonzero(host.inspect);
extern "C" u32 tile_uses(Span code, u32 has_tiles, Host host,
    address output, cfn<void,address,usize> include) on cpu
    requires nonzero(host.inspect) requires nonzero(include);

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
extern "C" u32 subgroup_uses(Node source, u32 append_only, Host host) on cpu
    requires nonzero(host.inspect);
extern "C" u32 program_subgroup_uses(Span stages, u32 append_only, Host host) on cpu
    requires nonzero(host.inspect);

enum CodeQuery : u32 { FloatOnly=0; Atomics=4; Shader=5; Program=7; };
struct CodeRequirements { u32 subgroup; u32 atomic64; u32 remaining_floats; };

extern "C" CodeRequirements code_requirements(Span code, Span registers, Host host, CodeRequirements initial, CodeQuery query) on cpu
    requires nonzero(host.inspect);
extern "C" u32 float_operation_remaining(View operation, u32 requested, Host host) on cpu
    requires nonzero(host.inspect);

// The mask uses the original ScalarCode positions, including for a single requested scalar.
extern "C" u32 float_preserve(Node source,u32 requested,Host host) on cpu
 requires nonzero(host.inspect);

struct RayCode { array<Span,4> parts; };
struct RayResultRange { usize start; usize end; };

const u32 RAY_POSITIONS = 1;
const u32 RAY_OBJECT_TO_WORLD = 2;
const u32 RAY_WORLD_TO_OBJECT = 4;
struct RayQuery { Span fields; usize result; u32 ordinal; u32 used; };
struct RayUsage { Span rows; u32 position_fetch; };

// The returned rows belong to the process heap and are released via release_ray_queries.
extern "C" RayUsage shader_ray_usage(RayCode code, Host source) on cpu
    requires nonzero(source.inspect);

// 0 stops at the visitor, 1 completes, 2 identifies an invalid result range.
extern "C" u32 visit_ray_results(RayCode code, Span ranges, Host source,
    cfn<RayResultRange,Span,usize> ensures memory(read) range_at, address context, cfn<u32,address,usize,usize> visit) on cpu
    requires nonzero(source.inspect)
    requires nonzero(range_at) requires nonzero(visit);

struct StorageHost {
    Span tiles;
    Span registers;
    Host fields;
};
struct TileGroup { u64 storage; usize owner; u32 first; u32 end; };
struct StorageOutput {
    address context;
    cfn<void,address,u64,usize,u32,i64> read;
    address publication_phases;
};
struct StorageFacts { u32 preserve; address groups; usize group_count; };
extern "C" StorageFacts storage_facts(Span code, StorageHost host, i64 phase, StorageOutput output) on cpu
    requires nonzero(host.fields.inspect) requires nonzero(output.read);
extern "C" void release_tile_groups(address groups) on cpu;

// Typed consumers lend the selected plan, input iterator and one output storage to this call.
struct ExecutionArgumentLayout { Span buffers; Span relations; Span uniforms; usize stages; u32 bytes; };
struct ExecutionArgumentShape { address ty; u32 count; u32 byte_offset; u32 projected; };
struct ExecutionArgumentInput { usize binding; u32 present; };
enum ExecutionArgumentStatus:u32 {
    Valid=0;DatasetCount=1;Layout=2;FixedCount=3;SameLength=4;Selection=5;Tile=6;
    Compact=7;Sort=8;Scan=9;CustomScan=10;CustomSegmentedReduce=11;SegmentedReduce=12;
    UniformCount=13;UniformType=14;UniformRange=15;
};
struct ExecutionArgumentStage { usize domain; usize selection; u32 has_selection; u32 has_prefix; Node operation; };
struct ExecutionArgumentRange { usize component; Span intervals; };
struct ExecutionArgumentInterval { u64 lower; u64 upper; };
struct ExecutionArgumentScalar { u64 bits; u32 scalar; u32 size; };
struct PackedValueField { u32 scalar; u32 offset; };
struct PackedValueLayout {
    address fields; usize count; cfn<PackedValueField,address,usize> ensures memory(read) field;
};
extern "C" ExecutionArgumentScalar read_execution_value(address value) on cpu;
extern "C" address store_dataset_scalar(address layout,address data,u32 count,u32 stride,u32 record,
    Text name,address input,PathHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.part)
    requires nonzero(host.entry) requires nonzero(host.tag) requires nonzero(host.scalar_layout);
extern "C" void encode_packed_uniform(address data, PackedValueLayout layout, address output) on cpu
    requires nonzero(layout.field);
extern "C" void copy_record_fields(address source, address target, usize records,
    usize source_stride, usize target_stride,
    PackedValueLayout layout) on cpu requires nonzero(layout.field);
struct ExecutionArgumentHost {
    Host source;
    PathHost fields;
    cfn<u32,address,address> ensures memory(read) equal;
    cfn<address,address,usize> allocate;
    cfn<ExecutionArgumentShape,address> shape;
    cfn<ExecutionArgumentStage,address,usize> stage;
    cfn<ExecutionArgumentInput,address> input;
    cfn<ExecutionArgumentRange,address> ensures memory(read) range;
    cfn<ExecutionArgumentInterval,address> ensures memory(read) interval;
};
struct ExecutionArgumentResult { ExecutionArgumentStatus status; usize index; };
extern "C" ExecutionArgumentResult prepare_execution_arguments(ExecutionArgumentLayout layout, usize shapes, Span values,
    address context, ExecutionArgumentHost host) on cpu
    requires nonzero(host.source.inspect) requires nonzero(host.fields.fields.types.inspect)
    requires nonzero(host.fields.entry) requires nonzero(host.equal) requires nonzero(host.allocate)
    requires nonzero(host.shape) requires nonzero(host.stage) requires nonzero(host.input)
    requires nonzero(host.range) requires nonzero(host.interval);
extern "C" void write_execution_scalar(address words, usize offset, ExecutionArgumentScalar value) on cpu;

// The existing typed layout and actual storage are borrowed through this synchronous operation.
struct ViewEdge { usize word; usize source; };
struct ViewEdges { address data; usize count; };
struct ViewWords { address data; usize count; };
struct ViewHeader { u32 low; u32 high; u32 count; u32 stride; u32 region; u32 offset; };
struct ViewRecords {
    address context; address layout; address data; usize words; usize stride; u32 contains;
    PathHost paths;
    cfn<address,address,usize,usize,address,cfn<void,address,u32>> walk;
};
struct ViewBindingError { address native; address source; };
struct ViewSource { address element; usize identity; address error; };
struct ViewBindingHost {
    address context;
    cfn<usize,address,usize> ensures memory(read) record;
    cfn<Text,address,usize> ensures memory(read) name;
    cfn<ViewSource,address,usize> source;
    cfn<u32,address,address> ensures memory(read) compatible;
    cfn<void,address,address,usize> publish;
};
extern "C" ViewBindingError bind_dataset_views(ViewRecords records, usize declared, ViewEdges edges, ViewBindingHost host) on cpu
    requires nonzero(records.walk) requires nonzero(host.record) requires nonzero(host.name)
    requires nonzero(host.source) requires nonzero(host.compatible) requires nonzero(host.publish)
    requires nonzero(records.paths.fields.types.inspect) requires nonzero(records.paths.fields.types.child)
    requires nonzero(records.paths.fields.part) requires nonzero(records.paths.entry) requires nonzero(records.paths.tag);
extern "C" address require_unbound_dataset_views(ViewRecords records) on cpu requires nonzero(records.walk);
extern "C" usize dataset_view_source(ViewRecords records, u32 count, u32 record, Text name, ViewEdges edges) on cpu
    requires nonzero(records.paths.fields.types.inspect) requires nonzero(records.paths.fields.part)
    requires nonzero(records.paths.entry) requires nonzero(records.paths.tag);
extern "C" u32 encode_dataset_views(ViewEdges edges, usize base, ViewWords words, address context,
    cfn<ViewHeader,address,usize> header) on cpu requires nonzero(header);

struct FrameBinding { u32 handle; u32 offset; };
struct FrameBindingIndex {
    address bindings;
    address order;
    address slots;
    usize count;
};
struct FrameBindingParameter { u32 bytes; u32 access; };
struct FrameBindingHost {
    address context;
    cfn<FrameBindingParameter,address,usize> ensures memory(read) parameter;
    cfn<address,address,usize> allocate_slots;
};
struct FrameBindingPlan { usize owners; u32 valid; };
struct FrameBindingRange { usize first; usize end; };

// These indices borrow the Frame's actual bindings. Compact slots are only
// allocated when multiple arguments use one physical root.
extern "C" FrameBindingPlan plan_frame_bindings(FrameBindingIndex input, FrameBindingHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.allocate_slots);
extern "C" usize frame_binding_owner(FrameBindingIndex input, usize start, usize slot) on cpu;
extern "C" usize frame_binding_lower(FrameBindingIndex input, usize handle) on cpu;
extern "C" FrameBindingRange frame_projected_fields(FrameBindingIndex input, usize start) on cpu;

struct StageWriteHost {
    address context;
    cfn<void,address,usize,address,cfn<u32,address,u32,u32>> visit;
};
extern "C" bool stage_write_overlaps(usize argument, u32 binding_offset, u32 start, u32 bytes, StageWriteHost host)
    on cpu requires nonzero(host.visit);
extern "C" bool frame_stage_write_overlaps(FrameBindingIndex input, usize handle, u32 start, u32 bytes, StageWriteHost host)
    on cpu requires nonzero(host.visit);

struct DomainSlot { usize slot; usize original; u32 offset; };
struct DomainIdentity { usize key; u32 present; };
struct DomainPrefix {
    usize domain; usize count_binding; u32 start; u32 bytes; u32 word; u32 present;
};
struct DomainRangeFact {
    usize binding;
    address intervals;
    usize count;
    u64 mask;
    u64 value;
    u64 order_bias;
    u32 offset;
    u32 scalar;
    u32 present;
};
struct DomainElementRequirement { DomainRangeFact fact; usize target; u32 index; };
struct DomainAdmissionHost {
    address context;
    cfn<DomainSlot,address,usize> slot;
    cfn<DomainIdentity,address,usize,u32> identity;
    cfn<u32,address,usize> elements;
    cfn<DomainPrefix,address,usize> prefix;
    cfn<DomainPrefix,address,usize> known_prefix;
    cfn<DomainElementRequirement,address,usize> element;
    cfn<DomainRangeFact,address,usize> known_element;
    cfn<BitRange,address,usize> interval;
};
struct DomainAdmission { usize index; u32 status; };
extern "C" DomainAdmission require_domain_facts(usize prefixes, usize elements, usize known, DomainAdmissionHost host) on cpu
    requires nonzero(host.slot) requires nonzero(host.identity) requires nonzero(host.elements)
    requires nonzero(host.prefix) requires nonzero(host.known_prefix) requires nonzero(host.element)
    requires nonzero(host.known_element) requires nonzero(host.interval);

struct DomainOutputLocation { usize binding; u32 offset; };
struct DomainOutputKey { usize binding; u32 offset; u32 scalar; u32 present; };
struct DomainElementPublication {
    usize source;
    usize merge_at;
    usize binding;
    u64 upper;
    u32 offset;
    u32 interval;
};
struct DomainPublicationHost {
    address context;
    cfn<DomainPrefix,address,usize> prefix;
    cfn<DomainElementRequirement,address,usize> element;
    cfn<DomainOutputLocation,address,usize> location;
    cfn<u32,address,usize> count;
    cfn<usize,address> known_count;
    cfn<DomainOutputKey,address,usize> known;
    cfn<void,address,DomainPrefix> add_prefix;
    cfn<void,address,DomainElementPublication> put_element;
};
extern "C" usize find_domain_output(DomainOutputKey key, usize count, address context,
    cfn<DomainOutputKey,address,usize> known) on cpu requires nonzero(known);
extern "C" void publish_domain_facts(usize prefixes, usize elements, DomainPublicationHost host) on cpu
    requires nonzero(host.prefix) requires nonzero(host.element) requires nonzero(host.location)
    requires nonzero(host.count) requires nonzero(host.known_count) requires nonzero(host.known)
    requires nonzero(host.add_prefix) requires nonzero(host.put_element);

struct DomainCompletionRanges { address intervals; usize count; address limits; usize limit_count; };
extern "C" void bound_domain_completion(DomainCompletionRanges input, address output,
    cfn<void,address,BitRange> push) on cpu requires nonzero(push);

struct DomainAliasTable { address data; usize count; };
extern "C" usize domain_alias_capacity(usize count) on cpu;
extern "C" usize record_domain_alias(DomainAliasTable table, usize identity, usize source) on cpu;
extern "C" usize resolve_domain_alias(DomainAliasTable table, usize identity, usize missing) on cpu;

struct DomainRemapSpan { address data; usize count; };
struct DomainRemapGroups {
    address data; usize count;
    cfn<DomainRemapSpan,address,usize> group;
};
extern "C" bool count_domain_destinations(DomainRemapGroups groups, DomainRemapSpan counts) on cpu requires nonzero(groups.group);
extern "C" bool transfer_domain_destinations(DomainRemapGroups groups, address counts, address output,
    cfn<u32,address,usize,usize,u32> deliver) on cpu requires nonzero(groups.group) requires nonzero(deliver);

struct DomainDestination { usize part; usize slot; };
struct DomainRoutingRelation { usize domain; usize count_binding; u32 prefix; };
struct DomainRoutingHost {
    address context;
    cfn<DomainRoutingRelation,address,usize> relation;
    cfn<DomainRemapSpan,address,usize> destinations;
    cfn<void,address,usize,DomainDestination,DomainDestination> prefix;
    cfn<void,address,usize,DomainDestination,u32> element;
};
extern "C" void route_domain_relations(usize count, DomainRoutingHost host) on cpu
    requires nonzero(host.relation) requires nonzero(host.destinations)
    requires nonzero(host.prefix) requires nonzero(host.element);

struct FrameInputField { usize binding; u32 start; u32 bytes; };
struct FrameInputRange { DomainRangeFact fact; u32 width; };
struct FrameInputHost {
    address context;
    cfn<usize,address,usize> source;
    cfn<DomainRemapSpan,address,usize> fields;
    cfn<DomainPrefix,address,usize> prefix;
    cfn<FrameInputRange,address,usize> range;
    cfn<BitRange,address,usize> interval;
    cfn<address,address,usize,u32> allocate;
    cfn<void,address,DomainPrefix> add_prefix;
    cfn<void,address,usize,DomainOutputLocation> add_range;
};
extern "C" void project_frame_input_facts(usize count, StageWriteHost writes, FrameInputHost host) on cpu
    requires nonzero(writes.visit) requires nonzero(host.source) requires nonzero(host.fields)
    requires nonzero(host.prefix) requires nonzero(host.range) requires nonzero(host.interval)
    requires nonzero(host.allocate) requires nonzero(host.add_prefix) requires nonzero(host.add_range);

struct DomainOrderHost {
    address context;
    cfn<DomainPrefix,address,usize> prefix;
    cfn<DomainRangeFact,address,usize> range;
    cfn<BitRange,address,usize> interval;
    cfn<address,address,usize> allocate;
    cfn<void,address,usize,usize> exchange;
    cfn<void,address,usize> truncate;
};
extern "C" void order_domain_relations(usize count, u32 unique, DomainOrderHost host) on cpu
    requires nonzero(host.prefix) requires nonzero(host.range) requires nonzero(host.interval)
    requires nonzero(host.allocate) requires nonzero(host.exchange) requires nonzero(host.truncate);

struct TaskRelationTarget { usize binding; u32 present; };
struct TaskRelationEdit { usize index; usize domain; usize count_binding; u32 complete; };
struct TaskRelationHost {
    address context;
    cfn<DomainRoutingRelation,address,usize> relation;
    cfn<TaskRelationTarget,address,usize> lookup;
    cfn<u32,address,TaskRelationEdit> emit;
};
extern "C" usize route_task_relations(usize count, u32 transfer, TaskRelationHost host) on cpu
    requires nonzero(host.relation) requires nonzero(host.lookup) requires nonzero(host.emit);

struct TaskPayloadShape { u32 size; u32 tag_bytes; };
struct TaskPayloadStorage { address element; address data; u32 stride; u32 count; u32 owned; };
enum TaskPayloadStatus:u32 { Complete=0; InvalidTag=1; OwnedStorage=2; CpuStorage=3; CrossBorrow=4; };
struct TaskPayloadHost {
    PathHost paths;
    cfn<TaskPayloadShape,address> ensures memory(read) shape;
    address context;
    cfn<u32,address,address,u32> consumed;
    cfn<TaskPayloadStorage,address,usize> dataset;
    Text borrowed_field;
    address selection;
    u32 shared;
};
extern "C" TaskPayloadStatus select_task_payload(address value, address data, TaskPayloadHost host) on cpu
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.fields.types.child)
    requires nonzero(host.paths.entry) requires nonzero(host.shape)
    requires nonzero(host.consumed) requires nonzero(host.dataset);

struct TaskPacketCell { u32 offset; u32 size; u32 pointer; };
struct TaskPacketHost {
    PathHost paths;
    cfn<TaskPacketCell,address,usize> ensures memory(read) cell;
};

struct LinkedTaskType { address value; Text name; usize fields; };
struct LinkedTaskTypes {
    cfn<LinkedTaskType,address,usize> inspect;
    cfn<Text,address,usize> field;
    cfn<void,address,usize,usize,usize,Text> replace;
};
extern "C" void relocate_task_positions(address types,usize count,usize base,Text prefix,LinkedTaskTypes host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.field) requires nonzero(host.replace);

struct TaskResultPosition { address layout; address data; };
struct TaskResultPositions { address rows; usize count; usize capacity; };
enum TaskResultAction:u32 { Gather=0; Borrowed=1; Consume=2; };
struct TaskResultPacket {
    address layout; address types; Text input; Text flags;
    Text position_prefix; Text dataset_prefix; usize flag_stride;
};
struct TaskResultLayout {
    TaskPacketHost packet;
    cfn<address,address,usize> ensures memory(read) type_at;
    cfn<address,address,usize> ensures memory(read) argument;
};
struct TaskResultSink {
    address context;
    cfn<u32,address,TaskResultPosition,TaskResultAction> visit;
};
struct TaskResultStorage {
    cfn<u32,address,usize> check;
    cfn<address,address,usize> writable_base;
};
extern "C" u32 capture_task_results(TaskResultPacket packet, address result, u32 success,
    address nested, usize nested_count, TaskResultLayout host, TaskResultSink sink, TaskResultStorage storage) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.fields.part) requires nonzero(host.packet.paths.entry)
    requires nonzero(host.packet.cell) requires nonzero(host.type_at) requires nonzero(host.argument)
    requires nonzero(sink.visit) requires nonzero(storage.check) requires nonzero(storage.writable_base);
extern "C" u32 record_task_results(TaskResultPacket packet, TaskResultLayout host, address positions) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.fields.part) requires nonzero(host.packet.paths.entry)
    requires nonzero(host.packet.cell) requires nonzero(host.type_at);
extern "C" void merge_task_result_positions(address parent, address nested) on cpu;
extern "C" void release_task_result_positions(address positions) on cpu;
extern "C" u32 matches_task_completion(address layout, address output, address completion, PathHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.entry);

enum TaskInputAction:u32 { Owned=0; Shared=1; Consumed=2; };
struct TaskInputValues {
    address context;
    cfn<u32,address,TaskResultPosition,TaskInputAction> visit;
};
struct TaskInputStorage {
    cfn<u32,address,usize,u32> lend;
    cfn<address,address,usize,u32> row_base;
    cfn<u32,address> install;
};
extern "C" u32 bind_task_inputs(TaskResultPacket packet, Text read_prefix, TaskResultLayout host,
    TaskInputValues values, TaskInputStorage storage) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.entry) requires nonzero(host.packet.cell)
    requires nonzero(host.type_at) requires nonzero(host.argument)
    requires nonzero(values.visit) requires nonzero(storage.lend)
    requires nonzero(storage.row_base) requires nonzero(storage.install);
extern "C" u32 retire_task_inputs(TaskResultPacket packet, TaskResultLayout host, TaskInputValues values) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.entry) requires nonzero(host.packet.cell)
    requires nonzero(host.type_at) requires nonzero(values.visit);
extern "C" void consume_task_result_positions(address positions, TaskInputValues values) on cpu
    requires nonzero(values.visit);

struct TaskSelection {
    address members; usize capacity; usize span; usize selected;
    address words; usize words_count; usize words_capacity;
};
extern "C" u32 select_task_slot(address selection, usize slot, u32 writable) on cpu;
extern "C" u32 selected_task_slot(address selection, usize slot) on cpu;
struct TaskBorrowHost {
    address context;
    cfn<u32,address,usize> reserve;
    cfn<void,address,usize,u32> install;
    cfn<void,address,address> relations;
};
extern "C" void install_task_borrows(address selection, TaskBorrowHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.install) requires nonzero(host.relations);
extern "C" void release_task_selection(address selection) on cpu;
struct TaskSlotPlan { address rows; usize count; usize additional; usize rejected; };
extern "C" TaskSlotPlan plan_task_slots(address selection, usize existing, address context,
    cfn<u32,address,usize> occupied) on cpu requires nonzero(occupied);
extern "C" TaskRelationTarget task_slot_destination(address plan, usize source) on cpu;
extern "C" void release_task_slot_plan(address plan) on cpu;
struct TaskMoveHost {
    address context;
    cfn<address,address,usize,usize> location;
    cfn<void,address,usize,usize> move_slot;
};
extern "C" void apply_task_slots(address selection, address plan, TaskMoveHost host) on cpu
    requires nonzero(host.location) requires nonzero(host.move_slot);

struct TaskOutcome {
    TaskSelection selected;
    address status;
    u32 transferable;
};
struct TaskOutcomeExecution {
    address context;
    cfn<address,address> invoke;
    cfn<address,address,address,address> collect;
    cfn<void,address> finish_device;
    cfn<address,address,address,address> abandon;
};
struct TaskOutcomeTransfer {
    address context;
    cfn<address,address,address,address> transfer;
    cfn<address,address,address,address> abandon;
};
extern "C" void execute_task_outcome(address outcome,TaskOutcomeExecution host) on cpu
    requires nonzero(host.invoke) requires nonzero(host.collect)
    requires nonzero(host.finish_device) requires nonzero(host.abandon);
extern "C" address transfer_task_outcome(address outcome,TaskOutcomeTransfer host) on cpu
    requires nonzero(host.transfer) requires nonzero(host.abandon);

struct TaskCompletionWords { u32 state; u32 extent; u32 payload; u32 success; u32 failed; };
struct TaskCompletionLayout {
    PathHost paths;
    cfn<TaskPayloadShape,address> ensures memory(read) shape;
};
struct TaskBuffers {
    address allocation;
    address input; usize input_bytes;
    address output; usize output_bytes;
    u32 nested;
};
extern "C" TaskBuffers create_task_buffers(address input_layout, address output_layout, address source,
    PackedValueLayout fields, TaskCompletionWords words, TaskCompletionLayout host) on cpu
    requires nonzero(fields.field) requires nonzero(host.paths.fields.types.inspect)
    requires nonzero(host.paths.entry) requires nonzero(host.shape);
extern "C" void release_task_buffers(address allocation) on cpu;
extern "C" void clear_task_storage(address output, usize bytes) on cpu;
extern "C" void publish_task_start(address layout, address output, u32 success, u64 value, PathHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.entry);
extern "C" void publish_task_completion(address output, address result, usize count,
    address error, TaskCompletionWords words) on cpu;

enum TextureMipStatus:u32 { Valid=0; EmptyExtent=1; Overflow=2; Extent=3; TooMany=4; };
struct TextureMipResult { u64 bytes; TextureMipStatus status; };
struct TextureMipLayout { u64 levels; MipExtent next; };

extern "C" address texture_mip_failure(TextureMipStatus status,u32 dimensions) on cpu;
extern "C" TextureMipResult texture_mip_accept(inout TextureMipLayout layout, MipExtent extent, u64 stride) on cpu;
