module bootstrap.spirv_memory;
import bootstrap.ir_tiles;
import bootstrap.spirv_words;
import codec.builtin_type;
import codec.ir_dataflow;
import codec.type_layout;

struct ScalarHost {
    address context;
    address streams;
};

struct PageAddress {
    u32 u32_type;
    u32 u64_type;
    u32 descriptor_pointer;
    u32 page_pointer;
    u32 result_pointer;
    u32 descriptor;
    u32 low;
    u32 high;
    u32 stride;
    u32 index;
    u32 word;
    u32 extra;
    u32 zero;
    u32 one;
    u32 high_shift;
    u32 page_shift;
    u32 page_bytes;
    u32 next;
};

struct PageAddressResult { u64 words; u32 next; u32 pointer; u32 second; };

struct PageInputs {
    u32 descriptor_pointer;
    u32 page_pointer;
    u32 descriptor;
    u32 low;
    u32 high;
    u32 stride;
    u32 index;
    u32 word;
    u32 has_word;
    u32 extra;
    u32 page_bytes;
};

enum PayloadAccess:u32 { Words=0; Local=1; Physical=2; };

struct PayloadEmission {
    PayloadAccess access;
    u32 raw_type;
    u32 unit_type;
    u32 unit_bytes;
    u32 count;
    u32 next;
};

struct PayloadRead { u64 words; u32 next; u32 value; };

struct PayloadWrite { u64 words; u32 next; };

struct PayloadResult { u32 type_id; u32 id; u32 compare_zero; };

struct PhysicalAccess {
    PageInputs page;
    BuiltinScalar scalar;
    u32 value;
    u32 value_type;
};

struct UniformRead {
    u32 next;
    u32 push_pointer;
    u32 push_block;
    u32 uint_type;
    u32 raw_type;
    PayloadResult result;
    u32 zero;
    u32 low_word;
    u32 high_word;
    u32 byte_shift;
    u32 high_shift;
};

// The emitter supplies the declared IDs and room for both word loads,
// the original payload join and the final scalar definition.
struct PackedField { u32 value; u32 offset; u32 raw_type; u32 bytes; };

// The original paged record contains count consecutive u32 words. The caller
// provides count pointer slots; step is the constant ID for a four-byte advance.
// Operands are word IDs in Words mode and pointer IDs for storage accesses.
// Shifts contains the original constant ID for each nonzero word position.
// The emitter supplies count operand slots and 20*count (read) or 14*count
// (write) body words. Only a Words write uses the output-ID buffer.
// Summary cells are consecutive u32 result IDs or borrowed u32 value IDs.
struct PayloadShape { PayloadAccess access; BuiltinScalar scalar; BuiltinScalar unit; u32 count; };

struct TilePlanes { u32 narrow; u32 narrow_pointer; u32 wide; u32 wide_pointer; };

struct TileStorage {
    Span placed;
    Span tiles;
    TilePlanes planes;
    u32 width;
    u32 data_words;
};

struct TreeComponent {
    u32 shared;
    u32 pointer_type;
    u32 low;
    u32 high;
    u32 scale;
    u32 shift;
    u32 count;
    CollectiveOperation operation;
    BuiltinScalar scalar;
    u32 raw_type;
    u32 value_type;
};

struct CollectiveComponent { BuiltinScalar scalar; u32 offset; };

struct CollectiveLayout {
    address source;
    usize count;
    cfn<CollectiveComponent,address,usize> component;
};

struct CollectiveTree { u32 shared; u32 pointer; CollectiveOperation operation; };

struct CollectiveField {
    u32 source_offset;
    u32 target_offset;
    u32 unit_type;
    u32 unit_bytes;
    u32 pointer_type;
    u32 step;
    u32 shift;
    u32 slot;
};

struct PhysicalField {
    BuiltinScalar scalar;
    u32 raw_type;
    u32 value_type;
    u32 unit_type;
    u32 unit_bytes;
    u32 pointer_type;
    u32 offset;
    u32 step;
    u32 shift;
};

struct StageWords { u64 words; u32 next; u32 label; };

struct PhysicalAddress { u64 words; u32 next; u32 value; };

struct StageCursor { address body; u64 words; u32 next; };

struct RecordCopy {
    PageAddress source;
    u32 target_descriptor;
    u32 unit_type;
    u32 unit_bytes;
    u32 count;
    u32 step;
};

enum RecordCopyPlan:u32 { Empty()=0; Copy(RecordCopy)=1; };

struct PhysicalShape { BuiltinScalar raw; BuiltinScalar unit; u32 bytes; u32 count; };

struct StageBranch { u32 run; u32 end; };

struct TileCell { BuiltinScalar unit; u32 slot; u32 byte; u32 present; };

struct TileLocation { u32 pointer; u32 byte; };

extern "C" PageAddress prepare_page(PageInputs input, u32 result_pointer, ScalarHost host) on cpu;

PhysicalAddress physical_page_address(PageAddress input, address body, u32 start) on cpu;

