module bootstrap.scalar_fold;
import bootstrap.proof_range_storage;
import bootstrap.integer_ranges;
import bootstrap.float_ranges;
import bootstrap.known_bits;
import bootstrap.scalar_values;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.ordered_tree;
import codec.scalar_ranges;

BitRange fp_converted(u32 width, u64 lower, u64 upper, bool source_float) on cpu {
    u64 a = source_float ? float_bits(width,lower) : float_order(width,lower);
    u64 b = source_float ? float_bits(width,upper) : float_order(width,upper);
    return a < b ? BitRange(a,b) : BitRange(b,a);
}

extern "C" void proof_bitcast_component(u32 target_code, address records, u64 count,
    u32 nonzero, address output) on cpu {
    ScalarEncoding target = scalar_encoding(target_code);
    bool source_float = target.kind != ScalarKind::Float;
    u32 width = target.width;
    u64 maximum = truncate(18446744073709551615u64, width);
    u64 minimum = source_float ? 0u64 : u64(nonzero);
    u64 sign = fp_sign(width);
    u64 index = 0u64;
    while (index < count) {
        BitRange input = proof_range_side(address_of(records), 0, index);
        u64 lower = max(input.lower, minimum);
        u64 upper = min(input.upper, maximum);
        u64 low_upper = min(upper, sign - 1u64);
        u64 high_lower = max(lower, sign);
        if (lower <= low_upper) {
            proof_range_push(output, fp_converted(width, lower, low_upper, source_float));
        }
        if (high_lower <= upper) {
            proof_range_push(output, fp_converted(width, high_lower, upper, source_float));
        }
        index += 1u64;
    }
    proof_range_finish(output, unsafe_position<ProofRangeStorage>(output).count);
}

// Compare an integer's rounded floating value without introducing an i128 ABI.
// The original integer magnitude is at most u64::MAX; exponent 64 denotes 2^64.
InternalUpper next_cast_upper(address domains, address cursor, u8 scalar) on cpu {
    address key = domain_tree_next(domains, cursor, 0);
    while (key != address()) {
        InternalUpper relation = inspect_cast_upper(key, scalar);
        if (relation.present != 0) { return relation; }
        key = domain_tree_next(domains, cursor, 0);
    }
    return InternalUpper(address(),0,0);
}

void insert_floating_bound(address tree, address origin, u8 scalar, BitRange range,
    f64 scale, f64 offset, f64 reciprocal, bool upper) on cpu {
    IndexDomainKey key = floating_bound_key(origin, scalar, range.lower, range.upper,
        bitcast_u64(scale), bitcast_u64(offset), bitcast_u64(reciprocal), upper);
    domain_tree_insert(tree, unsafe_address(address_bits(address_of(key))));
}

FloatRange float_cast_range(ScalarEncoding source, ScalarEncoding target, u8 source_code, BitRange range,
    address domains, address origin, address context, cfn<address,address> output_domains) on cpu
    requires nonzero(output_domains) {
    bool integer = source.kind == ScalarKind::Unsigned || source.kind == ScalarKind::Signed;
    if (integer && target.kind == ScalarKind::Float) {
        if (range.lower > range.upper) { return fp_empty(); }
        if (source.kind == ScalarKind::Unsigned && target.width == 32) {
            address output = output_domains(context);
            insert_floating_bound(output, origin, source_code, range, 0.0f64, 0.0f64, 0.0f64, false);
            if (domains != address()) {
                FactCursor cursor = domain_tree_cursor(domains);
                InternalUpper relation = next_cast_upper(domains, address_of(cursor), source_code);
                if (relation.present != 0) {
                    f64 factor = 1.0f64 + float_conversion_error(range.upper);
                    u64 maximum = truncate(0xffffffffffffffffu64, source.width);
                    while (relation.present != 0) {
                        BitRange valid = BitRange(u64(relation.distance), maximum);
                        f64 offset = float_multiply_up(-f64(relation.distance), factor);
                        insert_floating_bound(output, relation.identity, source_code, valid, factor, offset, 0.0f64, true);
                        relation = next_cast_upper(domains, address_of(cursor), source_code);
                    }
                }
            }
        }
        return float_interval(target.width, fp_integer_endpoint(source, target.width, range.lower, 1),
            fp_integer_endpoint(source, target.width, range.upper, 0));
    }
    if(source.kind==ScalarKind::Float){
        FloatInterval finite=float_finite(source.width,range);if(finite.present==0){return fp_unknown();}
        if(target.kind==ScalarKind::Float){return float_interval(target.width,finite.lower,finite.upper);}
        if(target.kind==ScalarKind::Unsigned||target.kind==ScalarKind::Signed){
            ScalarEncoding floating_source=ScalarEncoding(ScalarKind::Float,64);
            FoldedCast lower=cast(floating_source,target,bitcast_u64(fp_truncated(finite.lower)));
            FoldedCast upper=cast(floating_source,target,bitcast_u64(fp_truncated(finite.upper)));
            if(lower.present!=0&&upper.present!=0){u64 bias=target.kind==ScalarKind::Signed ? fp_sign(target.width) : 0u64;return FloatRange(lower.bits^bias,upper.bits^bias,1);}
        }
    }
    return fp_unknown();
}
RangeSetProjection component_projection(ScalarEncoding scalar, ProofComponentInput input, bool nonzero) on cpu {
    u64 maximum = truncate(18446744073709551615u64, scalar.width);
    u64 zero = scalar.kind == ScalarKind::Signed ? fp_sign(scalar.width) : 0u64;
    u64 lower = 0u64;
    u64 upper = maximum;
    if (input.constant != 0) {
        lower = scalar.kind == ScalarKind::Float ? float_order(scalar.width, input.bits) : input.bits ^ zero;
        upper = min(lower, maximum);
    }
    return RangeSetProjection(lower, upper, zero, u32(nonzero && scalar.kind != ScalarKind::Float));
}

