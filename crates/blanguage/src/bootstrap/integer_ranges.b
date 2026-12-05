module bootstrap.integer_ranges;
import bootstrap.known_bits;
import codec.scalar_ranges;
import bootstrap.scalar_values;

IntegerWide range_unsigned(u64 value) on cpu {return IntegerWide(value,0u64);}
IntegerWide range_signed(i64 value) on cpu {return IntegerWide(u64(value),value<i64(0) ? 18446744073709551615u64 : 0u64);}
IntegerWide range_add(IntegerWide a,IntegerWide b) on compute {
 u64 low=a.low+b.low;return IntegerWide(low,a.high+b.high+u64(low<a.low));
}
IntegerWide range_subtract(IntegerWide a,IntegerWide b) on compute {
 return IntegerWide(a.low-b.low,a.high-b.high-u64(a.low<b.low));
}
IntegerWide range_negate(IntegerWide value) on compute {
 u64 low=0u64-value.low;return IntegerWide(low,~value.high+u64(low==0u64));
}
bool range_less(IntegerWide a,IntegerWide b) on compute {
 i64 ah=i64(a.high);i64 bh=i64(b.high);return ah<bh || (ah==bh && a.low<b.low);
}
IntegerWide range_min(IntegerWide a,IntegerWide b) on compute {return range_less(a,b) ? a : b;}
IntegerWide range_max(IntegerWide a,IntegerWide b) on compute {return range_less(a,b) ? b : a;}
IntegerWideRange range_corners(IntegerWide a,IntegerWide b,IntegerWide c,IntegerWide d) on cpu {
 return IntegerWideRange(range_min(range_min(a,b),range_min(c,d)),range_max(range_max(a,b),range_max(c,d)));
}
u64 range_magnitude(i64 value) on cpu {return value<i64(0) ? 0u64-u64(value) : u64(value);}
IntegerWide range_product(u64 a,u64 b) on compute {
 u64 al=a&4294967295u64;u64 ah=a>>32u64;u64 bl=b&4294967295u64;u64 bh=b>>32u64;
 u64 low=al*bl;u64 middle=ah*bl+(low>>32u64);u64 high=middle>>32u64;
 middle=(middle&4294967295u64)+al*bh;
 return IntegerWide((middle<<32u64)|(low&4294967295u64),ah*bh+high+(middle>>32u64));
}
IntegerWide range_signed_product(i64 a,i64 b) on cpu {
 IntegerWide product=range_product(range_magnitude(a),range_magnitude(b));
 return (a<i64(0))!=(b<i64(0)) ? range_negate(product) : product;
}
IntegerWide range_shift(IntegerWide value,u32 count) on cpu {
 if(count==0){return value;}
 return IntegerWide(value.low<<u64(count),(value.high<<u64(count))|(value.low>>u64(64-count)));
}
IntegerWide range_quotient(i64 left,i64 right) on cpu requires nonzero(right) {
 u64 numerator=range_magnitude(left);u64 denominator;
 if(right<i64(0)){denominator=0u64-u64(right);}else{denominator=u64(right);}
 IntegerWide result=range_unsigned(numerator/denominator);
 return (left<i64(0))!=(right<i64(0)) ? range_negate(result) : result;
}
IntegerRangePieces range_single(u64 lower,u64 upper) on cpu {return IntegerRangePieces(BitRange(lower,upper),BitRange(0u64,0u64),1);}
extern "C" IntegerRangePieces integer_range_project(u32 width,u64 bias,IntegerWide lower,IntegerWide upper) on cpu {
 u64 mask=truncate(18446744073709551615u64,width);IntegerWide distance=range_subtract(upper,lower);
 if(distance.high!=0u64 || distance.low>=mask){return range_single(0u64,mask);}
 u64 a=(lower.low&mask)^bias;u64 b=(upper.low&mask)^bias;
 IntegerWide offset=range_unsigned(bias);IntegerWide first=range_add(lower,offset);IntegerWide last=range_add(upper,offset);
 if(first.high==last.high && (first.low&~mask)==(last.low&~mask)){return range_single(a,b);}
 return IntegerRangePieces(BitRange(0u64,b),BitRange(a,mask),2);
}
IntegerWide range_number(u32 width,u32 signed,u64 ordered) on cpu {
 if(signed!=0){return range_signed(signed_value(ordered^(1u64<<u64(width-1)),width));}
 return range_unsigned(ordered);
}
extern "C" IntegerRangePieces integer_range_cast(u32 source_width,u32 source_signed,u32 target_width,u64 target_bias,BitRange value) on cpu {
 return integer_range_project(target_width,target_bias,range_number(source_width,source_signed,value.lower),range_number(source_width,source_signed,value.upper));
}
u64 tile_residue_prefix(u64 end,u64 period,u64 first,u64 last) on cpu requires nonzero(period) {
    u64 tail=min(end%period,last+1u64);
    return end/period*(last-first+1u64)+tail-min(first,tail);
}

