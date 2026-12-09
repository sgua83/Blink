module bootstrap.spirv_collective;
import bootstrap.spirv_memory;
import bootstrap.spirv_words;
import codec.builtin_type;

struct TreeLayer {
    u32 uint_type;
    u32 bool_type;
    u32 lane;
    u32 stride;
    u32 selector;
    u32 tile_capacity;
    u32 remaining;
    u32 one;
    u32 scope;
    u32 semantics;
    u32 down;
    u32 next;
};

struct TreeExit { u32 next; u32 label; };

struct ReductionWriteback {
    PageAddress target;
    u32 bool_type;
    u32 push_pointer;
    u32 push;
    u32 width;
    u32 length_word;
    u32 bias;
};

struct CollectiveInput {
    array<u32,2> identity;
    u32 source;
    u32 lane;
    u32 active;
    u32 count;
    u32 before;
    u32 scope;
    u32 semantics;
};

struct ReductionGroup {
    ReductionWriteback output;
    CollectiveInput lanes;
};

struct ScanGroup {
    PageAddress target;
    CollectiveInput lanes;
    u32 summary;
    u32 width;
    u32 last;
    u32 bool_type;
    u32 normalize;
};

struct NumericDispatch {
    u32 lane; u32 shared; u32 pointer; u32 active; u32 count; u32 before;
};

struct NumericGroupInput {
    CollectiveLayout fields;
    CollectiveOperation operation;
    u32 source_word;
    u32 tail;
    NumericDispatch dispatch;
};

struct CollectiveSource { usize source; usize target; usize summary; usize scan_source; };

struct CollectiveBindings {
    address descriptors;
    usize source; usize prefix; usize target; usize summary;
};

struct NumericScanOptions { u32 target_word; u32 root_operation; u32 normalized_input; };

struct NumericOutput { usize binding; u32 word; u32 push_pointer; u32 push; };

struct ScanPrefix {
    PageAddress target;
    u32 prefix_descriptor;
    u32 head_descriptor;
    u32 head_word;
    u32 width;
    u32 bool_type;
    CollectiveOperation operation;
    u32 label;
};

struct NumericPrefix {
    CollectiveLayout fields;
    CollectiveOperation operation;
    u32 target_word; u32 value_bytes; u32 root; u32 segmented; u32 label;
};

struct ScanLevel { u32 mask; u32 stride; };

// Requests are sent in the native emitter's order, stopping at its first error.
enum EntryPass:u32 {
    Main=0; ReductionTail=1; ScanTail=2; ScanAdd=3; ScanRootAdd=4;
    SegmentedSingleGroup=5; CompactScatter=6; SelectionArguments=7;
    SelectionScan=8; SelectionScatter=9; SortHistogram=10; SortScatter=11;
    SortKey=12; SortScan=13; SortGather=14; DispatchArguments=15;
};

struct SegmentLayout {
    CollectiveLayout fields;
    CollectiveOperation operation;
    u32 value_bytes;
    u32 counted;
    u32 source_byte;
    u32 target_byte;
    u32 head_byte;
    u32 count_byte;
};

struct SegmentBindings {
    address descriptors;
    usize source;
    usize prefix;
    usize target;
    usize summary;
    usize counter;
};

struct SegmentDispatch {
    u32 lane; u32 shared; u32 pointer; u32 active; u32 count;
    u32 run; u32 end; u32 before;
};

struct TileRangeWords { u64 words; u32 next; u32 lane; u32 length; };

struct TreeWords { u64 body; u64 decorations; u32 next; u32 label; };

struct SegmentOutput { u32 last; u32 end; u32 index; };

void group_remaining(address body, u32 uint_type, u32 index, u32 lane, u32 count, u32 first) on cpu;

TileRangeWords tile_range(address body, u32 uint_type, u32 bool_type, u32 index, u32 count, u32 width, u32 first) on cpu;

array<u32,2> stage_collective_writer(inout StageCursor out, u32 bool_type, u32 lane,
    u32 active, u32 count, u32 zero) on cpu;