BitRange component_hull(ScalarEncoding scalar, ProofComponentInput input, bool nonzero) on cpu {
    address records = input.records;
    return proof_range_projected_hull(RangeRecords(records, input.count),
        component_projection(scalar, input, nonzero));
}

extern "C" bool proof_component_ranges(u32 scalar, ProofComponentInput input, bool nonzero, bool check_zero,
    address output) on cpu {
    ScalarEncoding encoding = scalar_encoding(scalar);
    if (encoding.kind == ScalarKind::Boolean) {
        proof_range_push(output, BitRange(0u64, 18446744073709551615u64));
        return false;
    }
    RangeSetProjection projection = component_projection(encoding, input, nonzero);
    address records = input.records;
    if (check_zero && encoding.kind != ScalarKind::Float) {
        return !range_set_project_contains(address_of(records), input.count, c_function(proof_range_side),
            output, c_function(proof_range_push), projection, projection.excluded);
    }
    range_set_project(address_of(records), input.count, c_function(proof_range_side),
        output, c_function(proof_range_push), projection);
    return false;
}

BitRange component_observation_bits(BitRange range, ScalarEncoding encoding, u64 zero) on cpu {
    if (encoding.kind == ScalarKind::Float) {
        return BitRange(float_bits(encoding.width, range.lower), float_bits(encoding.width, range.upper));
    }
    return BitRange(range.lower ^ zero, range.upper ^ zero);
}

extern "C" void proof_component_observation(u32 scalar, ProofComponentInput input, bool nonzero,
    address output, cfn<void,address,BitRange> append) on cpu requires nonzero(append) {
    ScalarEncoding encoding = scalar_encoding(scalar);
    if (encoding.kind == ScalarKind::Boolean) {
        append(output, BitRange(0u64, 18446744073709551615u64));
        return;
    }
    RangeSetProjection projection = component_projection(encoding, input, nonzero);
    RangeSetCursor cursor = RangeSetCursor(0u64, RangeSetNext(BitRange(0u64, 0u64), 0));
    address records = input.records;
    while (true) {
        RangeSetNext next = range_set_next(address_of(records), input.count, c_function(proof_range_side), projection, cursor);
        if (next.present == 0) { return; }
        IntegerRangePieces pieces = range_set_excluding(next.value, projection.excluded, projection.exclude);
        if (pieces.count != 0) { append(output, component_observation_bits(pieces.first, encoding, projection.excluded)); }
        if (pieces.count > 1) { append(output, component_observation_bits(pieces.second, encoding, projection.excluded)); }
    }
}

extern "C" BitRange range_set_hull(address input,u64 count,cfn<BitRange,address,u32,u64> get) on cpu requires nonzero(get) {
    if(count==0u64){return BitRange(1u64,0u64);}
    return BitRange(get(input,0,0u64).lower,get(input,0,count-1u64).upper);
}
extern "C" BitRange proof_range_hull(RangeRecords input) on cpu {
    return range_set_hull(input.records,input.count,c_function(proof_primary_range));
}
extern "C" bool range_set_contains(RangeRecords input,u64 value) on cpu {
    u64 index=0u64;
    while(index<input.count){
        BitRange range=proof_range_record(input.records,index);
        if(range.lower<=value&&value<=range.upper){return true;}
        index+=1u64;
    }
    return false;
}
extern "C" void range_set_union(address input,u64 left,u64 right,cfn<BitRange,address,u32,u64> get,address output,cfn<void,address,BitRange> push) on cpu
    requires nonzero(get) requires nonzero(push) {
    u64 i=0u64;u64 j=0u64;RangeSetNext pending=RangeSetNext(BitRange(0u64,0u64),0);
    while(i<left||j<right){
        BitRange value=BitRange(0u64,0u64);
        if(j==right){value=get(input,0,i);i+=1u64;}
        else if(i==left){value=get(input,1,j);j+=1u64;}
        else{
            BitRange a=get(input,0,i);BitRange b=get(input,1,j);
            if(!range_set_less(b,a)){value=a;i+=1u64;}else{value=b;j+=1u64;}
        }
        pending=range_set_accept(pending,value,output,push);
    }
    if(pending.present!=0){push(output,pending.value);}
}
struct RangeSetCursor { u64 index; RangeSetNext pending; };

RangeSetNext range_set_next(address input,u64 count,cfn<BitRange,address,u32,u64> get,
    read RangeSetProjection projection,inout RangeSetCursor cursor) on cpu requires nonzero(get) {
    while(cursor.index<count){
        BitRange range=get(input,0,cursor.index);
        cursor.index+=1u64;
        range.lower=max(range.lower,projection.lower);
        range.upper=min(range.upper,projection.upper);
        if(range.lower<=range.upper){
            if(cursor.pending.present==0){
                cursor.pending=RangeSetNext(range,1);
            }else if(range_set_joined(cursor.pending.value,range)){
                cursor.pending.value.upper=max(cursor.pending.value.upper,range.upper);
            }else{
                RangeSetNext previous=cursor.pending;
                cursor.pending=RangeSetNext(range,1);
                return previous;
            }
        }
    }
    RangeSetNext final_range=cursor.pending;
    cursor.pending.present=0;
    return final_range;
}

IntegerRangePieces range_set_excluding(BitRange range,u64 excluded,u32 exclude) on cpu {
    if(exclude==0||excluded<range.lower||excluded>range.upper){
        return range_single(range.lower,range.upper);
    }
    if(range.lower<excluded){
        if(excluded<range.upper){
            return IntegerRangePieces(BitRange(range.lower,excluded-1u64),BitRange(excluded+1u64,range.upper),2);
        }
        return range_single(range.lower,excluded-1u64);
    }
    if(excluded<range.upper){return range_single(excluded+1u64,range.upper);}
    return IntegerRangePieces(range,range,0);
}