extern "C" TileNonzeroBound tile_nonzero_bound(address context,u32 width,u32 maximum,
    cfn<TileLane,address> next_lane,cfn<TileResidue,address> next_residue) on cpu
    requires nonzero(next_lane) requires nonzero(next_residue) {
    u64 limit=u64(min(width,maximum))-1u64;
    TileNonzeroBound bound=TileNonzeroBound(0,maximum);
    while(true){
        TileLane lane=next_lane(context);
        if(lane.present==0){return bound;}
        u64 lower=u64(lane.lower);
        u64 upper=min(u64(lane.upper),limit);
        if(lower>upper){return TileNonzeroBound(1,0);}
        u32 population=u32(upper-lower+1u64);
        while(true){
            TileResidue residue=next_residue(context);
            u64 period=residue.period;
            if(period==0u64){break;}
            u64 first=u64(residue.first);
            u64 last=min(u64(residue.last),period-1u64);
            if(first>last){return TileNonzeroBound(1,0);}
            u64 selected=tile_residue_prefix(upper+1u64,period,first,last)
                -tile_residue_prefix(lower,period,first,last);
            population=min(population,u32(selected));
            if(population==0){return TileNonzeroBound(1,0);}
        }
        bound=TileNonzeroBound(1,min(bound.value,population));
    }
}

