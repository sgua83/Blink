module bootstrap.float_proofs;
import bootstrap.scalar_values;
import codec.builtin_type;
import codec.scalar_ranges;
import bootstrap.float_ranges;
import bootstrap.scalar_fold;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.ordered_tree;
import bootstrap.proof_range_storage;

extern "C" bool float_ranges_require_preserve(u32 scalar, ProofComponentInput input, address domains) on cpu {
    u32 width = scalar_storage_bits(scalar);
    // Unsigned integer conversion to f32 only produces +0 or normal values.
    if (width == 32 && domains != address()) {
        FactCursor cursor = domain_tree_cursor(domains);
        address key = domain_tree_next(domains, address_of(cursor), 0);
        while (key != address()) {
            FloatingBoundView bound = inspect_floating_bound(key);
            if (bound.origin != address() && bound.upper_form == 0) { return false; }
            key = domain_tree_next(domains, address_of(cursor), 0);
        }
    }
    RangeSetProjection clip = component_projection(ScalarEncoding(ScalarKind::Float, width), input, false);
    u64 first = fp_raw(width, fp_normal(width));
    u64 last = fp_raw(width, fp_maximum(width));
    u64 sign = fp_sign(width);
    BitRange negative = BitRange(float_order(width, last | sign), float_order(width, first | sign));
    BitRange positive = BitRange(float_order(width, first), float_order(width, last));
    u64 zero = float_order(width, 0u64);
    u64 index = 0u64;
    while (index < input.count) {
        BitRange range = proof_range_record(input.records, index);
        index += 1u64;
        range.lower = max(range.lower, clip.lower);
        range.upper = min(range.upper, clip.upper);
        if (range.lower > range.upper) { continue; }
        if (negative.lower <= range.lower && range.upper <= negative.upper) { continue; }
        if (range.lower == zero && range.upper == zero) { continue; }
        if (positive.lower <= range.lower && range.upper <= positive.upper) { continue; }
        return true;
    }
    return false;
}

FloatRange float_interval_arithmetic(BinaryOperation operation, u32 width, FloatInterval a, FloatInterval b) on cpu {
    if(a.present==0||b.present==0){return fp_unknown();}f64 lower=0.0f64;f64 upper=0.0f64;
    if(operation==BinaryOperation::Add){lower=float_sum_bound(width,a.lower,b.lower,1);upper=float_sum_bound(width,a.upper,b.upper,0);}
    else if(operation==BinaryOperation::Subtract){lower=float_sum_bound(width,a.lower,-b.upper,1);upper=float_sum_bound(width,a.upper,-b.lower,0);}
    else if(operation==BinaryOperation::Multiply){
        if(width==32){lower=fp_min_four(a.lower*b.lower,a.lower*b.upper,a.upper*b.lower,a.upper*b.upper);upper=fp_max_four(a.lower*b.lower,a.lower*b.upper,a.upper*b.lower,a.upper*b.upper);}
        else {lower=fp_min_four(-float_multiply_up(-a.lower,b.lower),-float_multiply_up(-a.lower,b.upper),-float_multiply_up(-a.upper,b.lower),-float_multiply_up(-a.upper,b.upper));upper=fp_max_four(float_multiply_up(a.lower,b.lower),float_multiply_up(a.lower,b.upper),float_multiply_up(a.upper,b.lower),float_multiply_up(a.upper,b.upper));}
    }
    else if(operation==BinaryOperation::Divide){
        f64 normal=fp_normal(width);f64 maximum=fp_power(i32(width==32 ? 126 : 1022));
        if((b.lower<=0.0f64&&b.upper>=0.0f64)||fp_min(fp_abs(b.lower),fp_abs(b.upper))<normal||fp_max(fp_abs(b.lower),fp_abs(b.upper))>maximum){return fp_unknown();}
        lower=fp_min_four(a.lower/b.lower,a.lower/b.upper,a.upper/b.lower,a.upper/b.upper);upper=fp_max_four(a.lower/b.lower,a.lower/b.upper,a.upper/b.lower,a.upper/b.upper);
        if(width==32){
            f64 low_error=3.0f64*fp_max(fp_abs(lower)*fp_power(-23),fp_power(-149));f64 high_error=3.0f64*fp_max(fp_abs(upper)*fp_power(-23),fp_power(-149));
            lower-=low_error;upper+=high_error;
        }else{
            f64 low_error=float_multiply_up(4.0f64,fp_max(float_multiply_up(fp_abs(lower),fp_power(-52)),bitcast_f64(1u64)));
            f64 high_error=float_multiply_up(4.0f64,fp_max(float_multiply_up(fp_abs(upper),fp_power(-52)),bitcast_f64(1u64)));
            lower=-float_add_up(-lower,low_error);upper=float_add_up(upper,high_error);
        }
    }else{return fp_unknown();}
    return float_interval(width,lower,upper);
}