void range_set_publish(BitRange range,address output,cfn<void,address,BitRange> push,u64 excluded,u32 exclude) on cpu
    requires nonzero(push) {
    IntegerRangePieces pieces=range_set_excluding(range,excluded,exclude);
    if(pieces.count!=0){push(output,pieces.first);}
    if(pieces.count>1){push(output,pieces.second);}
}

extern "C" void range_set_project(address input,u64 count,cfn<BitRange,address,u32,u64> get,address output,cfn<void,address,BitRange> push,RangeSetProjection projection) on cpu
    requires nonzero(get) requires nonzero(push) {
    RangeSetCursor cursor=RangeSetCursor(0u64,RangeSetNext(BitRange(0u64,0u64),0));
    while(true){
        RangeSetNext next=range_set_next(input,count,get,projection,cursor);
        if(next.present==0){return;}
        range_set_publish(next.value,output,push,projection.excluded,projection.exclude);
    }
}

extern "C" bool range_set_project_contains(address input,u64 count,cfn<BitRange,address,u32,u64> get,
    address output,cfn<void,address,BitRange> push,RangeSetProjection projection,u64 point) on cpu
    requires nonzero(get) requires nonzero(push) {
    RangeSetCursor cursor=RangeSetCursor(0u64,RangeSetNext(BitRange(0u64,0u64),0));
    bool admits_point=projection.exclude==0 || projection.excluded!=point;
    bool contains=false;
    while(true){
        RangeSetNext next=range_set_next(input,count,get,projection,cursor);
        if(next.present==0){return contains;}
        if(admits_point && next.value.lower<=point && point<=next.value.upper){contains=true;}
        range_set_publish(next.value,output,push,projection.excluded,projection.exclude);
    }
}

extern "C" BitRange range_set_projected_hull(address input,u64 count,cfn<BitRange,address,u32,u64> get,
    RangeSetProjection projection) on cpu requires nonzero(get) {
    RangeSetCursor cursor=RangeSetCursor(0u64,RangeSetNext(BitRange(0u64,0u64),0));
    BitRange hull=BitRange(1u64,0u64);
    bool present=false;
    while(true){
        RangeSetNext next=range_set_next(input,count,get,projection,cursor);
        if(next.present==0){return hull;}
        IntegerRangePieces pieces=range_set_excluding(next.value,projection.excluded,projection.exclude);
        if(pieces.count==0){continue;}
        if(!present){
            hull.lower=pieces.first.lower;
            present=true;
        }
        hull.upper=pieces.count>1?pieces.second.upper:pieces.first.upper;
    }
}

extern "C" BitRange proof_range_projected_hull(RangeRecords input,RangeSetProjection projection) on cpu {
    return range_set_projected_hull(input.records,input.count,c_function(proof_primary_range),projection);
}

extern "C" bool range_set_covers_projected(address input,u64 count,cfn<BitRange,address,u32,u64> get,
    RangeSetProjection projection,RangeSetRequirement requirement) on cpu
    requires nonzero(get) requires nonzero(requirement.interval) {
    RangeSetCursor cursor=RangeSetCursor(0u64,RangeSetNext(BitRange(0u64,0u64),0));
    while(true){
        RangeSetNext next=range_set_next(input,count,get,projection,cursor);
        if(next.present==0){return true;}
        IntegerRangePieces pieces=range_set_excluding(next.value,projection.excluded,projection.exclude);
        if(pieces.count==0){continue;}
        RangeQuery query=RangeQuery(requirement.order_bias,pieces.first,requirement.known,requirement.required);
        if(!covers_range(query,requirement.intervals,requirement.count,requirement.interval)){return false;}
        if(pieces.count>1){
            query.range=pieces.second;
            if(!covers_range(query,requirement.intervals,requirement.count,requirement.interval)){return false;}
        }
    }
}

extern "C" void range_set_restrict(RangeRecords input,address output,u64 lower,u64 upper) on cpu {
    range_set_project(input.records,input.count,c_function(proof_primary_range),
        output,c_function(proof_range_push),RangeSetProjection(lower,upper,0u64,0));
}

extern "C" KnownProofValue proof_known_value(u32 scalar_code, address ranges, u64 count,
        address condition, cfn<bool,address,u32> possible) on cpu requires nonzero(possible) {
    ScalarEncoding scalar = scalar_encoding(scalar_code);
    KnownProofValue unknown = KnownProofValue(0u64, KnownProofSource::Unknown);
    if (scalar.kind == ScalarKind::Float) { return unknown; }
    if (scalar.kind == ScalarKind::Boolean) {
        if (condition == address()) { return unknown; }
        bool no = possible(condition, 0);
        bool yes = possible(condition, 1);
        if (no == yes) { return unknown; }
        return KnownProofValue(u64(yes), KnownProofSource::BooleanCondition);
    }

    u64 mask = truncate(18446744073709551615u64, scalar.width);
    BitRange range = proof_range_projected_hull(RangeRecords(ranges, count),
        RangeSetProjection(0u64, mask, 0u64, 0));
    if (range.lower == range.upper) {
        u64 bias = scalar.kind == ScalarKind::Signed ? fp_sign(scalar.width) : 0u64;
        return KnownProofValue(range.lower ^ bias, KnownProofSource::SingletonRange);
    }
    if (condition != address() && !possible(condition, 1) && possible(condition, 0)) {
        return KnownProofValue(0u64, KnownProofSource::ZeroCondition);
    }
    return unknown;
}

