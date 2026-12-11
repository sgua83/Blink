module codec.ir_origin_store;

struct OriginRows { address data; usize count; usize capacity; };
struct NativeOperationOrigin { address source_site; address generated_origin; };
struct NativeExpressionReuse { u32 result; u8 paired_input; NativeOperationOrigin origin; };
struct NativeLocalReadForward { usize result_index; usize result_count; u32 result; NativeOperationOrigin origin; };
struct NativeIndexedStoreReadForward { usize result_index; usize result_count; u32 result; NativeOperationOrigin store; NativeOperationOrigin read; };
struct NativeInputReadForward { usize input_index; OriginRows reads; };
struct NativeReductionInputReadForward { u32 role; usize component_index; OriginRows reads; };
struct NativeEliminatedValue { u32 tag; OriginRows result_types; OriginRows integer_division_results; NativeOperationOrigin origin; };
struct NativeEliminatedDirect { u32 tag; u32 pad; u8 scalar; NativeOperationOrigin origin; };
struct NativeEliminatedIndexed { u32 tag; usize component_count; u8 index_type; u32 byte_offset; u8 scalar; NativeOperationOrigin origin; };
struct NativeAnchorSample { u32 tag; NativeOperationOrigin sample; };
struct NativeAnchorDivPair { u32 tag; NativeOperationOrigin quotient; NativeOperationOrigin remainder; };
struct NativeAnchorRetainedRows { u32 tag; NativeOperationOrigin retained; OriginRows rows; };
struct NativeAnchorRows { u32 tag; OriginRows rows; };
struct NativeAnchorDivPrune { u32 tag; NativeOperationOrigin retained; OriginRows input_results; OriginRows output_results; };
struct NativeAnchorUniformExtract { u32 tag; NativeOperationOrigin retained; u32 partition; u32 operation; usize uniform_operand_count; };
struct NativeBitRange { u64 lower; u64 upper; };
struct NativeReductionKernelHead {
    usize invariant_end;
    usize initialize_end;
    usize project_end;
    OriginRows source;
    OriginRows projected;
    OriginRows initial;
    OriginRows left;
    OriginRows right;
    OriginRows result;
};
struct NativeAnchorUnaryFold {
    u32 tag;
    NativeOperationOrigin origin;
    u8 operation;
    u8 scalar;
    u64 input_bits;
    u64 result_bits;
    usize component_index;
    usize component_count;
};
struct NativeAnchorBinaryFold {
    u32 tag;
    NativeOperationOrigin origin;
    OriginRows operation;
    u8 scalar;
    u8 result_scalar;
    u64 left_bits;
    u64 right_bits;
    u64 result_bits;
    usize left_component_index;
    usize left_component_count;
    usize right_component_index;
    usize right_component_count;
    usize component_index;
    usize component_count;
};
struct NativeAnchorCastFold {
    u32 tag;
    NativeOperationOrigin origin;
    u8 source_scalar;
    u8 target_scalar;
    u64 input_bits;
    u64 result_bits;
    usize component_index;
    usize component_count;
};
struct NativeAnchorBitcastFold {
    u32 tag;
    NativeOperationOrigin origin;
    u8 source_scalar;
    u8 target_scalar;
    u64 bits;
    usize component_index;
    usize component_count;
};
struct NativeAnchorMinmax {
    u32 tag;
    NativeOperationOrigin origin;
    OriginRows operation;
    OriginRows left_ranges;
    OriginRows right_ranges;
    u8 scalar;
    u8 left_constant_present;
    u8 right_constant_present;
    u8 same_value;
    u32 basis;
    u64 result_bits;
    usize left_component_index;
    usize left_component_count;
    usize right_component_index;
    usize right_component_count;
    usize component_index;
    usize component_count;
};
struct NativeAnchorComparison {
    u32 tag;
    NativeOperationOrigin origin;
    OriginRows operation;
    OriginRows left_ranges;
    OriginRows right_ranges;
    u8 scalar;
    u8 left_ranges_present;
    u8 right_ranges_present;
    u8 left_constant_present;
    u8 right_constant_present;
    u8 same_value;
    u8 false_possible;
    u8 true_possible;
    u64 result_bits;
    usize left_component_index;
    usize left_component_count;
    usize right_component_index;
    usize right_component_count;
    usize component_index;
    usize component_count;
};
struct NativeOriginRow {
    u64 result;
    u32 kind;
    u32 pending;
    u32 role;
    u32 paired;
    NativeOperationOrigin read;
    NativeOperationOrigin store;
};
struct NativeStageForBound {
    NativeOperationOrigin origin;
    u32 value;
};
struct NativeStageForIteration {
    u32 index;
    u8 returned;
    OriginRows stages;
    OriginRows calls;
    NativeOperationOrigin expansion;
};
struct NativeAnchorStageIf {
    u32 tag;
    NativeOperationOrigin condition;
    NativeOperationOrigin retained;
    OriginRows stages;
    OriginRows calls;
    u8 value;
    u8 returned;
};
struct NativeAnchorStageFor {
    u32 tag;
    NativeOperationOrigin origin;
    OriginRows counter;
    NativeStageForBound first;
    NativeStageForBound last;
    OriginRows iterations;
};
struct NativeAnchorDomainEntry {
    u32 tag;
    address context;
    NativeOperationOrigin expansion;
};
struct NativeReuseOrigins {
    OriginRows expressions;
    OriginRows local_reads;
    OriginRows indexed_stores;
    OriginRows indexed_reads;
};