u64 record_copy_capacity(read RecordCopyPlan plan) on cpu;

void copy_record(inout StageCursor out, read RecordCopyPlan plan, u32 source_index, u32 target_index) on cpu;

u64 copy_shader_value(address body, u64 at, u32 type_id, u32 result, u32 value) on cpu;

extern "C" u64 plain_load(address body, u64 at, u32 type_id, u32 result, u32 pointer) on cpu;

extern "C" u64 plain_store(address body, u64 at, u32 pointer, u32 value) on cpu;

extern "C" u64 aligned_load(address body, u64 at, u32 type_id, u32 result, u32 pointer, u32 alignment) on cpu;

u64 aligned_store(address body, u64 at, u32 pointer, u32 value, u32 alignment) on cpu;

extern "C" u64 read_shader_index(u32 vector_type, u32 uint_type, u32 input, u32 global, u32 x, address body) on cpu;

u64 read_summary_words(address body, u32 type_id, u32 first, address pointers, u32 count) on cpu;

u64 write_summary_words(address body, address pointers, address values, u32 count) on cpu;

PayloadWrite read_uniform(UniformRead input, address body) on cpu;

u32 payload_word(inout StageCursor out, PayloadEmission input, u32 value, u32 shift) on cpu;

PayloadWrite payload_write(PayloadEmission input, u32 value, address pointers, address shifts, address output, address body) on cpu;

u32 emit_payload_load(PayloadShape shape, address operands, u32 result, ScalarHost host) on cpu;

extern "C" void emit_payload_store(PayloadShape shape, u32 value, address pointers, address output, ScalarHost host) on cpu;

u32 encode_raw_bits(BuiltinScalar scalar, u32 value, ScalarHost host) on cpu;

PhysicalShape physical_shape(BuiltinScalar scalar) on cpu;

PageAddressResult locate_scalar(PageInputs input, PhysicalShape shape, ScalarHost host) on cpu;

// An absent result ID returns a raw payload to the existing shared-word consumer.
extern "C" u32 physical_scalar_read(PhysicalAccess input, ScalarHost host) on cpu
   ;

extern "C" void physical_scalar_write(PhysicalAccess input, ScalarHost host) on cpu
   ;

PageInputs block_dataset_page(PageInputs paging, address streams, usize binding) on cpu;

u32 stage_op(inout StageCursor out, u32 op, u32 ty, u32 a, u32 b) on cpu;

u32 stage_aligned_load(inout StageCursor out, u32 ty, u32 pointer, u32 alignment) on cpu;

u32 stage_load(inout StageCursor out, u32 ty, u32 pointer, bool physical) on cpu;

PageAddressResult stage_address(inout StageCursor out, PageAddress input, u32 index, u32 step) on cpu;

StageBranch stage_branch(inout StageCursor out, u32 condition, bool skip_selected) on cpu;

StageBranch stage_open(inout StageCursor out, u32 condition) on cpu;

void stage_close(inout StageCursor out, u32 end) on cpu;

u32 stage_phi(inout StageCursor out, u32 ty, u32 a, u32 edge_a, u32 b, u32 edge_b) on cpu;

u32 stage_select(inout StageCursor out, u32 ty, u32 condition, u32 yes, u32 no) on cpu;

u32 stage_unary(inout StageCursor out, u32 op, u32 ty, u32 value) on cpu;

void stage_barrier(inout StageCursor out, u32 scope, u32 semantics) on cpu;

void tree_node_address(inout StageCursor out, TreeComponent component, u32 uint_type,
    u32 node, address pointers) on cpu;

u32 read_stage_payload(inout StageCursor out, PayloadEmission input, address pointers, address shifts) on cpu;

void write_stage_payload(inout StageCursor out, PayloadEmission input, u32 value, address pointers, address shifts) on cpu;

TileCell tile_storage_cell(TileStorage storage, TileKey key) on cpu;

TileLocation tile_cell_address(TileCell cell, TilePlanes planes, u32 index, u32 offset, u32 width, ScalarHost memory) on cpu;

u32 tile_storage_pointer(TileStorage storage, TileKey key, u32 index, u32 offset, ScalarHost memory) on cpu;

void pack_record_field(PackedField field, u32 word_type, u32 zero, address packed, ScalarHost memory) on cpu;

void collective_tree(CollectiveLayout layout, CollectiveTree tree, ScalarHost host,
    address components) on cpu
    requires nonzero(layout.component);

void collective_fields(CollectiveLayout layout, u32 source_word, u32 has_source,
    ScalarHost host, address fields) on cpu
    requires nonzero(layout.component);

u32 field_byte_id(ScalarHost host, u32 byte_offset) on cpu;

u32 high_word_step(ScalarHost host, PhysicalShape shape) on cpu;

u32 high_word_shift(ScalarHost host, PhysicalShape shape) on cpu;

void physical_fields(CollectiveLayout layout, u32 first, ScalarHost host, address output) on cpu
    requires nonzero(layout.component);