extern "C" void range_set_without(RangeRecords input,address output,u64 value) on cpu {
    u64 index=0u64;
    while(index<input.count){
        range_set_publish(proof_range_record(input.records,index),output,c_function(proof_range_push),value,1);
        index+=1u64;
    }
}
u64 range_set_parts(address output,cfn<void,address,BitRange> push,IntegerRangePieces pieces) on cpu requires nonzero(push) {
    if(pieces.count!=0){push(output,pieces.first);}
    if(pieces.count>1){push(output,pieces.second);}
    return u64(pieces.count);
}
void loop_ranges(RangeInput input, address output, IntegerRangePieces operand,
    u32 nonzero, bool reflected) on cpu requires nonzero(input.get) {
    u64 count = 0u64;
    u64 index = 0u64;
    while (index < input.count) {
        BitRange value = input.get(input.values, index);
        if (reflected) {
            count += range_set_parts(output, c_function(proof_range_push),
                integer_range(IntegerRangeOperation::Subtract, 32, 0, operand.first, value));
        } else {
            BitRange clipped = BitRange(max(value.lower, u64(nonzero)), min(value.upper, 4294967295u64));
            if (clipped.lower <= clipped.upper) {
                count += range_set_parts(output, c_function(proof_range_push),
                    integer_range(IntegerRangeOperation::Add, 32, 0, clipped, operand.first));
                if (operand.count == 2) {
                    count += range_set_parts(output, c_function(proof_range_push),
                        integer_range(IntegerRangeOperation::Add, 32, 0, clipped, operand.second));
                }
            }
        }
        index += 1u64;
    }
    proof_range_finish(output, count);
}

extern "C" void loop_shift_ranges(RangeRecords input,address output,IntegerWide lower,IntegerWide upper,u32 nonzero) on cpu {
    loop_ranges(range_source(input), output, integer_range_project(32, 0u64, lower, upper), nonzero, false);
}

extern "C" void loop_reflect_ranges(RangeRecords input,address output,u32 amount) on cpu {
    loop_ranges(range_source(input), output, range_single(u64(amount), u64(amount)), 0, true);
}

RangeSetCastStep range_set_cast_step(RangeSetCastInfo query) on cpu {
    return RangeSetCastStep(query.source_width,query.source_signed,query.target_width,query.same,query.target_bias);
}

RangeSetProjection range_set_cast_projection(RangeSetCastInfo query) on cpu {
    return RangeSetProjection(0u64, query.source_mask, query.source_bias,
        query.source_integer!=0 ? query.nonzero : 0);
}

IntegerRangePieces range_set_cast_input(read RangeSetProjection projection,BitRange input) on cpu {
    BitRange clipped=BitRange(max(input.lower,projection.lower),min(input.upper,projection.upper));
    if(clipped.lower>clipped.upper){return IntegerRangePieces(clipped,clipped,0);}
    return range_set_excluding(clipped,projection.excluded,projection.exclude);
}

IntegerRangePieces range_set_cast_value(RangeSetCastStep step,BitRange range) on cpu {
    if(step.same!=0){return range_single(range.lower,range.upper);}
    return integer_range_cast(step.source_width,step.source_signed,step.target_width,step.target_bias,range);
}

BitRange range_set_cast_part(IntegerRangePieces pieces,u32 part) on cpu {
    return part==0 ? pieces.first : pieces.second;
}

u64 range_set_cast_emit(address input,u64 count,cfn<BitRange,address,u32,u64> get,
    address output,cfn<void,address,BitRange> push,RangeSetCastStep step,read RangeSetProjection projection) on cpu
    requires nonzero(get) requires nonzero(push) {
    u64 result=0u64;
    u64 index=0u64;
    while(index<count){
        IntegerRangePieces source=range_set_cast_input(projection,get(input,0,index));
        u32 part=0;
        while(part<source.count){
            result+=range_set_parts(output,push,range_set_cast_value(step,range_set_cast_part(source,part)));
            part+=1;
        }
        index+=1u64;
    }
    return result;
}

struct CastProofRanges { address output; u64 zero; u32 nonzero; };

extern "C" void push_cast_proof_range(address context, BitRange range) on cpu {
    CastProofRanges result = unsafe_position<CastProofRanges>(context);
    proof_range_push(result.output, range);
    if (result.nonzero != 0 && range.lower <= result.zero && result.zero <= range.upper) {
        result.nonzero = 0;
        unsafe_position<CastProofRanges>(context) = result;
    }
}

extern "C" CastEffect proof_cast_component(u32 source_code, u32 target_code,
    address records, u64 count, address output, u64 constant_bits, u32 has_constant, u32 nonzero,
    address domains, address origin, address context, cfn<address,address> output_domains) on cpu
    requires nonzero(output_domains) {
    ScalarEncoding source = scalar_encoding(source_code);
    ScalarEncoding target = scalar_encoding(target_code);
    bool source_integer = source.kind == ScalarKind::Unsigned || source.kind == ScalarKind::Signed;
    bool target_integer = target.kind == ScalarKind::Unsigned || target.kind == ScalarKind::Signed;
    u64 bias = target.kind == ScalarKind::Signed ? fp_sign(target.width) : 0u64;
    u64 source_bias = source.kind == ScalarKind::Signed ? fp_sign(source.width) : 0u64;
    u64 mask = truncate(18446744073709551615u64, source.width);
    u64 lower = 0u64;
    u64 upper = mask;
    if (has_constant != 0) {
        lower = source.kind == ScalarKind::Float ? float_order(source.width, constant_bits) : constant_bits ^ source_bias;
        upper = min(lower, mask);
    }
    RangeSetProjection projection = RangeSetProjection(lower, upper, source_bias, source_integer ? nonzero : 0);
    if (source_integer && target_integer) {
        bool widen_unsigned = source.kind == ScalarKind::Unsigned && target.kind == ScalarKind::Unsigned
            && target.width > source.width;
        RangeSetCastStep step = RangeSetCastStep(source.width, u32(source.kind == ScalarKind::Signed), target.width, 0, bias);
        CastProofRanges result = CastProofRanges(output, bias, 1);
        u64 emitted = range_set_cast_emit(address_of(records), count, c_function(proof_range_side),
            address_of(result), c_function(push_cast_proof_range), step, projection);
            proof_range_finish(output, emitted);
        CastOrigin identity = widen_unsigned ? CastOrigin::Preserve : CastOrigin::Relate;
        return CastEffect(identity, u32(source.width == 64 && target.width == 64),
            u32(target.width >= source.width), result.nonzero);
    }
    if (source.kind == ScalarKind::Boolean && target_integer) {
        proof_range_push(output, BitRange(bias, bias + 1u64));
    } else {
        BitRange hull = proof_range_projected_hull(RangeRecords(records,count), projection);
        FloatRange range = float_cast_range(source, target, u8(source_code), hull, domains, origin, context, output_domains);
        if (range.state == 1) {
            proof_range_push(output, BitRange(range.lower, range.upper));
        } else if (range.state == 0) {
            proof_range_push(output, BitRange(0u64, 18446744073709551615u64));
        }
    }
    return CastEffect(CastOrigin::Discard, 0, 0, 0);
}

