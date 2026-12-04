module bootstrap.float_ranges;
import bootstrap.scalar_values;
import bootstrap.fact_key;
import codec.builtin_type;
import codec.scalar_ranges;

u64 fp_sign(u32 width) on cpu {return 1u64<<(u64(width)-1u64);}
f64 fp_power(i32 exponent) on cpu {return bitcast_f64(u64(exponent+1023)<<52u64);}
f64 fp_normal(u32 width) on cpu {return width==32 ? fp_power(-126) : bitcast_f64(0x0010000000000000u64);}
f64 fp_maximum(u32 width) on cpu {return bitcast_f64(width==32 ? 0x47efffffe0000000u64 : 0x7fefffffffffffffu64);}
f64 fp_abs(f64 value) on cpu {return bitcast_f64(bitcast_u64(value)&0x7fffffffffffffffu64);}
bool fp_finite(f64 value) on cpu {return (bitcast_u64(value)&0x7ff0000000000000u64)!=0x7ff0000000000000u64;}
f64 fp_min(f64 left,f64 right) on cpu {return left<right ? left : right;}
f64 fp_max(f64 left,f64 right) on cpu {return left>right ? left : right;}
f64 fp_next(f64 value,u32 up) on cpu {
    u64 raw=bitcast_u64(value);u64 magnitude=raw&0x7fffffffffffffffu64;
    if(magnitude>0x7ff0000000000000u64){return value;}
    if(up!=0){
        if(raw==0x7ff0000000000000u64){return value;}
        if(magnitude==0u64){return bitcast_f64(1u64);}
        return bitcast_f64((raw&0x8000000000000000u64)==0u64 ? raw+1u64 : raw-1u64);
    }
    if(raw==0xfff0000000000000u64){return value;}
    if(magnitude==0u64){return bitcast_f64(0x8000000000000001u64);}
    return bitcast_f64((raw&0x8000000000000000u64)==0u64 ? raw-1u64 : raw+1u64);
}
f64 fp_next_scalar(u32 width,f64 value,u32 up) on cpu {
    if(width==64){return fp_next(value,up);}
    u32 raw=bitcast_u32(f32(value));u32 magnitude=raw&0x7fffffffu;
    if(magnitude>0x7f800000u){return value;}
    if(up!=0){
        if(raw==0x7f800000u){return value;}
        if(magnitude==0u){return f64(bitcast_f32(1u));}
        return f64(bitcast_f32((raw&0x80000000u)==0u ? raw+1u : raw-1u));
    }
    if(raw==0xff800000u){return value;}
    if(magnitude==0u){return f64(bitcast_f32(0x80000001u));}
    return f64(bitcast_f32((raw&0x80000000u)==0u ? raw-1u : raw+1u));
}
f64 fp_truncated(f64 value) on cpu {
    u64 raw=bitcast_u64(value);u64 exponent=(raw>>52u64)&2047u64;
    if(exponent<1023u64){return bitcast_f64(raw&0x8000000000000000u64);}
    if(exponent>=1075u64){return value;}
    u64 count=1075u64-exponent;
    return bitcast_f64(raw&~((1u64<<count)-1u64));
}
f64 fp_floor(f64 value) on cpu {f64 whole=fp_truncated(value);return whole>value ? whole-1.0f64 : whole;}
f64 fp_ceil(f64 value) on cpu {f64 whole=fp_truncated(value);return whole<value ? whole+1.0f64 : whole;}
u64 fp_raw(u32 width,f64 value) on cpu {return width==32 ? u64(bitcast_u32(f32(value))) : bitcast_u64(value);}
FloatRange fp_unknown() on cpu {return FloatRange(0u64,0u64,0);}
FloatRange fp_empty() on cpu {return FloatRange(0u64,0u64,2);}
extern "C" u64 float_order(u32 width,u64 value) on cpu {
    u64 sign=fp_sign(width);return (value&sign)==0u64 ? value^sign : (~value)&truncate(0xffffffffffffffffu64,width);
}
extern "C" u64 float_bits(u32 width,u64 value) on cpu {
    u64 sign=fp_sign(width);return (value&sign)==0u64 ? (~value)&truncate(0xffffffffffffffffu64,width) : value^sign;
}
extern "C" f64 float_number(u32 width,u64 value) on cpu {return floating_value(float_bits(width,value),width);}

