module bootstrap.integer_ranges;
import codec.scalar_ranges;
import bootstrap.scalar_values;

enum IntegerRangeOperation : u32 {
    Minimum=0; Maximum=1; Add=2; Subtract=3; Multiply=4; Divide=5; Remainder=6;
    ShiftLeft=7; ShiftRight=8; BitAnd=9; BitOr=10; BitXor=11; Unknown=12;
};
enum IntegerRangeUnary : u32 { BitNot=0;Negate=1; };
struct IntegerWide {u64 low;u64 high;};
struct IntegerRangePieces {BitRange first;BitRange second;u32 count;};
extern "C" IntegerRangePieces integer_range(IntegerRangeOperation operation,u32 width,u32 signed,BitRange left,BitRange right) on cpu;
extern "C" IntegerRangePieces integer_range_cast(u32 source_width,u32 source_signed,u32 target_width,u64 target_bias,BitRange value) on cpu;
struct TileSumLanes { u32 minimum; u32 maximum; u32 has_nonzero; u32 nonzero; };
struct TileLane { u32 present; u32 lower; u32 upper; };
struct TileResidue { u64 period; u32 first; u32 last; };
struct TileNonzeroBound { u32 present; u32 value; };
extern "C" TileNonzeroBound tile_nonzero_bound(address context,u32 width,u32 maximum,
    cfn<TileLane,address> next_lane,cfn<TileResidue,address> next_residue) on cpu
    requires nonzero(next_lane) requires nonzero(next_residue);
extern "C" IntegerRangePieces integer_range_tile_sum(u32 width,u32 signed,BitRange values,TileSumLanes lanes) on cpu;
extern "C" IntegerRangePieces integer_range_unary(IntegerRangeUnary operation,u32 width,u32 signed,BitRange value) on cpu;
extern "C" IntegerRangePieces integer_range_counts(u32 width,u64 bias,BitRange value) on cpu;
extern "C" IntegerRangePieces integer_range_project(u32 width,u64 bias,IntegerWide lower,IntegerWide upper) on cpu;

// The original integer-range wide value is also used by relation coefficients.
struct IntegerWideChecked {u32 present;IntegerWide value;};
enum CallIndexKind:u32 { Unbound=0; Identity=1; Constant=2; };
struct CallIndexBinding { CallIndexKind kind; u64 bits; };
struct CallIndexAffine { u32 present; IntegerWide scale; IntegerWide offset; };
struct CallIndexInput { u64 lower; u64 upper; u64 count; u32 has_identity; };
extern "C" CallIndexBinding bind_call_index(address context,address identity,CallIndexAffine affine,
    cfn<CallIndexInput,address,address> lookup) on cpu requires nonzero(lookup);

struct IntegerWideDivision {IntegerWide quotient;IntegerWide remainder;};
IntegerWide range_add(IntegerWide a,IntegerWide b) on compute;
IntegerWide range_subtract(IntegerWide a,IntegerWide b) on compute;
IntegerWide range_negate(IntegerWide value) on compute;
bool range_less(IntegerWide a,IntegerWide b) on compute;
IntegerWide range_min(IntegerWide a,IntegerWide b) on compute;
IntegerWide range_max(IntegerWide a,IntegerWide b) on compute;
IntegerWide range_product(u64 a,u64 b) on compute;
bool integer_wide_unsigned_less(IntegerWide a,IntegerWide b) on compute;
IntegerWideChecked integer_wide_checked_add(IntegerWide a,IntegerWide b) on compute;
IntegerWideChecked integer_wide_checked_multiply(IntegerWide a,IntegerWide b) on compute;
IntegerWideDivision integer_wide_unsigned_divide(IntegerWide numerator,IntegerWide denominator) on compute;


struct IntegerWideRange { IntegerWide lower; IntegerWide upper; };
enum IntegerRelationKind:u32 { Impossible=0; Unchanged=1; Tighten=2; };
struct IntegerRelationLimit { IntegerRelationKind kind; IntegerWide lower; IntegerWide upper; };
IntegerRelationLimit integer_affine_limit(IntegerWide scale,IntegerWide offset,IntegerWideRange scalar) on compute;
IntegerRelationLimit integer_quotient_limit(IntegerWideRange quotient,IntegerWideRange divisor,IntegerWideRange scalar,bool signed) on compute;

IntegerRangePieces range_single(u64 lower,u64 upper) on cpu;

struct IntegerBinaryProof {
    IntegerRangeOperation operation;
    u32 width;
    u32 signed;
    u32 same_value;
    u64 bias;
    u64 mask;
    u64 minimum_difference;
    u64 right_bias;
    u32 right_width;
    u32 zero_quotient;
    u32 track_origin;
};
struct ComputedIntegerType { u32 width; u32 signed; u32 floating; u64 mask; u64 bias; };
IntegerRangePieces binary_range_pair(IntegerBinaryProof proof, BitRange left, BitRange right) on cpu;
IntegerBinaryProof computed_proof(u32 opcode, ComputedIntegerType scalar) on cpu;
bool counted_shift(IntegerRangeOperation operation) on cpu;
BitRange computed_range_hull(u32 operation, ComputedIntegerType scalar, BitRange left,
    BitRange right, BitRange limit) on cpu;