extern "C" IntegerRangePieces integer_range_tile_sum(u32 width,u32 signed,BitRange values,TileSumLanes lanes) on cpu {
    u64 minimum=u64(lanes.minimum);
    u64 maximum=u64(lanes.maximum);
    if(lanes.has_nonzero!=0){maximum=min(maximum,u64(lanes.nonzero));}

    u64 bias=0u64;
    IntegerWide lower;
    IntegerWide upper;
    if(signed!=0){
        bias=1u64<<u64(width-1);
        i64 first=signed_value(values.lower^bias,width);
        i64 last=signed_value(values.upper^bias,width);
        lower=range_signed_product(first,i64(first<i64(0)?maximum:minimum));
        upper=range_signed_product(last,i64(last<i64(0)?minimum:maximum));
    }else{
        lower=range_product(values.lower,minimum);
        upper=range_product(values.upper,maximum);
    }
    if(range_less(upper,lower)){return IntegerRangePieces(BitRange(0u64,0u64),BitRange(0u64,0u64),0);}
    return integer_range_project(width,bias,lower,upper);
}
extern "C" IntegerRangePieces integer_range_unary(IntegerRangeUnary operation,u32 width,u32 signed,BitRange value) on cpu {
 u64 mask=truncate(18446744073709551615u64,width);u64 bias=signed!=0 ? 1u64<<u64(width-1) : 0u64;
 if(operation==IntegerRangeUnary::BitNot){return range_single((~value.upper)&mask,(~value.lower)&mask);}
 return integer_range_project(width,bias,range_negate(range_number(width,signed,value.upper)),range_negate(range_number(width,signed,value.lower)));
}
extern "C" IntegerRangePieces integer_range_counts(u32 width,u64 bias,BitRange value) on cpu {
 u64 mask=u64(width-1);if(value.upper-value.lower>=mask){return range_single(bias,bias|mask);}
 u64 a=value.lower&mask;u64 b=value.upper&mask;
 if(a<=b){return range_single(bias|a,bias|b);}
 return IntegerRangePieces(BitRange(bias,bias|b),BitRange(bias|a,bias|mask),2);
}
IntegerWideRange range_signed_arithmetic(IntegerRangeOperation operation,u32 width,BitRange left,BitRange right) on cpu {
 u64 bias=1u64<<u64(width-1);i64 al=signed_value(left.lower^bias,width);i64 ah=signed_value(left.upper^bias,width);
 i64 bl=signed_value(right.lower^bias,width);i64 bh=signed_value(right.upper^bias,width);
 if(operation==IntegerRangeOperation::Minimum){return IntegerWideRange(range_signed(min(al,bl)),range_signed(min(ah,bh)));}
 if(operation==IntegerRangeOperation::Maximum){return IntegerWideRange(range_signed(max(al,bl)),range_signed(max(ah,bh)));}
 if(operation==IntegerRangeOperation::Add){return IntegerWideRange(range_add(range_signed(al),range_signed(bl)),range_add(range_signed(ah),range_signed(bh)));}
 if(operation==IntegerRangeOperation::Subtract){return IntegerWideRange(range_subtract(range_signed(al),range_signed(bh)),range_subtract(range_signed(ah),range_signed(bl)));}
 if(operation==IntegerRangeOperation::Multiply){return range_corners(range_signed_product(al,bl),range_signed_product(al,bh),range_signed_product(ah,bl),range_signed_product(ah,bh));}
 if(operation==IntegerRangeOperation::Divide || operation==IntegerRangeOperation::Remainder){
  if(bl!=i64(0) && bh!=i64(0) && (bl<i64(0))==(bh<i64(0))){
   if(operation==IntegerRangeOperation::Divide){return range_corners(range_quotient(al,bl),range_quotient(al,bh),range_quotient(ah,bl),range_quotient(ah,bh));}
   u64 maximum=max(range_magnitude(bl),range_magnitude(bh))-1u64;
   return IntegerWideRange(range_signed(max(min(al,i64(0)),-i64(maximum))),range_signed(min(max(ah,i64(0)),i64(maximum))));
  }
  return IntegerWideRange(range_signed(-i64(1u64<<u64(width-1))),range_signed(i64((1u64<<u64(width-1))-1u64)));
 }
 if(operation==IntegerRangeOperation::ShiftRight){return range_corners(range_signed(al>>bl),range_signed(al>>bh),range_signed(ah>>bl),range_signed(ah>>bh));}
 return range_corners(range_shift(range_signed(al),u32(bl)),range_shift(range_signed(al),u32(bh)),range_shift(range_signed(ah),u32(bl)),range_shift(range_signed(ah),u32(bh)));
}
IntegerWideRange range_unsigned_arithmetic(IntegerRangeOperation operation,u32 width,BitRange left,BitRange right) on cpu {
 u64 al=left.lower;u64 ah=left.upper;u64 bl=right.lower;u64 bh=right.upper;
 if(operation==IntegerRangeOperation::Minimum){return IntegerWideRange(range_unsigned(min(al,bl)),range_unsigned(min(ah,bh)));}
 if(operation==IntegerRangeOperation::Maximum){return IntegerWideRange(range_unsigned(max(al,bl)),range_unsigned(max(ah,bh)));}
 if(operation==IntegerRangeOperation::Add){return IntegerWideRange(range_add(range_unsigned(al),range_unsigned(bl)),range_add(range_unsigned(ah),range_unsigned(bh)));}
 if(operation==IntegerRangeOperation::Subtract){return IntegerWideRange(range_subtract(range_unsigned(al),range_unsigned(bh)),range_subtract(range_unsigned(ah),range_unsigned(bl)));}
 if(operation==IntegerRangeOperation::Multiply){return IntegerWideRange(range_product(al,bl),range_product(ah,bh));}
 if(operation==IntegerRangeOperation::Divide || operation==IntegerRangeOperation::Remainder){
  if(bl!=0u64 && bh!=0u64){
   if(operation==IntegerRangeOperation::Divide){return IntegerWideRange(range_unsigned(al/bh),range_unsigned(ah/bl));}
   return IntegerWideRange(range_unsigned(0u64),range_unsigned(min(ah,bh-1u64)));
  }
  return IntegerWideRange(range_unsigned(0u64),range_unsigned(truncate(18446744073709551615u64,width)));
 }
 if(operation==IntegerRangeOperation::ShiftRight){return IntegerWideRange(range_unsigned(al>>bh),range_unsigned(ah>>bl));}
 return IntegerWideRange(range_shift(range_unsigned(al),u32(bl)),range_shift(range_unsigned(ah),u32(bh)));
}
extern "C" IntegerRangePieces integer_range(IntegerRangeOperation operation,u32 width,u32 signed,BitRange left,BitRange right) on cpu {
 IntegerWideRange result;u64 bias=0u64;
 if(signed!=0){result=range_signed_arithmetic(operation,width,left,right);bias=1u64<<u64(width-1);}
 else{result=range_unsigned_arithmetic(operation,width,left,right);}
 return integer_range_project(width,bias,result.lower,result.upper);
}