extern "C" void origin_rows_push(address rows, address item, usize stride) on cpu
    requires nonzero(stride);
extern "C" void origin_rows_clone(address rows, usize stride,
    cfn<void, address, address> clone_item, address out) on cpu
    requires nonzero(stride) requires nonzero(clone_item);
extern "C" void origin_rows_release(address rows, usize stride,
    cfn<void, address> drop_item) on cpu
    requires nonzero(stride) requires nonzero(drop_item);
extern "C" void origin_rows_append(address dst, address src, usize stride) on cpu
    requires nonzero(stride);
extern "C" OriginRows origin_rows_split_off(address rows, usize at, usize stride) on cpu
    requires nonzero(stride);
extern "C" void origin_rows_truncate(address rows, usize kept, usize stride,
    cfn<void, address> drop_item) on cpu
    requires nonzero(stride) requires nonzero(drop_item);
extern "C" void origin_rows_discard_prefix(address rows, usize count, usize stride,
    cfn<void, address> drop_item) on cpu
    requires nonzero(stride) requires nonzero(drop_item);
extern "C" OriginRows origin_rows_detach_prefix(address rows, usize prefix, usize stride) on cpu
    requires nonzero(stride);
extern "C" void origin_rows_free_buffer(address data) on cpu;
extern "C" void origin_rows_take_all(address rows, usize stride, address out) on cpu
    requires nonzero(stride);
extern "C" void trim_origin_inputs(address origin, usize prefix,
    cfn<address, address, address> inspect,
    cfn<void, address> drop_input,
    cfn<void, address, address> replace) on cpu
    requires nonzero(inspect) requires nonzero(drop_input) requires nonzero(replace);

extern "C" void origin_collect_reuse(address sink, address row, usize result_index, usize result_count, u32 result_role) on cpu;
extern "C" void origin_append_input_read(address reads, address row) on cpu;
extern "C" void origin_finish_value_input(address reads, address inputs, usize input_index) on cpu;
extern "C" void origin_finish_reduction_input(address reads, address inputs, u32 position, usize component_index) on cpu;
extern "C" OriginRows origin_rows_from_bytes(address data, usize count, usize stride) on cpu
    requires nonzero(stride);
extern "C" OriginRows origin_rows_from_pairs(address data, usize count, usize stride, usize lower_offset, usize upper_offset) on cpu;
extern "C" OriginRows origin_division_roles(u32 mask) on cpu;
