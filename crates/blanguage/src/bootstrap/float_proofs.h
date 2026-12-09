module bootstrap.float_proofs;
import codec.builtin_type;
import bootstrap.scalar_values;
import codec.scalar_ranges;
import bootstrap.float_ranges;
import bootstrap.scalar_fold;

extern "C" bool float_ranges_require_preserve(u32 scalar, ProofComponentInput input, address domains) on cpu;
extern "C" FloatRange float_math(BuiltinMath operation, u32 scalar,
    ProofComponentInput left, ProofComponentInput right) on cpu;
extern "C" FloatRange float_sum_range(u32 scalar, ProofComponentInput source, u64 maximum) on cpu;
struct TextureSampleInput { ProofComponentInput x; ProofComponentInput y; ProofComponentInput z; ProofComponentInput lod; u32 has_z; };
extern "C" FloatRange texture_sample_range(TexelFormat format, TextureSampleInput input) on cpu;
extern "C" FloatRange float_negate(u32 scalar, ProofComponentInput source) on cpu;
struct FloatBoundProjection { BitRange source; FloatRange range; };
extern "C" FloatBoundProjection float_bound_at_call(RangeInput input, u64 maximum, BitRange source,
    f64 scale, f64 offset, f64 reciprocal, bool include_numeric) on cpu requires nonzero(input.get);

struct FloatArithmeticHost {
    address output;
    address context;
    cfn<bool,address,address,address,address> below;
};
extern "C" FloatRange float_arithmetic_proof(BinaryOperation op, u32 scalar_code, ProofComponentInput left, ProofComponentInput right,
    address left_domains, address right_domains, FloatArithmeticHost host) on cpu requires nonzero(host.below);
