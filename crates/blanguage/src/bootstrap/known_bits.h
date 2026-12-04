module bootstrap.known_bits;
import bootstrap.scalar_values;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import codec.builtin_type;
import codec.scalar_ranges;

extern "C" bool cast_index_domain(address domain, address path, u64 count) on cpu;

enum IntegerBitwise : u32 { And = 0; Or = 1; Xor = 2; };
// Inputs are the original integer Scalar width/bias and ordered intervals.
extern "C" BitRange integer_bitwise_range(IntegerBitwise operation,u32 width,u64 order_bias,BitRange left,BitRange right) on cpu;

extern "C" BitPattern known_cast_path(address source,address targets,u64 count,
    u64 first_required,BitPattern value) on cpu;
extern "C" BitPattern known_common(u64 target_mask,BitPattern a,u64 bm,u64 sign_b,BitPattern b) on cpu;
extern "C" BitPattern known_bitwise(IntegerBitwise operation,BitPattern a,BitPattern b) on cpu;
struct KnownDomain {u64 source_mask;u64 source_sign;BitPattern pattern;u32 present;};
extern "C" BitPattern known_proof(u64 mask,u64 bias,address ranges,u64 count,
    cfn<BitRange,address,u64> read,address domains) on cpu requires nonzero(read);
struct KnownBounds {BitRange range;u32 zero;};
struct KnownProjection {BitPattern pattern;u32 present;};
extern "C" KnownProjection known_facts(u64 mask,u64 bias,address context,u64 count,
    cfn<KnownBounds,address,u64> read_bound,cfn<KnownDomain,address> next_domain) on cpu
    requires nonzero(read_bound) requires nonzero(next_domain);
extern "C" BitPattern known_shifted(u64 mask,u64 bias,u32 direction,BitPattern value,address context,u64 count,cfn<BitRange,address,u64> read) on cpu requires nonzero(read);

