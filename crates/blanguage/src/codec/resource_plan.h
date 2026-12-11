module codec.resource_plan;
import codec.value_wire;

struct ResourceProgramLayoutFields {
 address write_regions;
 address name;
 address target;
 address buffers;
 address accelerations;
 address textures;
 address uniforms;
 address uniform_bytes;
 address prefix_requirements;
 address prefix_guarantees;
 address element_requirements;
 address element_guarantees;
 address length_requirements;
 address requirements;
};

struct ResourceProgramLayoutWriter {
 cfn<void,address,address> write_regions;
 cfn<void,address,address> name;
 cfn<void,address,address> target;
 cfn<void,address,address> buffers;
 cfn<void,address,address> accelerations;
 cfn<void,address,address> textures;
 cfn<void,address,address> uniforms;
 cfn<void,address,address> uniform_bytes;
 cfn<void,address,address> prefix_requirements;
 cfn<void,address,address> prefix_guarantees;
 cfn<void,address,address> element_requirements;
 cfn<void,address,address> element_guarantees;
 cfn<void,address,address> length_requirements;
 cfn<void,address,address> requirements;
};

struct ResourceProgramLayoutReader {
 cfn<ReadStatus,address,address> write_regions;
 cfn<ReadStatus,address,address> name;
 cfn<ReadStatus,address,address> target;
 cfn<ReadStatus,address,address> buffers;
 cfn<ReadStatus,address,address> accelerations;
 cfn<ReadStatus,address,address> textures;
 cfn<ReadStatus,address,address> uniforms;
 cfn<ReadStatus,address,address> uniform_bytes;
 cfn<ReadStatus,address,address> prefix_requirements;
 cfn<ReadStatus,address,address> prefix_guarantees;
 cfn<ReadStatus,address,address> element_requirements;
 cfn<ReadStatus,address,address> element_guarantees;
 cfn<ReadStatus,address,address> length_requirements;
 cfn<ReadStatus,address,address> requirements;
};

struct ResourceExecutionStageFields {
 address domain;
 address prefix;
 address selection;
 address operation;
 address reads;
 address writes;
 address write_regions;
 address prefix_guarantees;
 address element_guarantees;
 address inputs;
 address tile_scope;
 address width;
 address shared_bytes;
};

struct ResourceExecutionStageWriter {
 cfn<void,address,address> domain;
 cfn<void,address,address> prefix;
 cfn<void,address,address> selection;
 cfn<void,address,address> operation;
 cfn<void,address,address> reads;
 cfn<void,address,address> writes;
 cfn<void,address,address> write_regions;
 cfn<void,address,address> prefix_guarantees;
 cfn<void,address,address> element_guarantees;
 cfn<void,address,address> inputs;
 cfn<void,address,address> tile_scope;
 cfn<void,address,address> width;
 cfn<void,address,address> shared_bytes;
};

struct ResourceExecutionStageReader {
 cfn<ReadStatus,address,address> domain;
 cfn<ReadStatus,address,address> prefix;
 cfn<ReadStatus,address,address> selection;
 cfn<ReadStatus,address,address> operation;
 cfn<ReadStatus,address,address> reads;
 cfn<ReadStatus,address,address> writes;
 cfn<ReadStatus,address,address> write_regions;
 cfn<ReadStatus,address,address> prefix_guarantees;
 cfn<ReadStatus,address,address> element_guarantees;
 cfn<ReadStatus,address,address> inputs;
 cfn<ReadStatus,address,address> tile_scope;
 cfn<ReadStatus,address,address> width;
 cfn<ReadStatus,address,address> shared_bytes;
};

struct ResourceExecutionPlanFields {
 address interface;
 address stages;
 address indirect_buffer;
 address auxiliary_buffers;
 address native_frame;
};

struct ResourceExecutionPlanWriter {
 cfn<void,address,address> interface;
 cfn<void,address,address> stages;
 cfn<void,address,address> indirect_buffer;
 cfn<void,address,address> auxiliary_buffers;
 cfn<void,address,address> native_frame;
};

struct ResourceExecutionPlanReader {
 cfn<ReadStatus,address,address> interface;
 cfn<ReadStatus,address,address> stages;
 cfn<ReadStatus,address,address> indirect_buffer;
 cfn<ReadStatus,address,address> auxiliary_buffers;
 cfn<ReadStatus,address,address> native_frame;
};

struct PlanCountField { usize binding; u32 word; };

enum ExecutionOperationTag:u32 {
    Map=0; Reduce=1; CustomReduce=2; CustomScan=3; CustomSegmentedReduce=4;
    SegmentedReduce=5; ScanExclusive=6; Compact=7; StableSort=8;
};

struct PlanOperationOffsets {
    usize payload;
    usize reduce_ty;
    usize reduce_op;
    usize segmented_head;
    usize segmented_count;
    usize scan_ty;
    usize scan_op;
    usize scan_head;
    usize sort_keys;
    usize sort_target;
    usize layout_ty;
    usize custom_scan_head;
    usize custom_segmented_head;
    usize custom_segmented_count;
};