f64 sqrt_endpoint(f64 value, bool lower) on cpu {
    f64 root = sqrt(value);
    // Vulkan sqrt inherits inverse sqrt (2 ULP) and division (2.5 ULP).
    // Five single-precision relative ULPs also enclose the CPU endpoint.
    f64 error = float_multiply_up(root, 5.0f64 * fp_power(-23));
    return lower ? -float_add_up(-root, error) : float_add_up(root, error);
}

extern "C" FloatRange float_math(BuiltinMath operation, u32 scalar,
    ProofComponentInput left, ProofComponentInput right) on cpu {
    u32 width = scalar_storage_bits(scalar);
    FloatInterval a = float_finite(width, component_hull(ScalarEncoding(ScalarKind::Float, width), left, false));
    if (a.present == 0) { return fp_unknown(); }
    f64 lower = 0.0f64;
    f64 upper = 0.0f64;
    if (operation == BuiltinMath::Min || operation == BuiltinMath::Max) {
        FloatInterval b = float_finite(width, component_hull(ScalarEncoding(ScalarKind::Float, width), right, false));
        if (b.present == 0) { return fp_unknown(); }
        bool minimum = operation == BuiltinMath::Min;
        lower = minimum ? fp_min(a.lower, b.lower) : fp_max(a.lower, b.lower);
        upper = minimum ? fp_min(a.upper, b.upper) : fp_max(a.upper, b.upper);
    } else if (operation == BuiltinMath::Abs) {
        lower = a.lower <= 0.0f64 && a.upper >= 0.0f64 ? 0.0f64 : fp_min(fp_abs(a.lower), fp_abs(a.upper));
        upper = fp_max(fp_abs(a.lower), fp_abs(a.upper));
    } else if (operation == BuiltinMath::Sqrt && a.lower >= fp_normal(width)) {
        lower = sqrt_endpoint(a.lower, true);
        upper = sqrt_endpoint(a.upper, false);
    } else if (operation == BuiltinMath::Floor) {
        lower = fp_floor(a.lower);
        upper = fp_floor(a.upper);
    } else if (operation == BuiltinMath::Ceil) {
        lower = fp_ceil(a.lower);
        upper = fp_ceil(a.upper);
    } else if ((operation == BuiltinMath::Log || operation == BuiltinMath::Log2) && a.lower > 0.0f64) {
        lower = -fp_maximum(width);
        upper = fp_maximum(width);
    } else {
        return fp_unknown();
    }
    return float_interval(width, lower, upper);
}
extern "C" FloatRange float_sum_range(u32 scalar, ProofComponentInput source, u64 maximum) on cpu {
    u32 width = scalar_storage_bits(scalar);
    BitRange range = component_hull(ScalarEncoding(ScalarKind::Float, width), source, false);
    if(range.lower>range.upper){return fp_empty();}
    FloatInterval input=float_finite(width,range);if(input.present==0){return fp_unknown();}
    if(maximum==1u64){return float_interval(width,input.lower,input.upper);}
    f64 epsilon=fp_power(width==32 ? -23 : -52);f64 normal=fp_normal(width);f64 finite_maximum=fp_maximum(width);
    u64 power=maximum-1u64;f64 base=1.0f64+epsilon;f64 factor=1.0f64;
    while(power!=0u64){if((power&1u64)!=0u64){factor=float_multiply_up(factor,base);}power=power>>1u64;if(power!=0u64){base=float_multiply_up(base,base);}}
    f64 count=f64(maximum);f64 magnitude=float_multiply_up(count,fp_max(fp_abs(input.lower),fp_abs(input.upper)));
    f64 flushed=float_multiply_up(float_multiply_up(factor,count-1.0f64),fp_min(normal,magnitude));
    f64 error=float_add_up(float_multiply_up(float_add_up(factor,-1.0f64),magnitude),flushed);
    if(float_add_up(magnitude,error)>finite_maximum){return fp_unknown();}
    f64 lower=input.lower>=0.0f64 ? input.lower : -float_add_up(float_multiply_up(-input.lower,count),error);
    f64 upper=input.upper<=0.0f64 ? input.upper : float_add_up(float_multiply_up(input.upper,count),error);
    return float_interval(width,lower,upper);
}
bool texture_coordinates_bounded(ProofComponentInput input) on cpu {
    FloatInterval coordinates = float_finite(32, component_hull(ScalarEncoding(ScalarKind::Float, 32), input, false));
    return coordinates.present != 0 && coordinates.lower >= -1.0f64 && coordinates.upper <= 1.0f64;
}