u64 range_set_cast_tail(address output,cfn<void,address,BitRange> push,RangeSetCastStep second,
    RangeSetCastStep last,IntegerRangePieces first) on cpu requires nonzero(push) {
    // Each step receives intervals already bounded by the preceding target encoding.
    u64 result=0u64;
    u32 first_part=0;
    while(first_part<first.count){
        IntegerRangePieces middle=range_set_cast_value(second,range_set_cast_part(first,first_part));
        u32 middle_part=0;
        while(middle_part<middle.count){
            result+=range_set_parts(output,push,range_set_cast_value(last,range_set_cast_part(middle,middle_part)));
            middle_part+=1;
        }
        first_part+=1;
    }
    return result;
}

u64 range_set_cast_chain_emit(address input,u64 count,cfn<BitRange,address,u32,u64> get,
    address output,cfn<void,address,BitRange> push,RangeSetCastInfo first,RangeSetCastStep second,RangeSetCastStep last) on cpu
    requires nonzero(get) requires nonzero(push) {
    RangeSetCastStep step=range_set_cast_step(first);
    RangeSetProjection projection=range_set_cast_projection(first);
    if(second.same!=0 && last.same!=0){return range_set_cast_emit(input,count,get,output,push,step,projection);}
    u64 result=0u64;
    u64 index=0u64;
    while(index<count){
        IntegerRangePieces source=range_set_cast_input(projection,get(input,0,index));
        u32 part=0;
        while(part<source.count){
            IntegerRangePieces first_value=range_set_cast_value(step,range_set_cast_part(source,part));
            result+=range_set_cast_tail(output,push,second,last,first_value);
            part+=1;
        }
        index+=1u64;
    }
    return result;
}

extern "C" void range_set_cast(RangeRecords input,address output,RangeCastChain chain) on cpu {
    RangeSetCastInfo first=cast_info(chain.source,chain.low,chain.nonzero);
    RangeSetCastStep second=cast_step(chain.low,chain.extended);
    RangeSetCastStep last=cast_step(chain.extended,chain.target);
    u64 count=range_set_cast_chain_emit(input.records,input.count,c_function(proof_primary_range),
        output,c_function(proof_range_push),first,second,last);
    if(first.same==0 || second.same==0 || last.same==0){
        proof_range_finish(output,count);
    }
}

struct RangeSetCastObservation { u64 point; RangeSetCastSummary summary; };

extern "C" void observe_cast_range(address output,BitRange piece) on cpu {
    RangeSetCastObservation observation=unsafe_position<RangeSetCastObservation>(output);
    observation.summary.hull.lower=min(observation.summary.hull.lower,piece.lower);
    observation.summary.hull.upper=max(observation.summary.hull.upper,piece.upper);
    if(piece.lower<=observation.point && observation.point<=piece.upper){observation.summary.contains=1;}
    unsafe_position<RangeSetCastObservation>(output)=observation;
}

extern "C" RangeSetCastSummary range_set_cast_summary(RangeRecords input,RangeCastChain chain) on cpu {
    RangeSetCastInfo first=cast_info(chain.source,chain.low,chain.nonzero);
    RangeSetCastStep second=cast_step(chain.low,chain.extended);
    RangeSetCastStep last=cast_step(chain.extended,chain.target);
    RangeSetCastObservation observation=RangeSetCastObservation(last.target_bias,
        RangeSetCastSummary(BitRange(18446744073709551615u64,0u64),0));
    u64 produced=range_set_cast_chain_emit(input.records,input.count,c_function(proof_primary_range),
        address_of(observation),c_function(observe_cast_range),first,second,last);
    if(produced==0u64){observation.summary.hull=BitRange(1u64,0u64);}
    return observation.summary;
}

void collect_shift_counts(RangeInput input,address output,u32 width,u64 bias) on cpu
    requires nonzero(input.get) {
    u64 count=0u64;
    u64 index=0u64;
    while(index<input.count){
        count+=range_set_parts(output,c_function(proof_range_push),integer_range_counts(width,bias,input.get(input.values,index)));
        index+=1u64;
    }
    proof_range_finish(output,count);
}

extern "C" void range_set_counts(RangeRecords input,address output,u32 scalar) on cpu {
    ScalarEncoding encoding=scalar_encoding(scalar);
    collect_shift_counts(range_source(input),output,encoding.width,scalar_bias(encoding));
}

BitRange input_hull(RangeInput input) on cpu requires nonzero(input.get) {
    if (input.count == 0u64) { return BitRange(1u64, 0u64); }
    return BitRange(input.get(input.values, 0u64).lower,
        input.get(input.values, input.count - 1u64).upper);
}