StageBranch scan_tree_branch(inout StageCursor out, u32 uint_type, u32 bool_type, u32 lane, u32 mask) on cpu;

TreeWords stage_tree_layer(inout StageCursor out, TreeLayer input, u32 global_index,
    address components, u32 count, address own, address decorations) on cpu;

array<u32,2> stage_field_pointers(inout StageCursor out, u32 record, u32 offset, u32 pointer, u32 wide_type, u32 step) on cpu;

u32 collective_record(inout StageCursor out, PageAddress page) on cpu;

void write_collective_record(inout StageCursor out, PageAddress target, address fields,
    u32 count, address values, bool shared, address locations) on cpu;

void read_collective_record(inout StageCursor out, read PageAddress target, address fields,
    u32 count, address values, address locations) on cpu;

StageWords reduction_writeback(ReductionWriteback input, u32 lane, u32 root,
    address fields, u32 count, address pointers, address body) on cpu;

StageBranch open_marked_scan_prefix(inout StageCursor out, PageAddress head, u32 group, u32 lane,
    u32 bool_type) on cpu;

void write_segment_tags(inout StageCursor out, u32 uint_type, u32 k, u32 counted,
    address left, address right, address values) on cpu;

void read_segment_values(inout StageCursor out, u32 type_id, u32 words, address pointers, address values) on cpu;

void segment_summary_addresses(inout StageCursor out, PageAddress source, u32 step, u32 words,
    address pointers) on cpu;

void read_segment_summary(inout StageCursor out, PageAddress source, u32 step, u32 words,
    address pointers, address values) on cpu;

u32 segment_indicator(inout StageCursor out, PageAddress source, u32 bool_type, u32 head, bool implicit_first) on cpu;

PageAddress segment_page(PageAddress layout, u32 descriptor, u32 index, u32 word) on cpu;

void publish_summary_root(inout StageCursor out, PageAddress target, u32 step, u32 words,
    address root, address pointers, address values) on cpu;

void write_empty_segment_count(inout StageCursor out, PageAddress counter, u32 empty) on cpu;

void reset_summary_root(inout StageCursor out, u32 end, u32 words, u32 scope, u32 semantics,
    address root, address identity) on cpu;

u32 segment_prefix(inout StageCursor out, PageAddress parent, u32 bool_type, u32 from, u32 step,
    u32 words, address identity, address values) on cpu;

SegmentOutput open_segment_output(inout StageCursor out, PageAddress source, u32 bool_type,
    u32 length, u32 from, u32 segments) on cpu;

void close_segment_output(inout StageCursor out, SegmentOutput output, PageAddress counter, u32 segments) on cpu;

owned<address,release_emit_memory> allocate_collective_words(usize words) on cpu;

void clear_workspace(address workspace, u64 words) on cpu;

CollectiveBindings collective_bindings(address streams, CollectiveSource slots, bool separate_in_place) on cpu;

TreeExit emit_segmented(EntryPass pass, u32 single_group, SegmentLayout layout,
    CollectiveSource slots, usize counter, SegmentDispatch dispatch, PageInputs raw_page, ScalarHost host) on cpu
    requires nonzero(layout.fields.component);

u32 collective_descriptor(CollectiveBindings bindings, usize index) on cpu;

TreeExit emit_numeric_scan(NumericGroupInput input, CollectiveBindings bindings, NumericScanOptions options,
    PageInputs raw_page, ScalarHost host) on cpu
    requires nonzero(input.fields.component);

ReductionWriteback numeric_writeback(NumericOutput output, PageInputs page, ScalarHost host) on cpu;

TreeExit emit_numeric_reduction(NumericGroupInput input, u32 source, NumericOutput output,
    PageInputs raw_page, ScalarHost host) on cpu
    requires nonzero(input.fields.component);

TreeExit emit_numeric_prefix(NumericPrefix input, CollectiveBindings bindings,
    PageInputs raw_page, ScalarHost host) on cpu
    requires nonzero(input.fields.component);