extern "C" FloatRange texture_sample_range(TexelFormat format, TextureSampleInput input) on cpu {
    if (format != TexelFormat::Rgba8Unorm && format != TexelFormat::Rgba8Srgb
        && format != TexelFormat::R8Unorm && format != TexelFormat::Rg16Unorm
        && format != TexelFormat::Rgb10A2Unorm) {
        return fp_unknown();
    }
    if (!texture_coordinates_bounded(input.x) || !texture_coordinates_bounded(input.y)
        || (input.has_z != 0 && !texture_coordinates_bounded(input.z))) {
        return fp_unknown();
    }
    FloatInterval lod = float_finite(32, component_hull(ScalarEncoding(ScalarKind::Float, 32), input.lod, false));
    if (lod.present == 0 || lod.lower < -4294967296.0f64 || lod.upper > 4294967296.0f64) {
        return fp_unknown();
    }
    // 3D plus mip has four linear dimensions. Each nonnegative contribution
    // includes at most 25 rounding factors with allowance 1e-4 per factor.
    // 0x3f805205 is the outward f32 endpoint of the original directed (1+1e-4)^25.
    u64 upper = format == TexelFormat::Rgba8Srgb ? 0x40000000u64 : 0x3f805205u64;
    return FloatRange(float_order(32, 0x80000000u64), float_order(32, upper), 1);
}

extern "C" FloatRange float_negate(u32 scalar, ProofComponentInput source) on cpu {
    u32 width = scalar_storage_bits(scalar);
    FloatInterval input = float_finite(width, component_hull(ScalarEncoding(ScalarKind::Float, width), source, false));
    return input.present != 0 ? float_interval(width, -input.upper, -input.lower) : fp_unknown();
}
f64 evaluate_float_upper(f64 input, f64 scale, f64 offset, f64 reciprocal) on cpu {
    f64 linear = float_add_up(float_multiply_up(scale, input), offset);
    f64 quotient = reciprocal == 0.0f64 ? 0.0f64 : float_divide_up(reciprocal, input);
    return float_add_up(linear, quotient);
}