bool order_selects_operand(IntegerRangeOperation operation) on cpu {
    return operation == IntegerRangeOperation::Minimum || operation == IntegerRangeOperation::Maximum;
}

bool same_value_preserves_operand(IntegerRangeOperation operation) on cpu {
    return order_selects_operand(operation) || operation == IntegerRangeOperation::BitAnd
        || operation == IntegerRangeOperation::BitOr;
}

bool range_is_value(BitRange range, u64 bias, u64 value) on cpu {
    return range.lower == range.upper && (range.lower ^ bias) == value;
}

bool singleton_shift(RangeInput input, RangeInput counts, IntegerBinaryProof proof) on cpu
    requires nonzero(input.get) requires nonzero(counts.get) {
    if (proof.right_width == proof.width && proof.right_bias == proof.bias) {
        return range_is_value(input_hull(counts), proof.right_bias, 0u64);
    }
    bool found = false;
    u64 i = 0u64;
    while (i < input.count) {
        IntegerRangePieces pieces = integer_range_counts(proof.right_width, proof.right_bias,
            input.get(input.values, i));
        if (pieces.count != 0) {
            if (!range_is_value(pieces.first, proof.right_bias, 0u64)) { return false; }
            if (pieces.count == 2 && !range_is_value(pieces.second, proof.right_bias, 0u64)) {
                return false;
            }
            found = true;
        }
        i += 1u64;
    }
    return found;
}

u32 binary_origin(RangeInput left, RangeInput right, RangeInput counts, IntegerBinaryProof proof) on cpu
    requires nonzero(left.get) requires nonzero(right.get) requires nonzero(counts.get) {
    IntegerRangeOperation operation = proof.operation;
    if (proof.same_value != 0 && same_value_preserves_operand(operation)) { return 1; }
    if (order_selects_operand(operation)) {
        BitRange a = input_hull(left);
        BitRange b = input_hull(right);
        bool minimum = operation == IntegerRangeOperation::Minimum;
        if (a.upper <= b.lower) { return minimum ? 1 : 2; }
        if (b.upper <= a.lower) { return minimum ? 2 : 1; }
        return 0;
    }
    if (operation == IntegerRangeOperation::ShiftLeft || operation == IntegerRangeOperation::ShiftRight) {
        return singleton_shift(right, counts, proof) ? 1 : 0;
    }
    u64 neutral = 0u64;
    if (operation == IntegerRangeOperation::Multiply || operation == IntegerRangeOperation::Divide) {
        neutral = 1u64;
    } else if (operation == IntegerRangeOperation::BitAnd) {
        neutral = proof.mask;
    } else if (operation != IntegerRangeOperation::Add && operation != IntegerRangeOperation::Subtract
        && operation != IntegerRangeOperation::BitOr && operation != IntegerRangeOperation::BitXor) {
        return 0;
    }
    bool commutes = operation != IntegerRangeOperation::Subtract && operation != IntegerRangeOperation::Divide;
    if (range_is_value(input_hull(right), proof.right_bias, neutral)) { return 1; }
    if (commutes && range_is_value(input_hull(left), proof.bias, neutral)) { return 2; }
    return 0;
}

u64 append_binary_range(address output, cfn<void,address,BitRange> push, BitRange range,
    u64 minimum) on cpu requires nonzero(push) {
    u64 lower = max(range.lower, minimum);
    if (lower > range.upper) { return 0u64; }
    push(output, BitRange(lower, range.upper));
    return 1u64;
}

IntegerBinaryResult range_set_integer_binary(RangeInput left, RangeInput right,
    RangeInput right_counts, address output, IntegerBinaryProof proof) on cpu
    requires nonzero(left.get) requires nonzero(right.get) requires nonzero(right_counts.get) {
    u32 origin = proof.track_origin == 0 ? 0 : binary_origin(left, right, right_counts, proof);
    if (left.count == 0u64 || right.count == 0u64) { return IntegerBinaryResult(0u64, origin); }
    if (proof.zero_quotient != 0) {
        proof_range_push(output, BitRange(proof.bias, proof.bias));
        return IntegerBinaryResult(1u64, origin);
    }
    if (proof.same_value != 0) {
        IntegerRangeOperation op = proof.operation;
        if (same_value_preserves_operand(op)) {
            return IntegerBinaryResult(intersect_ranges(left, right, output, c_function(proof_range_push)), origin);
        }
        if (op == IntegerRangeOperation::Subtract || op == IntegerRangeOperation::BitXor
            || op == IntegerRangeOperation::Divide || op == IntegerRangeOperation::Remainder) {
            if (!ranges_overlap(left, right)) { return IntegerBinaryResult(0u64, origin); }
            u64 value = op == IntegerRangeOperation::Divide ? proof.bias ^ 1u64 : proof.bias;
            proof_range_push(output, BitRange(value, value));
            return IntegerBinaryResult(1u64, origin);
        }
    }

    u64 count = 0u64;
    u64 i = 0u64;
    while (i < left.count) {
        BitRange lhs = left.get(left.values, i);
        u64 j = 0u64;
        while (j < right_counts.count) {
            IntegerRangePieces pieces = binary_range_pair(proof, lhs,
                right_counts.get(right_counts.values, j));
            if (pieces.count != 0) {
                count += append_binary_range(output, c_function(proof_range_push), pieces.first, proof.minimum_difference);
            }
            if (pieces.count == 2) {
                count += append_binary_range(output, c_function(proof_range_push), pieces.second, proof.minimum_difference);
            }
            j += 1u64;
        }
        i += 1u64;
    }
    return IntegerBinaryResult(range_set_normalize(output, count), origin);
}

// An operand key and its borrowed numeric input are separate results. A
// non-singleton argument without a public identity can still supply intervals.
struct BoundIntegerCallOperand {
    u32 present;
    IntegerCallOperand key;
    address intervals;
    u64 count;
};