struct PlanSourceOffsets {
    usize payload;
    usize custom_ty;
    usize custom_scan_head;
    usize custom_segmented_head;
    usize custom_segmented_count;
};

struct ResourceOperationWriter {
    cfn<void,address,address> ty;
    cfn<void,address,address> sort_keys;
    cfn<void,address,address> optional_word;
};

struct ResourceOperationReader {
    cfn<ReadStatus,address,address> ty;
    cfn<ReadStatus,address,address> sort_keys;
    cfn<ReadStatus,address,address> optional_word;
    cfn<void,address> drop_ty;
    cfn<void,address> drop_sort_keys;
};

struct ExecutionOperationCopies {
    cfn<void,address,address> ty;
    cfn<void,address,address> sort_keys;
    cfn<void,address,address> optional_word;
};

extern "C" void resource_write_program_layout(address output,ResourceProgramLayoutFields fields,ResourceProgramLayoutWriter host) on cpu requires nonzero(host.write_regions) requires nonzero(host.name) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.accelerations) requires nonzero(host.textures) requires nonzero(host.uniforms) requires nonzero(host.uniform_bytes) requires nonzero(host.prefix_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.element_requirements) requires nonzero(host.element_guarantees) requires nonzero(host.length_requirements) requires nonzero(host.requirements);

extern "C" ReadStatus resource_read_program_layout(address context,ResourceProgramLayoutFields fields,ResourceProgramLayoutReader host) on cpu requires nonzero(host.write_regions) requires nonzero(host.name) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.accelerations) requires nonzero(host.textures) requires nonzero(host.uniforms) requires nonzero(host.uniform_bytes) requires nonzero(host.prefix_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.element_requirements) requires nonzero(host.element_guarantees) requires nonzero(host.length_requirements) requires nonzero(host.requirements);

extern "C" void resource_write_selection(read PlanCountField value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus resource_read_selection(Bytes input,inout u64 position,inout PlanCountField output) on cpu;

extern "C" void resource_write_execution_stage(address output,ResourceExecutionStageFields fields,ResourceExecutionStageWriter host) on cpu requires nonzero(host.domain) requires nonzero(host.prefix) requires nonzero(host.selection) requires nonzero(host.operation) requires nonzero(host.reads) requires nonzero(host.writes) requires nonzero(host.write_regions) requires nonzero(host.prefix_guarantees) requires nonzero(host.element_guarantees) requires nonzero(host.inputs) requires nonzero(host.tile_scope) requires nonzero(host.width) requires nonzero(host.shared_bytes);

extern "C" ReadStatus resource_read_execution_stage(address context,ResourceExecutionStageFields fields,ResourceExecutionStageReader host) on cpu requires nonzero(host.domain) requires nonzero(host.prefix) requires nonzero(host.selection) requires nonzero(host.operation) requires nonzero(host.reads) requires nonzero(host.writes) requires nonzero(host.write_regions) requires nonzero(host.prefix_guarantees) requires nonzero(host.element_guarantees) requires nonzero(host.inputs) requires nonzero(host.tile_scope) requires nonzero(host.width) requires nonzero(host.shared_bytes);

extern "C" void resource_write_execution_plan(address output,ResourceExecutionPlanFields fields,ResourceExecutionPlanWriter host) on cpu requires nonzero(host.interface) requires nonzero(host.stages) requires nonzero(host.indirect_buffer) requires nonzero(host.auxiliary_buffers) requires nonzero(host.native_frame);

extern "C" ReadStatus resource_read_execution_plan(address context,ResourceExecutionPlanFields fields,ResourceExecutionPlanReader host) on cpu requires nonzero(host.interface) requires nonzero(host.stages) requires nonzero(host.indirect_buffer) requires nonzero(host.auxiliary_buffers) requires nonzero(host.native_frame);

extern "C" void resource_write_plan_tag(address output,u32 tag,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus resource_read_sort_order(Bytes input,inout u64 position,address output) on cpu;

extern "C" void resource_write_operation(address source,read PlanOperationOffsets offsets,address output,
    ResourceOperationWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(append)
    requires nonzero(host.ty) requires nonzero(host.sort_keys) requires nonzero(host.optional_word);
extern "C" ReadStatus resource_read_operation(Bytes input,inout u64 position,address context,address output,
    read PlanOperationOffsets offsets,ResourceOperationReader host) on cpu
    requires nonzero(host.ty) requires nonzero(host.sort_keys) requires nonzero(host.optional_word)
    requires nonzero(host.drop_ty) requires nonzero(host.drop_sort_keys);
extern "C" void project_execution_operation(address output,address source,read PlanSourceOffsets source_offsets,
    read PlanOperationOffsets target_offsets,ExecutionOperationCopies host) on cpu
    requires nonzero(host.ty) requires nonzero(host.sort_keys) requires nonzero(host.optional_word);

extern "C" usize collective_summary_words(u32 value_bytes,u32 extra) on cpu;
extern "C" u32 custom_scan_root(u32 count,u32 known) on cpu;