f64 float_upper_maximum(BitRange inputs, f64 scale, f64 offset, f64 reciprocal) on cpu {
    // For positive d, a*d+b+c/d is convex when c>=0 and increasing when c<0 and a>=0.
    ScalarEncoding encoding = ScalarEncoding(ScalarKind::Unsigned, 64);
    f64 first = evaluate_float_upper(fp_integer_endpoint(encoding, 64, inputs.lower, 1), scale, offset, reciprocal);
    f64 last = evaluate_float_upper(fp_integer_endpoint(encoding, 64, inputs.upper, 0), scale, offset, reciprocal);
    f64 maximum = bitcast_f64(0xfff0000000000000u64);
    if (first > maximum) { maximum = first; }
    if (last > maximum) { maximum = last; }
    return maximum;
}
extern "C" FloatBoundProjection float_bound_at_call(RangeInput input, u64 maximum, BitRange source,
    f64 scale, f64 offset, f64 reciprocal, bool include_numeric) on cpu requires nonzero(input.get) {
    BitRange hull = BitRange(1u64, 0u64);
    u64 index = 0u64;
    while (index < input.count) {
        BitRange interval = input.get(input.values, index);
        if (interval.lower > maximum) { break; }
        if (index == 0u64) { hull.lower = interval.lower; }
        hull.upper = min(interval.upper, maximum);
        if (hull.upper == maximum) { break; }
        index += 1u64;
    }
    BitRange projected = BitRange(max(source.lower, hull.lower), min(source.upper, hull.upper));
    FloatRange range = fp_unknown();
    if (include_numeric && projected.lower <= projected.upper) {
        f64 upper = float_upper_maximum(projected, scale, offset, reciprocal);
        range = float_interval(32, -fp_maximum(32), upper);
    }
    return FloatBoundProjection(projected, range);
}

enum FloatArithmeticForm : u32 { End = 0; Cast = 1; Upper = 2; };
struct FloatArithmeticBound {
    address origin;
    address scalar;
    BitRange range;
    f64 scale;
    f64 offset;
    f64 reciprocal;
    FloatArithmeticForm form;
};

FactCursor float_domain_cursor(address domains) on cpu {
    return domains == address() ? FactCursor(0u64,0u64) : domain_tree_cursor(domains);
}

FloatArithmeticBound next_float_bound(address domains, address cursor) on cpu {
    address key = domain_tree_next(domains, cursor, 0);
    while (key != address()) {
        FloatingBoundView bound = inspect_floating_bound(key);
        if (bound.origin != address()) {
            return FloatArithmeticBound(bound.origin, bound.scalar, BitRange(bound.lower, bound.upper),
                bitcast_f64(bound.scale), bitcast_f64(bound.offset), bitcast_f64(bound.reciprocal),
                bound.upper_form == 0 ? FloatArithmeticForm::Cast : FloatArithmeticForm::Upper);
        }
        key = domain_tree_next(domains, cursor, 0);
    }
    return FloatArithmeticBound(address(), address(), BitRange(0u64,0u64),
        0.0f64, 0.0f64, 0.0f64, FloatArithmeticForm::End);
}

// Form and bounds here describe the original domain's integer source.
FloatArithmeticBound rounded_float_bound(FloatArithmeticBound bound, f64 factor, f64 extra) on cpu {
    return FloatArithmeticBound(bound.origin, bound.scalar, bound.range,
        float_multiply_up(bound.scale, factor), float_add_up(float_multiply_up(bound.offset, factor), extra),
        float_multiply_up(bound.reciprocal, factor), FloatArithmeticForm::Upper);
}

FloatRange emit_finite_float_bound(address output, FloatArithmeticBound bound, FloatRange result) on cpu {
    // The same finite endpoint establishes the fact and narrows the result.
    f64 limit = fp_maximum(32);
    f64 maximum = float_upper_maximum(bound.range, bound.scale, bound.offset, bound.reciprocal);
    if (!fp_finite(maximum) || maximum > limit) { return result; }
    insert_floating_bound(output, bound.origin, unsafe_position<u8>(bound.scalar), bound.range,
        bound.scale, bound.offset, bound.reciprocal, true);
    FloatRange range = float_interval(32, -limit, maximum);
    if (range.state == 0) { return result; }
    if (result.state == 0) { return range; }
    if (result.state == 1) {
        u64 lower = max(result.lower, range.lower);
        u64 upper = min(result.upper, range.upper);
        return lower <= upper ? FloatRange(lower, upper, 1) : fp_empty();
    }
    return result;
}