FloatInterval float_finite(u32 width,BitRange range) on cpu {
    if(range.lower>range.upper){return FloatInterval(0.0f64,0.0f64,0);}
    f64 lower=float_number(width,range.lower);f64 upper=float_number(width,range.upper);
    if(!fp_finite(lower)||!fp_finite(upper)){return FloatInterval(0.0f64,0.0f64,0);}
    f64 normal=fp_normal(width);
    if(lower>0.0f64&&lower<normal){lower=0.0f64;}
    if(upper<0.0f64&&upper>-normal){upper=0.0f64;}
    return FloatInterval(lower,upper,1);
}
extern "C" f64 float_rounded(u32 width,f64 value,u32 lower) on cpu {
    if(width==64){return value;}
    f64 converted=f64(f32(value));
    if(lower!=0&&converted>value){return fp_next_scalar(32,converted,0);}
    if(lower==0&&converted<value){return fp_next_scalar(32,converted,1);}
    return converted;
}
extern "C" f64 float_sum_bound(u32 width,f64 left,f64 right,u32 lower) on cpu {
    f64 sum=left+right;f64 back=sum-left;
    f64 tail=(left-(sum-back))+(right-back);f64 value=sum;
    if(lower!=0&&tail<0.0f64){value=fp_next(sum,0);}
    else if(lower==0&&tail>0.0f64){value=fp_next(sum,1);}
    return float_rounded(width,value,lower);
}
extern "C" FloatRange float_interval(u32 width,f64 low,f64 high) on cpu {
    f64 lower=float_rounded(width,low,1);f64 upper=float_rounded(width,high,0);
    if(!fp_finite(lower)||!fp_finite(upper)||lower>upper){return fp_unknown();}
    f64 normal=fp_normal(width);
    if(lower>0.0f64&&lower<normal){lower=0.0f64;}
    if(upper<0.0f64&&upper>-normal){upper=0.0f64;}
    if(lower==0.0f64){lower=bitcast_f64(0x8000000000000000u64);}
    if(upper==0.0f64){upper=0.0f64;}
    return FloatRange(float_order(width,fp_raw(width,lower)),float_order(width,fp_raw(width,upper)),1);
}
// Float fact endpoints already use the unsigned IEEE order. Keep the original
// outward subnormal bounds and compare signed zeros at the same position.
BitRange comparison_interval(BitRange range,u64 first,u64 last,u64 zero,u64 normal) on compute {
    u64 lower=max(range.lower,first);
    u64 upper=min(range.upper,last);
    if(lower>upper){return BitRange(lower,upper);}
    if(lower>=zero-1u64&&lower<zero+normal){lower=zero;}
    if(upper>zero-normal-1u64&&upper<=zero){upper=zero;}
    return BitRange(lower,upper);
}

u32 float_comparison_possible(ComparisonKind operation,u32 width,BitRange left,BitRange right,u32 truth_code) on compute {
    if(left.lower>left.upper||right.lower>right.upper){return 0;}
    u64 zero=width==32 ? 0x80000000u64 : 0x8000000000000000u64;
    u64 infinity=width==32 ? 0x7f800000u64 : 0x7ff0000000000000u64;
    u64 normal=width==32 ? 0x00800000u64 : 0x0010000000000000u64;
    u64 first=zero-infinity-1u64;
    u64 last=zero+infinity;
    bool nan=left.lower<first||left.upper>last||right.lower<first||right.upper>last;
    bool truth=truth_code!=0;
    if(nan&&truth==(operation==ComparisonKind::NotEqual)){return 1;}
    BitRange a=comparison_interval(left,first,last,zero,normal);
    BitRange b=comparison_interval(right,first,last,zero,normal);
    if(a.lower>a.upper||b.lower>b.upper){return 0;}
    bool possible=false;
    if(operation==ComparisonKind::Less){possible=truth ? a.lower<b.upper : a.upper>=b.lower;}
    else if(operation==ComparisonKind::LessEqual){possible=truth ? a.lower<=b.upper : a.upper>b.lower;}
    else if(operation==ComparisonKind::Greater){possible=truth ? a.upper>b.lower : a.lower<=b.upper;}
    else if(operation==ComparisonKind::GreaterEqual){possible=truth ? a.upper>=b.lower : a.lower<b.upper;}
    else if(truth==(operation==ComparisonKind::Equal)){possible=a.lower<=b.upper&&b.lower<=a.upper;}
    else {possible=a.lower!=a.upper||b.lower!=b.upper||a.lower!=b.lower;}
    return possible ? 1 : 0;
}

i32 fp_integer_relation(f64 converted,u64 magnitude,bool negative) on cpu {
    u64 raw=bitcast_u64(converted)&0x7fffffffffffffffu64;
    u64 exponent=(raw>>52u64)&2047u64;u64 actual=0u64;i32 relation=i32(0);
    if(exponent>=1087u64){relation=i32(1);}
    else {
        if(exponent>=1023u64){
            u64 significand=(raw&0x000fffffffffffffu64)|0x0010000000000000u64;
            actual=exponent>=1075u64 ? significand<<(exponent-1075u64) : significand>>(1075u64-exponent);
        }
        relation=actual>magnitude ? i32(1) : (actual<magnitude ? i32(-1) : i32(0));
    }
    return negative ? -relation : relation;
}
f64 fp_integer_endpoint(ScalarEncoding source,u32 width,u64 ordered,u32 lower) on cpu {
    bool signed=source.kind==ScalarKind::Signed;u64 bias=signed ? fp_sign(source.width) : 0u64;u64 raw=ordered^bias;
    bool negative=signed&&(raw&bias)!=0u64;u64 magnitude=raw;
    if(negative){magnitude=0u64-u64(signed_value(raw,source.width));}
    f64 result=floating_value(cast_to_float(source,width,raw),width);
    i32 relation=fp_integer_relation(result,magnitude,negative);
    if(lower!=0&&relation>0){return fp_next_scalar(width,result,0);}
    if(lower==0&&relation<0){return fp_next_scalar(width,result,1);}
    return result;
}

f64 float_add_up(f64 left,f64 right) on cpu {return float_sum_bound(64,left,right,0);}
f64 float_multiply_up(f64 left,f64 right) on cpu {f64 product=left*right;return left==0.0f64||right==0.0f64 ? product : fp_next(product,1);}
f64 float_divide_up(f64 left,f64 right) on cpu {f64 quotient=left/right;return left==0.0f64 ? quotient : fp_next(quotient,1);}
f64 fp_min_four(f64 a,f64 b,f64 c,f64 d) on cpu {return fp_min(fp_min(fp_min(a,b),c),d);}
f64 fp_max_four(f64 a,f64 b,f64 c,f64 d) on cpu {return fp_max(fp_max(fp_max(a,b),c),d);}

f64 float_conversion_error(u64 upper) on cpu {return upper<=16777216u64 ? 0.0f64 : fp_power(-23);}