bool integer_wide_unsigned_less(IntegerWide a,IntegerWide b) on compute {return a.high<b.high||(a.high==b.high&&a.low<b.low);}
IntegerWideChecked integer_wide_checked_add(IntegerWide a,IntegerWide b) on compute {
 IntegerWide value=range_add(a,b);u64 sign=a.high>>63u64;
 return IntegerWideChecked(sign!=(b.high>>63u64)||(value.high>>63u64)==sign ? 1 : 0,value);
}
IntegerWideChecked integer_wide_checked_multiply(IntegerWide a,IntegerWide b) on compute {
 u64 sa=a.high>>63u64;u64 sb=b.high>>63u64;
 IntegerWide x=sa!=0u64 ? range_negate(a) : a;IntegerWide y=sb!=0u64 ? range_negate(b) : b;
 IntegerWide p=range_product(x.low,y.low);IntegerWide first=range_product(x.low,y.high);
 IntegerWide second=range_product(x.high,y.low);IntegerWide last=range_product(x.high,y.high);
 u64 high=p.high+first.low;u32 overflow=high<p.high ? 1 : 0;
 u64 merged=high+second.low;if(merged<high||first.high!=0u64||second.high!=0u64||last.low!=0u64||last.high!=0u64){overflow=1;}
 IntegerWide magnitude=IntegerWide(p.low,merged);
 IntegerWide limit=sa!=sb ? IntegerWide(0u64,9223372036854775808u64) : IntegerWide(18446744073709551615u64,9223372036854775807u64);
 if(integer_wide_unsigned_less(limit,magnitude)){overflow=1;}
 return IntegerWideChecked(overflow==0 ? 1 : 0,sa!=sb ? range_negate(magnitude) : magnitude);
}
extern "C" CallIndexBinding bind_call_index(address context,address identity,CallIndexAffine affine,
    cfn<CallIndexInput,address,address> lookup) on cpu requires nonzero(lookup) {
    CallIndexInput input = lookup(context,identity);
    let symbolic = CallIndexBinding(input.has_identity != 0 ? CallIndexKind::Identity : CallIndexKind::Unbound,0u64);
    if (affine.present == 0 && input.has_identity != 0) { return symbolic; }
    if (input.count != 1u64 || input.lower != input.upper) { return symbolic; }
    if (affine.present == 0) { return CallIndexBinding(CallIndexKind::Constant,input.lower); }

    IntegerWideChecked product = integer_wide_checked_multiply(range_unsigned(input.lower),affine.scale);
    if (product.present == 0) { return CallIndexBinding(CallIndexKind::Unbound,0u64); }
    IntegerWideChecked value = integer_wide_checked_add(product.value,affine.offset);
    if (value.present == 0 || value.value.high != 0u64 || value.value.low > 4294967295u64) {
        return CallIndexBinding(CallIndexKind::Unbound,0u64);
    }
    return CallIndexBinding(CallIndexKind::Constant,value.value.low);
}

// Callers supply the nonzero magnitude of the original affine scale.
IntegerWideDivision integer_wide_unsigned_divide(IntegerWide numerator,IntegerWide denominator) on compute {
 if(numerator.high==0u64&&denominator.high==0u64&&denominator.low!=0u64){
  u64 quotient=numerator.low/denominator.low;
  return IntegerWideDivision(IntegerWide(quotient,0u64),IntegerWide(numerator.low-quotient*denominator.low,0u64));
 }
 IntegerWide quotient=IntegerWide(0u64,0u64);IntegerWide remainder=IntegerWide(0u64,0u64);u32 at=128;
 while(at!=0){at-=1;u64 bit=at>=64 ? ((numerator.high>>u64(at-64))&1u64) : ((numerator.low>>u64(at))&1u64);
  u64 carry=remainder.high>>63u64;remainder=IntegerWide((remainder.low<<1u64)|bit,(remainder.high<<1u64)|(remainder.low>>63u64));
  if(carry!=0u64||!integer_wide_unsigned_less(remainder,denominator)){
   remainder=range_subtract(remainder,denominator);if(at>=64){quotient.high|=1u64<<u64(at-64);}else{quotient.low|=1u64<<u64(at);}
  }
 }return IntegerWideDivision(quotient,remainder);
}


IntegerRelationLimit unavailable_integer_limit(IntegerRelationKind kind) on compute {
    let zero=IntegerWide(0u64,0u64);
    return IntegerRelationLimit(kind,zero,zero);
}