FloatRange float_shifted_domains(address domains, address output, BinaryOperation op,
    FloatInterval other, FloatRange initial) on cpu {
    FloatRange result = initial;
    FactCursor cursor = float_domain_cursor(domains);
    FloatArithmeticBound bound = next_float_bound(domains, address_of(cursor));
    while (bound.form != FloatArithmeticForm::End) {
        if (op == BinaryOperation::Add) {
            if (bound.form == FloatArithmeticForm::Cast) {
                bound = FloatArithmeticBound(bound.origin, bound.scalar, bound.range,
                    1.0f64 + float_conversion_error(bound.range.upper), 0.0f64, 0.0f64, FloatArithmeticForm::Upper);
            }
            bound = FloatArithmeticBound(bound.origin, bound.scalar, bound.range, bound.scale,
                float_add_up(bound.offset, other.upper), bound.reciprocal, FloatArithmeticForm::Upper);
            result = emit_finite_float_bound(output, rounded_float_bound(bound, 1.0f64 + fp_power(-23), fp_power(-149)), result);
        } else if (bound.form == FloatArithmeticForm::Upper) {
            bound = rounded_float_bound(bound, other.upper, 0.0f64);
            result = emit_finite_float_bound(output, rounded_float_bound(bound, 1.0f64 + fp_power(-23), fp_power(-149)), result);
        }
        bound = next_float_bound(domains, address_of(cursor));
    }
    return result;
}

FloatRange float_divided_domains(address numerator_domains, address divisor_domains, address output,
    f64 maximum, FloatRange initial) on cpu {
    FloatRange result = initial;
    f64 minimum_positive = 3.0f64 * fp_power(-149);
    FactCursor divisor_cursor = float_domain_cursor(divisor_domains);
    FloatArithmeticBound divisor = next_float_bound(divisor_domains, address_of(divisor_cursor));
    while (divisor.form != FloatArithmeticForm::End) {
        if (divisor.form == FloatArithmeticForm::Cast && divisor.range.lower != 0u64) {
            f64 factor = float_divide_up(1.0f64 + 3.0f64 * fp_power(-23), 1.0f64 - float_conversion_error(divisor.range.upper));
            result = emit_finite_float_bound(output, FloatArithmeticBound(divisor.origin, divisor.scalar, divisor.range,
                0.0f64, minimum_positive, float_multiply_up(maximum, factor), FloatArithmeticForm::Upper), result);
            FactCursor numerator_cursor = float_domain_cursor(numerator_domains);
            FloatArithmeticBound numerator = next_float_bound(numerator_domains, address_of(numerator_cursor));
            while (numerator.form != FloatArithmeticForm::End) {
                if (numerator.form == FloatArithmeticForm::Upper && numerator.reciprocal == 0.0f64
                    && unsafe_position<u8>(numerator.scalar) == unsafe_position<u8>(divisor.scalar)
                    && order_identity(numerator.origin, divisor.origin) == 0) {
                    BitRange range = BitRange(max(numerator.range.lower, divisor.range.lower), min(numerator.range.upper, divisor.range.upper));
                    if (range.lower <= range.upper) {
                        result = emit_finite_float_bound(output, FloatArithmeticBound(numerator.origin, numerator.scalar, range, 0.0f64,
                            float_add_up(float_multiply_up(numerator.scale, factor), minimum_positive),
                            float_multiply_up(numerator.offset, factor), FloatArithmeticForm::Upper), result);
                    }
                }
                numerator = next_float_bound(numerator_domains, address_of(numerator_cursor));
            }
        }
        divisor = next_float_bound(divisor_domains, address_of(divisor_cursor));
    }
    return result;
}