u64 prefix_in_mask(IntegerCallBinding input, u64 mask) on cpu {
    u64 first=0u64;
    u64 last=input.count;
    while(first<last){
        u64 mid=first+(last-first)/2u64;
        if(proof_range_record(input.intervals,mid).lower<=mask){first=mid+1u64;}
        else{last=mid;}
    }
    return first;
}

BoundIntegerCallOperand bind_integer_argument(address context, u32 side, IntegerCallOperand operand,
    ComputedIntegerType scalar, cfn<IntegerCallBinding,address,u32,address> lookup) on cpu
    requires nonzero(lookup) {
    if (operand.kind == 2) { return BoundIntegerCallOperand(1, operand, address(), 1u64); }
    IntegerCallBinding input = lookup(context, side, operand.identity);
    if (input.present == 0) {
        return BoundIntegerCallOperand(0, IntegerCallOperand(0, address(), 0u64), address(), 0u64);
    }
    u64 count = prefix_in_mask(input, scalar.mask);
    if (count == 1u64) {
        BitRange range = proof_range_record(input.intervals, 0u64);
        if (range.lower == min(range.upper, scalar.mask)) {
            IntegerCallOperand key = IntegerCallOperand(2, address(), range.lower ^ scalar.bias);
            return BoundIntegerCallOperand(1, key, address(), count);
        }
    }
    u32 kind = input.identity == address() ? 0 : 1;
    return BoundIntegerCallOperand(1, IntegerCallOperand(kind, input.identity, 0u64), input.intervals, count);
}

RangeInput integer_call_ranges(BoundIntegerCallOperand input, ComputedIntegerType scalar,
    address singleton, address scratch) on cpu {
    if (input.key.kind == 2) {
        u64 at = input.key.bits ^ scalar.bias;
        unsafe_position<BitRange>(singleton) = BitRange(at, at);
        return range_source(RangeRecords(singleton, 1u64));
    }
    if (input.count == 0u64 || proof_range_record(input.intervals, input.count - 1u64).upper <= scalar.mask) {
        return range_source(RangeRecords(input.intervals,input.count));
    }
    u64 index = 0u64;
    while (index < input.count) {
        BitRange part = proof_range_record(input.intervals, index);
        proof_range_push(scratch, BitRange(part.lower, min(part.upper, scalar.mask)));
        index += 1u64;
    }
    return range_source(RangeRecords(proof_range_records(scratch),input.count));
}

FoldedCast computed_constant(u32 operation, ComputedIntegerType scalar, u64 left, u64 right) on cpu {
    if (operation == 3 || operation == 4) {
        return divide_integer(scalar.width, scalar.signed != 0, left, right, u32(operation == 4));
    }
    if (scalar.floating != 0) { return FoldedCast(0u64, 0); }
    BinaryOperation opcode = BinaryOperation::Add;
    if (operation == 1) { opcode = BinaryOperation::Subtract; }
    else if (operation == 2) { opcode = BinaryOperation::Multiply; }
    else if (operation == 5) { opcode = BinaryOperation::And; }
    else if (operation == 6) { opcode = BinaryOperation::Or; }
    else if (operation == 7) { opcode = BinaryOperation::Xor; }
    else if (operation == 8) { opcode = BinaryOperation::ShiftLeft; }
    else if (operation == 9) { opcode = scalar.signed == 0 ? BinaryOperation::ShiftRight : BinaryOperation::ShiftRightSigned; }
    return FoldedCast(binary(opcode, scalar.width, scalar.signed, left, right), 1);
}

extern "C" IntegerCallResult project_integer_call(address context, u32 operation, u32 scalar_code,
    IntegerCallOperand left, IntegerCallOperand right, u32 with_ranges, address output,
    cfn<IntegerCallBinding,address,u32,address> input) on cpu requires nonzero(input) {
    ScalarEncoding encoding = scalar_encoding(scalar_code);
    ComputedIntegerType scalar = ComputedIntegerType(encoding.width, scalar_signed(encoding),
        u32(encoding.kind == ScalarKind::Float), truncate(18446744073709551615u64, encoding.width), scalar_bias(encoding));
    IntegerCallOperand missing = IntegerCallOperand(0, address(), 0u64);
    IntegerCallResult result = IntegerCallResult(0, 0, missing, missing);
    BoundIntegerCallOperand a = bind_integer_argument(context, 0, left, scalar, input);
    if (a.present == 0 || (with_ranges == 0 && a.key.kind == 0)) { return result; }
    BoundIntegerCallOperand b = bind_integer_argument(context, 1, right, scalar, input);
    if (b.present == 0) { return result; }
    result.present = 1;
    result.left = a.key;
    result.right = b.key;
    if (with_ranges == 0) { return result; }
    if (a.key.kind == 2 && b.key.kind == 2) {
        FoldedCast exact = computed_constant(operation, scalar, a.key.bits, b.key.bits);
        if (exact.present != 0) {
            u64 at = exact.bits ^ scalar.bias;
            proof_range_push(output, BitRange(at, at));
            result.has_ranges = 1;
        }
        return result;
    }

    BitRange first = BitRange(0u64, 0u64);
    BitRange second = BitRange(0u64, 0u64);
    ProofRangeStorage left_scratch = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    ProofRangeStorage right_scratch = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    ProofRangeStorage shifted = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    RangeInput lhs = integer_call_ranges(a, scalar, address_of(first), address_of(left_scratch));
    RangeInput rhs = integer_call_ranges(b, scalar, address_of(second), address_of(right_scratch));
    RangeInput counts = rhs;
    IntegerBinaryProof proof = computed_proof(operation, scalar);
    if (counted_shift(proof.operation)) {
        address scratch = address_of(shifted);
        collect_shift_counts(rhs, scratch, scalar.width, scalar.bias);
        counts = range_source(RangeRecords(proof_range_records(scratch), shifted.count));
    }
    IntegerBinaryResult computed = range_set_integer_binary(lhs, rhs, counts, output, proof);
    proof_range_truncate(output, computed.count);
    proof_range_drop(address_of(shifted));
    proof_range_drop(address_of(right_scratch));
    proof_range_drop(address_of(left_scratch));
    result.has_ranges = 1;
    return result;
}