IntegerRelationLimit signed_quotient_numerator(IntegerWideRange quotient,IntegerWideRange divisor,IntegerWideRange scalar) on compute {
    let zero=IntegerWide(0u64,0u64);
    let one=IntegerWide(1u64,0u64);
    let low=range_max(divisor.lower,one);
    let high=divisor.upper;
    if(range_less(high,low)){return unavailable_integer_limit(IntegerRelationKind::Impossible);}

    let a=quotient.lower;
    let b=quotient.upper;
    IntegerWide first=integer_wide_checked_multiply(a,low).value;
    IntegerWide last=integer_wide_checked_multiply(a,high).value;
    if(!range_less(zero,a)){
        first=range_subtract(first,range_subtract(low,one));
        last=range_subtract(last,range_subtract(high,one));
    }
    let lower=range_max(range_min(first,last),scalar.lower);

    first=integer_wide_checked_multiply(b,low).value;
    last=integer_wide_checked_multiply(b,high).value;
    if(!range_less(b,zero)){
        first=range_add(first,range_subtract(low,one));
        last=range_add(last,range_subtract(high,one));
    }
    let upper=range_min(range_max(first,last),scalar.upper);
    return IntegerRelationLimit(range_less(upper,lower) ? IntegerRelationKind::Impossible : IntegerRelationKind::Tighten,lower,upper);
}

IntegerWideRange negate_relation_range(IntegerWideRange value) on compute {
    return IntegerWideRange(range_negate(value.upper),range_negate(value.lower));
}

IntegerRelationLimit join_relation_limits(IntegerRelationLimit first,IntegerRelationLimit second) on compute {
    if (first.kind==IntegerRelationKind::Impossible) { return second; }
    if (second.kind==IntegerRelationKind::Impossible) { return first; }
    return IntegerRelationLimit(IntegerRelationKind::Tighten,range_min(first.lower,second.lower),range_max(first.upper,second.upper));
}

IntegerRelationLimit integer_quotient_limit(IntegerWideRange quotient,IntegerWideRange divisor,IntegerWideRange scalar,bool signed) on compute {
    let one=IntegerWide(1u64,0u64);
    if (!signed) {
        let first=range_max(divisor.lower,one);
        if (integer_wide_unsigned_less(divisor.upper,first)) {
            return unavailable_integer_limit(IntegerRelationKind::Impossible);
        }
        let lower=range_product(quotient.lower.low,first.low);
        let upper=range_subtract(range_add(range_product(quotient.upper.low,divisor.upper.low),divisor.upper),one);
        if (integer_wide_unsigned_less(scalar.upper,lower)) {
            return unavailable_integer_limit(IntegerRelationKind::Impossible);
        }
        return IntegerRelationLimit(IntegerRelationKind::Tighten,lower,
            integer_wide_unsigned_less(scalar.upper,upper) ? scalar.upper : upper);
    }

    let positive=signed_quotient_numerator(quotient,divisor,scalar);
    let negative=signed_quotient_numerator(negate_relation_range(quotient),negate_relation_range(divisor),scalar);
    IntegerRelationLimit result=join_relation_limits(positive,negative);
    let minus_one=range_negate(one);
    if (!range_less(scalar.lower,quotient.lower)&&!range_less(quotient.upper,scalar.lower)
        &&!range_less(minus_one,divisor.lower)&&!range_less(divisor.upper,minus_one)) {
        if (result.kind!=IntegerRelationKind::Impossible) { result.lower=scalar.lower; }
        else { result=IntegerRelationLimit(IntegerRelationKind::Tighten,scalar.lower,scalar.lower); }
    }
    return result;
}

IntegerRelationLimit integer_affine_limit(IntegerWide scale,IntegerWide offset,IntegerWideRange scalar) on compute {
    let zero=IntegerWide(0u64,0u64);
    let one=IntegerWide(1u64,0u64);
    let negative_offset=range_less(offset,zero);
    let positive_offset=range_less(zero,offset);
    let positive_scale=range_less(zero,scale);
    let magnitude=negative_offset ? range_negate(offset) : offset;
    let divisor=positive_scale ? scale : range_negate(scale);
    let divided=integer_wide_unsigned_divide(magnitude,divisor);
    let remainder=divided.remainder;
    let rounded=remainder.low!=0u64||remainder.high!=0u64 ? range_add(divided.quotient,one) : divided.quotient;
    let negative_limit=range_negate(scalar.lower);
    if (positive_scale) {
        if (positive_offset) {
            if (integer_wide_unsigned_less(negative_limit,rounded)) {
                return unavailable_integer_limit(IntegerRelationKind::Impossible);
            }
            return IntegerRelationLimit(IntegerRelationKind::Tighten,scalar.lower,range_negate(rounded));
        }
        if (!integer_wide_unsigned_less(divided.quotient,scalar.upper)) {
            return unavailable_integer_limit(IntegerRelationKind::Unchanged);
        }
        return IntegerRelationLimit(IntegerRelationKind::Tighten,scalar.lower,divided.quotient);
    }
    if (!negative_offset) {
        if (integer_wide_unsigned_less(scalar.upper,rounded)) {
            return unavailable_integer_limit(IntegerRelationKind::Impossible);
        }
        return IntegerRelationLimit(IntegerRelationKind::Tighten,rounded,scalar.upper);
    }
    if (!integer_wide_unsigned_less(divided.quotient,negative_limit)) {
        return unavailable_integer_limit(IntegerRelationKind::Unchanged);
    }
    return IntegerRelationLimit(IntegerRelationKind::Tighten,range_negate(divided.quotient),scalar.upper);
}