FloatRange float_multiplied_domains(address left_domains, address right_domains, FloatArithmeticHost host,
    FloatRange initial) on cpu requires nonzero(host.below) {
    FloatRange result = initial;
    FactCursor left_cursor = float_domain_cursor(left_domains);
    FloatArithmeticBound left = next_float_bound(left_domains, address_of(left_cursor));
    while (left.form != FloatArithmeticForm::End) {
        if (left.form == FloatArithmeticForm::Upper && left.reciprocal == 0.0f64) {
            FactCursor right_cursor = float_domain_cursor(right_domains);
            FloatArithmeticBound right = next_float_bound(right_domains, address_of(right_cursor));
            while (right.form != FloatArithmeticForm::End) {
                if (right.form == FloatArithmeticForm::Upper && right.scale == 0.0f64 && right.offset >= 0.0f64
                    && unsafe_position<u8>(left.scalar) == unsafe_position<u8>(right.scalar)) {
                    f64 offset = left.offset;
                    BitRange range = BitRange(max(left.range.lower, right.range.lower), min(left.range.upper, right.range.upper));
                    if (order_identity(left.origin, right.origin) != 0) {
                        range = BitRange(1u64, 0u64);
                        if (left.scale >= 0.0f64 && right.reciprocal != 0.0f64
                            && host.below(host.context, left.origin, right.origin, left.scalar)) {
                            offset = float_add_up(offset, -left.scale);
                            range = right.range;
                        }
                    }
                    if (range.lower <= range.upper) {
                        FloatArithmeticBound product = FloatArithmeticBound(right.origin, right.scalar, range,
                            float_multiply_up(left.scale, right.offset),
                            float_add_up(float_multiply_up(left.scale, right.reciprocal), float_multiply_up(offset, right.offset)),
                            float_multiply_up(offset, right.reciprocal), FloatArithmeticForm::Upper);
                        result = emit_finite_float_bound(host.output, rounded_float_bound(product, 1.0f64 + fp_power(-23), fp_power(-149)), result);
                    }
                }
                right = next_float_bound(right_domains, address_of(right_cursor));
            }
        }
        left = next_float_bound(left_domains, address_of(left_cursor));
    }
    return result;
}

extern "C" FloatRange float_arithmetic_proof(BinaryOperation op, u32 scalar_code, ProofComponentInput left, ProofComponentInput right,
    address left_domains, address right_domains, FloatArithmeticHost host) on cpu requires nonzero(host.below) {
    u32 width = scalar_storage_bits(scalar_code);
    FloatInterval a = float_finite(width, component_hull(ScalarEncoding(ScalarKind::Float, width), left, false));
    FloatInterval b = float_finite(width, component_hull(ScalarEncoding(ScalarKind::Float, width), right, false));
    FloatRange result = float_interval_arithmetic(op, width, a, b);
    if (scalar_code != u32(BuiltinScalar::F32) || a.present == 0 || b.present == 0
        || a.lower < 0.0f64 || b.lower < 0.0f64
        || (left_domains == address() && right_domains == address())) {
        return result;
    }
    if (op == BinaryOperation::Add) {
        result = float_shifted_domains(left_domains, host.output, op, b, result);
        result = float_shifted_domains(right_domains, host.output, op, a, result);
    } else if (op == BinaryOperation::Multiply) {
        if (b.lower == b.upper) { result = float_shifted_domains(left_domains, host.output, op, b, result); }
        if (a.lower == a.upper) { result = float_shifted_domains(right_domains, host.output, op, a, result); }
        result = float_multiplied_domains(left_domains, right_domains, host, result);
        result = float_multiplied_domains(right_domains, left_domains, host, result);
    } else if (op == BinaryOperation::Divide && b.lower > 0.0f64) {
        result = float_divided_domains(left_domains, right_domains, host.output, a.upper, result);
    }
    return result;
}
