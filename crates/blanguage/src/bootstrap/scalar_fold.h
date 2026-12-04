module bootstrap.scalar_fold;
import bootstrap.scalar_values;
import bootstrap.integer_ranges;
import bootstrap.known_bits;
import codec.builtin_type;
import codec.scalar_ranges;
import bootstrap.fact_key;

extern "C" void proof_bitcast_component(u32 target_code, address records, u64 count,
    u32 nonzero, address output) on cpu;
enum CastOrigin : u32 { Discard = 0; Preserve = 1; Relate = 2; };
struct CastEffect { CastOrigin origin; u32 address_preserved; u32 condition_preserved; u32 nonzero; };
extern "C" CastEffect proof_cast_component(u32 source_code, u32 target_code,
    address records, u64 count, address output, u64 constant_bits, u32 has_constant, u32 nonzero,
    address domains, address origin, address context, cfn<address,address> output_domains) on cpu
    requires nonzero(output_domains);
struct ProofComponentInput { address records; u64 count; u64 bits; u32 constant; };
BitRange component_hull(ScalarEncoding scalar, ProofComponentInput input, bool nonzero) on cpu;
extern "C" bool proof_component_ranges(u32 scalar, ProofComponentInput input, bool nonzero, bool check_zero, address output) on cpu;
extern "C" void proof_component_observation(u32 scalar, ProofComponentInput input, bool nonzero,
    address output, cfn<void,address,BitRange> append) on cpu requires nonzero(append);
// Scalar set values borrow original native storage through synchronous reads.
struct RangeRecords { address records; u64 count; };
struct RangeCastChain { u32 source; u32 low; u32 extended; u32 target; u32 nonzero; };
struct BinaryRangeInputs {
    u32 scalar; u32 right_scalar; u32 same_value; u32 zero_quotient;
    u32 minimum_difference; u32 track_origin;
};

extern "C" void loop_shift_ranges(RangeRecords input,address output,IntegerWide lower,IntegerWide upper,u32 nonzero) on cpu;
extern "C" void loop_reflect_ranges(RangeRecords input,address output,u32 amount) on cpu;
struct IntegerBinaryResult { u64 count; u32 origin; };

struct RangeSetCastInfo {
    u32 source_width; u32 source_signed; u32 target_width;
    u32 source_integer; u32 same; u32 nonzero;
    u64 source_mask; u64 source_bias; u64 target_bias;
};

extern "C" BitRange range_set_hull(address input,u64 count,cfn<BitRange,address,u32,u64> get) on cpu requires nonzero(get);
extern "C" BitRange proof_range_hull(RangeRecords input) on cpu;
extern "C" bool range_set_contains(RangeRecords input,u64 value) on cpu;
extern "C" void range_set_union(address input,u64 left,u64 right,cfn<BitRange,address,u32,u64> get,address output,cfn<void,address,BitRange> push) on cpu
    requires nonzero(get) requires nonzero(push);
struct RangeSetProjection { u64 lower; u64 upper; u64 excluded; u32 exclude; };
extern "C" void range_set_project(address input,u64 count,cfn<BitRange,address,u32,u64> get,address output,cfn<void,address,BitRange> push,RangeSetProjection projection) on cpu
    requires nonzero(get) requires nonzero(push);
extern "C" bool range_set_project_contains(address input,u64 count,cfn<BitRange,address,u32,u64> get,
    address output,cfn<void,address,BitRange> push,RangeSetProjection projection,u64 point) on cpu
    requires nonzero(get) requires nonzero(push);
extern "C" BitRange range_set_projected_hull(address input,u64 count,cfn<BitRange,address,u32,u64> get,
    RangeSetProjection projection) on cpu requires nonzero(get);
extern "C" BitRange proof_range_projected_hull(RangeRecords input,RangeSetProjection projection) on cpu;
struct RangeSetRequirement {
    u64 order_bias;
    BitPattern known;
    BitPattern required;
    address intervals;
    u64 count;
    cfn<BitRange,address,u64> interval;
};
extern "C" bool range_set_covers_projected(address input,u64 count,cfn<BitRange,address,u32,u64> get,
    RangeSetProjection projection,RangeSetRequirement requirement) on cpu
    requires nonzero(get) requires nonzero(requirement.interval);
extern "C" void range_set_restrict(RangeRecords input,address output,u64 lower,u64 upper) on cpu;
enum KnownProofSource : u32 { Unknown = 0; BooleanCondition = 1; SingletonRange = 2; ZeroCondition = 3; };
struct KnownProofValue { u64 bits; KnownProofSource source; };

extern "C" KnownProofValue proof_known_value(u32 scalar_code, address ranges, u64 count,
    address condition, cfn<bool,address,u32> possible) on cpu requires nonzero(possible);

extern "C" void range_set_without(RangeRecords input,address output,u64 value) on cpu;
extern "C" void range_set_cast(RangeRecords input,address output,RangeCastChain chain) on cpu;
struct RangeSetCastStep {
    u32 source_width; u32 source_signed; u32 target_width; u32 same;
    u64 target_bias;
};

struct RangeSetCastSummary { BitRange hull; u32 contains; };
extern "C" RangeSetCastSummary range_set_cast_summary(RangeRecords input,RangeCastChain chain) on cpu;
extern "C" void range_set_counts(RangeRecords input,address output,u32 scalar) on cpu;

struct IntegerCallOperand { u32 kind; address identity; u64 bits; };
struct IntegerCallBinding { u32 present; address identity; address intervals; u64 count; };
struct IntegerCallResult {
    u32 present;
    u32 has_ranges;
    IntegerCallOperand left;
    IntegerCallOperand right;
};

extern "C" IntegerCallResult project_integer_call(address context, u32 operation, u32 scalar_code,
    IntegerCallOperand left, IntegerCallOperand right, u32 with_ranges, address output,
    cfn<IntegerCallBinding,address,u32,address> input) on cpu requires nonzero(input);

extern "C" void range_set_map(RangeRecords input, address operation,
    cfn<u64,address,BitRange,address> invoke, address output) on cpu requires nonzero(invoke);
extern "C" u32 proof_range_binary(address spelling, u64 length, RangeRecords left,
    RangeRecords right, BinaryRangeInputs flags, address output) on cpu;
extern "C" void range_set_intersection(RangeRecords left, RangeRecords right, address output) on cpu;

RangeSetProjection component_projection(ScalarEncoding scalar, ProofComponentInput input, bool nonzero) on cpu;
void insert_floating_bound(address tree, address origin, u8 scalar, BitRange range,
    f64 scale, f64 offset, f64 reciprocal, bool upper) on cpu;
