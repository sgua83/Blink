module bootstrap.float_ranges;
import bootstrap.scalar_values;
import bootstrap.fact_key;
import codec.builtin_type;
import codec.scalar_ranges;

// Synchronous numerical results; the caller owns the original range container.
struct FloatInterval { f64 lower; f64 upper; u32 present; };
// state: 0 unknown, 1 one bounded interval, 2 empty set.
struct FloatRange { u64 lower; u64 upper; u32 state; };
extern "C" u64 float_order(u32 width,u64 value) on cpu;
extern "C" u64 float_bits(u32 width,u64 value) on cpu;
extern "C" f64 float_number(u32 width,u64 value) on cpu;
extern "C" f64 float_rounded(u32 width,f64 value,u32 lower) on cpu;
extern "C" f64 float_sum_bound(u32 width,f64 left,f64 right,u32 lower) on cpu;
extern "C" FloatRange float_interval(u32 width,f64 low,f64 high) on cpu;
extern "C" u32 float_comparison_possible(ComparisonKind operation,u32 width,BitRange left,BitRange right,u32 truth_code) on cpu;


u64 fp_sign(u32 width) on cpu;
f64 fp_power(i32 exponent) on cpu;
f64 fp_normal(u32 width) on cpu;
f64 fp_maximum(u32 width) on cpu;
f64 fp_abs(f64 value) on cpu;
bool fp_finite(f64 value) on cpu;
f64 fp_min(f64 left,f64 right) on cpu;
f64 fp_max(f64 left,f64 right) on cpu;
f64 fp_truncated(f64 value) on cpu;
f64 fp_floor(f64 value) on cpu;
f64 fp_ceil(f64 value) on cpu;
u64 fp_raw(u32 width,f64 value) on cpu;
FloatRange fp_unknown() on cpu;
FloatRange fp_empty() on cpu;
FloatInterval float_finite(u32 width,BitRange range) on cpu;
f64 fp_integer_endpoint(ScalarEncoding source,u32 width,u64 ordered,u32 lower) on cpu;
f64 float_add_up(f64 left,f64 right) on cpu;
f64 float_multiply_up(f64 left,f64 right) on cpu;
f64 float_divide_up(f64 left,f64 right) on cpu;
f64 fp_min_four(f64 a,f64 b,f64 c,f64 d) on cpu;
f64 fp_max_four(f64 a,f64 b,f64 c,f64 d) on cpu;
f64 float_conversion_error(u64 upper) on cpu;