extern "C" void range_set_map(RangeRecords input, address operation,
    cfn<u64,address,BitRange,address> invoke, address output) on cpu requires nonzero(invoke) {
    u64 count = 0u64;
    u64 index = 0u64;
    while (index < input.count) {
        count = invoke(operation, proof_range_record(input.records, index), output);
        index += 1u64;
    }
    proof_range_finish(output, count);
}

RangeInput range_source(RangeRecords input) on cpu {
    return RangeInput(input.records, input.count, c_function(proof_range_record));
}

extern "C" BitRange proof_primary_range(address records, u32 side, u64 index) on cpu {
    return proof_range_record(records, index);
}

u32 scalar_signed(ScalarEncoding encoding) on cpu {
    return u32(encoding.kind == ScalarKind::Signed);
}

u64 scalar_bias(ScalarEncoding encoding) on cpu {
    return encoding.kind == ScalarKind::Signed ? fp_sign(encoding.width) : 0u64;
}

RangeSetCastInfo cast_info(u32 source_code, u32 target_code, u32 nonzero) on cpu {
    ScalarEncoding source = scalar_encoding(source_code);
    ScalarEncoding target = scalar_encoding(target_code);
    u32 integer = u32(source.kind == ScalarKind::Signed || source.kind == ScalarKind::Unsigned);
    return RangeSetCastInfo(source.width, scalar_signed(source), target.width, integer,
        u32(source_code == target_code), nonzero, truncate(18446744073709551615u64, source.width),
        scalar_bias(source), scalar_bias(target));
}

RangeSetCastStep cast_step(u32 source_code, u32 target_code) on cpu {
    ScalarEncoding source = scalar_encoding(source_code);
    ScalarEncoding target = scalar_encoding(target_code);
    return RangeSetCastStep(source.width, scalar_signed(source), target.width, u32(source_code == target_code), scalar_bias(target));
}

IntegerRangeOperation proof_operation(address spelling, u64 size) on cpu {
    if (size == 1u64) {
        array<u8,8> symbols = "+-*/%&|^";
        u8 symbol = unsafe_position<u8>(spelling);
        if (symbol == symbols[0]) { return IntegerRangeOperation::Add; }
        if (symbol == symbols[1]) { return IntegerRangeOperation::Subtract; }
        if (symbol == symbols[2]) { return IntegerRangeOperation::Multiply; }
        if (symbol == symbols[3]) { return IntegerRangeOperation::Divide; }
        if (symbol == symbols[4]) { return IntegerRangeOperation::Remainder; }
        if (symbol == symbols[5]) { return IntegerRangeOperation::BitAnd; }
        if (symbol == symbols[6]) { return IntegerRangeOperation::BitOr; }
        if (symbol == symbols[7]) { return IntegerRangeOperation::BitXor; }
    } else if (size == 2u64) {
        array<u8,2> shifts = "<>";
        u8 first = unsafe_position<u8>(spelling);
        u8 second = unsafe_position<u8>(unsafe_address(address_bits(spelling)+1u64));
        if (first == second && first == shifts[0]) { return IntegerRangeOperation::ShiftLeft; }
        if (first == second && first == shifts[1]) { return IntegerRangeOperation::ShiftRight; }
    } else if (size == 3u64) {
        array<u8,5> names = "minax";
        u8 first = unsafe_position<u8>(spelling);
        u8 second = unsafe_position<u8>(unsafe_address(address_bits(spelling)+1u64));
        u8 third = unsafe_position<u8>(unsafe_address(address_bits(spelling)+2u64));
        if (first == names[0]) {
            if (second == names[1] && third == names[2]) { return IntegerRangeOperation::Minimum; }
            if (second == names[3] && third == names[4]) { return IntegerRangeOperation::Maximum; }
        }
    }
    return IntegerRangeOperation::Unknown;
}

extern "C" u32 proof_range_binary(address spelling, u64 length, RangeRecords left,
    RangeRecords right, BinaryRangeInputs flags, address output) on cpu {
    ScalarEncoding scalar = scalar_encoding(flags.scalar);
    ScalarEncoding right_scalar = scalar_encoding(flags.right_scalar);
    u64 bias = scalar_bias(scalar);
    IntegerBinaryProof proof = IntegerBinaryProof(proof_operation(spelling, length), scalar.width,
        scalar_signed(scalar), flags.same_value, bias, truncate(18446744073709551615u64, scalar.width),
        u64(flags.minimum_difference), scalar_bias(right_scalar), right_scalar.width,
        flags.zero_quotient, flags.track_origin);
    ProofRangeStorage shifted = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    RangeInput rhs = range_source(right);
    RangeInput counts = rhs;
    if (counted_shift(proof.operation)) {
        address scratch = address_of(shifted);
        collect_shift_counts(rhs, scratch, scalar.width, bias);
        counts = range_source(RangeRecords(proof_range_records(scratch), shifted.count));
    }
    IntegerBinaryResult result = range_set_integer_binary(range_source(left), rhs, counts, output, proof);
    proof_range_truncate(output, result.count);
    proof_range_drop(address_of(shifted));
    return result.origin;
}

extern "C" void range_set_intersection(RangeRecords left, RangeRecords right, address output) on cpu {
    intersect_ranges(range_source(left), range_source(right), output, c_function(proof_range_push));
}