IntegerRangePieces binary_range_pair(IntegerBinaryProof proof, BitRange left, BitRange right) on cpu {
    IntegerRangeOperation op = proof.operation;
    BitRange empty = BitRange(1u64, 0u64);
    if (op == IntegerRangeOperation::BitAnd || op == IntegerRangeOperation::BitOr
        || op == IntegerRangeOperation::BitXor) {
        IntegerBitwise operation = op == IntegerRangeOperation::BitAnd ? IntegerBitwise::And
            : op == IntegerRangeOperation::BitOr ? IntegerBitwise::Or : IntegerBitwise::Xor;
        return IntegerRangePieces(integer_bitwise_range(operation, proof.width, proof.bias, left, right),
            empty, 1);
    }
    if (op == IntegerRangeOperation::Unknown) {
        return IntegerRangePieces(BitRange(0u64, proof.mask), empty, 1);
    }
    return integer_range(op, proof.width, proof.signed, left, right);
}

IntegerRangeOperation computed_operation(u32 operation) on cpu {
    if (operation == 0) { return IntegerRangeOperation::Add; }
    if (operation == 1) { return IntegerRangeOperation::Subtract; }
    if (operation == 2) { return IntegerRangeOperation::Multiply; }
    if (operation == 3) { return IntegerRangeOperation::Divide; }
    if (operation == 4) { return IntegerRangeOperation::Remainder; }
    if (operation == 5) { return IntegerRangeOperation::BitAnd; }
    if (operation == 6) { return IntegerRangeOperation::BitOr; }
    if (operation == 7) { return IntegerRangeOperation::BitXor; }
    if (operation == 8) { return IntegerRangeOperation::ShiftLeft; }
    return IntegerRangeOperation::ShiftRight;
}

IntegerBinaryProof computed_proof(u32 opcode, ComputedIntegerType scalar) on cpu {
    return IntegerBinaryProof(computed_operation(opcode), scalar.width, scalar.signed, 0,
        scalar.bias, scalar.mask, 0u64, scalar.bias, scalar.width, 0, 0);
}

bool counted_shift(IntegerRangeOperation operation) on cpu {
    return operation == IntegerRangeOperation::ShiftLeft || operation == IntegerRangeOperation::ShiftRight;
}

BitRange include_clipped_hull(BitRange hull, BitRange range, BitRange limit) on cpu {
    BitRange clipped = BitRange(max(range.lower, limit.lower), min(range.upper, limit.upper));
    if (clipped.lower > clipped.upper) { return hull; }
    if (hull.lower > hull.upper) { return clipped; }
    return BitRange(min(hull.lower, clipped.lower), max(hull.upper, clipped.upper));
}

BitRange computed_range_hull(u32 operation, ComputedIntegerType scalar, BitRange left,
    BitRange right, BitRange limit) on cpu {
    BitRange hull = BitRange(1u64, 0u64);
    if (left.lower > left.upper || right.lower > right.upper) { return hull; }
    IntegerBinaryProof plan = computed_proof(operation, scalar);
    IntegerRangePieces operands = counted_shift(plan.operation)
        ? integer_range_counts(plan.width, plan.bias, right)
        : IntegerRangePieces(right, hull, 1);
    for (part in 0..operands.count) {
        BitRange rhs = part == 0 ? operands.first : operands.second;
        IntegerRangePieces result = binary_range_pair(plan, left, rhs);
        if (result.count != 0) { hull = include_clipped_hull(hull, result.first, limit); }
        if (result.count == 2) { hull = include_clipped_hull(hull, result.second, limit); }
    }
    return hull;
}

