module bootstrap.spirv_sort;
import bootstrap.spirv_memory;
import bootstrap.spirv_words;
import codec.builtin_type;
import codec.type_layout;

struct DispatchLayout {
    u32 table_pointer;
    u32 page_pointer;
    u32 word_pointer;
    u32 descriptor;
    u32 width;
    u32 width_shift;
    u32 record_bytes;
};

struct DispatchScalars {
    u32 uint_type;
    u32 bool_type;
    u32 zero;
    u32 one;
};

struct SortRankEmission {
    PageAddress source;
    PageAddress totals;
    PageAddress target;
    DispatchScalars scalars;
    u32 histogram;
    u32 count;
    u32 index;
    u32 label;
    u32 wave_input;
    u32 lane_input;
    u32 ballot_type;
    u32 shared;
    u32 shared_pointer;
    u32 shift;
    u32 width;
    u32 wave_width;
    u32 bins;
    u32 mask;
    array<u32,4> bit_masks;
    u32 subgroup_scope;
    u32 workgroup_scope;
    u32 shared_semantics;
    u32 pair_step;
    u32 next;
};

struct PrefixIndexEmission {
    u32 uint_type;
    u32 wide_type;
    u32 bool_type;
    u32 vector_type;
    u32 global;
    u32 global_x;
    u32 num_groups;
    u32 count_pointer;
    u32 width;
    u32 wide_width;
    u32 zero;
    u32 one;
    u32 collective;
    u32 next;
};

struct PrefixIndexWords {
    u64 words;
    u32 next;
    u32 index;
    u32 count;
    u32 active;
    u32 label;
    u32 groups_x;
    u32 groups_y;
};

struct DispatchPush { u32 uint_type; u32 pointer_type; u32 block; u32 zero; };

struct DispatchValue { u64 words; u32 next; u32 value; };

struct DispatchGrid {
    DispatchScalars scalars;
    u32 wide_type;
    u32 table_pointer;
    u32 page_pointer;
    u32 word_pointer;
    u32 descriptor;
    u32 width;
    u32 max_x;
    u32 max_y;
    u32 capacity;
    u32 collective;
    u32 bins;
    u32 first_byte;
    u32 histogram_byte;
    u32 width_shift;
    u32 record_bytes;
    array<u32,3> field_bytes;
};

struct SortKeyInput {
    PageInputs target;
    PageInputs source;
    BuiltinScalar scalar;
    u32 descending;
    u32 first;
    u32 active;
};

struct ScatterInput {
    PageAddress flag;
    u32 count;
    u32 active;
    u32 bool_type;
    u32 prefix_descriptor;
};

struct DispatchArguments { u32 count; u32 max_x; u32 max_y; u32 capacity; };

StageWords encode_sort_rank(SortRankEmission input, address body) on cpu;

DispatchGrid prepare_dispatch_grid(DispatchLayout layout, u32 max_x, u32 max_y,
    u32 capacity, bool collective, u32 first_byte, u32 histogram_byte, ScalarHost host) on cpu;

u64 dispatch_grid_capacity(read DispatchGrid input) on cpu;

DispatchValue encode_dispatch_grid(DispatchGrid input, u32 count, u32 next, address body) on cpu;

u32 sort_initialize(SortKeyInput input, ScalarHost host) on cpu;

StageWords encode_sort_gather(PageAddress indices, read RecordCopyPlan layout, u32 active, address body) on cpu;

StageWords encode_record_scatter(ScatterInput input, address record_copy,
    u32 count_descriptor, u32 count_word, address body) on cpu;

u32 encode_index_scatter(ScatterInput input, u32 target_descriptor,
    DispatchLayout layout, u32 max_x, u32 max_y, u32 first_byte, ScalarHost host) on cpu;

void declare_dispatch_continuation(u32 type_id, u32 result, u32 spec_id, u32 bytes,
    inout ShaderStreams streams) on cpu;

PayloadRead dispatch_count_index(DispatchPush push, u32 word, u32 field, u32 first, address body) on cpu;

DispatchArguments read_dispatch_arguments(PageInputs prefix, DispatchPush push, u32 fixed,
    u32 has_fixed, u32 domain_word, bool levels, ScalarHost host) on cpu;

PrefixIndexWords encode_linear_index(DispatchPush push, u32 wide_type, u32 bool_type,
    u32 local, u32 one, u32 first, address body) on cpu;

PrefixIndexWords encode_prefix_index(PrefixIndexEmission input, address body) on cpu;
