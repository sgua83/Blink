module bootstrap.condition_relation_bounds;
import codec.builtin_type;
import bootstrap.fact_key;
import bootstrap.integer_ranges;
import bootstrap.numeric_bounds;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

void emit_relation_bound(address output,address id,address scalar,u64 value,u32 minimum) on cpu {
 let key=fact_tree_prepare_key(output);
 materialize_fact(fact_bound(id,scalar,value,minimum),key);
 fact_tree_insert(output,key);
}

u32 relation_retain(RelationBoundStore store,address output,address id,address scalar,
 IntegerWide lower,IntegerWide upper,InternalScalar info) on cpu {
 address key=relation_root(store,id);
 RelationRange before=relation_bounds(store,key,scalar,info);
 if(range_less(before.upper,lower)||range_less(upper,before.lower)||range_less(upper,lower)){return 0;}
 if(range_less(before.lower,lower)){emit_relation_bound(output,key,scalar,(lower.low&info.mask)^info.bias,1);}
 if(range_less(upper,before.upper)){emit_relation_bound(output,key,scalar,(upper.low&info.mask)^info.bias,0);}
 return 1;
}

RelationRange signed_quotient_numerator(RelationRange quotient,RelationRange divisor,RelationRange scalar) on cpu {
    let low=range_max(divisor.lower,relation_one());
    let high=divisor.upper;
    if(range_less(high,low)){return RelationRange(0,relation_zero(),relation_zero());}

    let a=quotient.lower;
    let b=quotient.upper;
    IntegerWide first=integer_wide_checked_multiply(a,low).value;
    IntegerWide last=integer_wide_checked_multiply(a,high).value;
    if(!range_less(relation_zero(),a)){
        first=range_subtract(first,range_subtract(low,relation_one()));
        last=range_subtract(last,range_subtract(high,relation_one()));
    }
    let lower=range_max(range_min(first,last),scalar.lower);

    first=integer_wide_checked_multiply(b,low).value;
    last=integer_wide_checked_multiply(b,high).value;
    if(!range_less(b,relation_zero())){
        first=range_add(first,range_subtract(low,relation_one()));
        last=range_add(last,range_subtract(high,relation_one()));
    }
    let upper=range_min(range_max(first,last),scalar.upper);
    return RelationRange(u32(!range_less(upper,lower)),lower,upper);
}

RelationRange negate_relation_range(RelationRange value) on cpu {
    return RelationRange(value.present,range_negate(value.upper),range_negate(value.lower));
}

RelationRange join_relation_ranges(RelationRange first,RelationRange second) on cpu {
    if(first.present==0){return second;}
    if(second.present==0){return first;}
    return RelationRange(1,range_min(first.lower,second.lower),range_max(first.upper,second.upper));
}

u32 relation_quotient(RelationBoundStore store,address output,address id,address scalar_ref,
 InternalOperand numerator,InternalOperand divisor,InternalScalar info) on cpu {
 if(numerator.is_constant!=0){return 1;}
 RelationRange q=relation_bounds(store,id,scalar_ref,info);
 RelationRange d=relation_operand_range(store,divisor,scalar_ref,info);
 RelationRange scalar=relation_scalar_bounds(info);
 if(info.kind!=1){
  IntegerWide dl=range_max(d.lower,relation_one());if(integer_wide_unsigned_less(d.upper,dl)){return 0;}
  IntegerWide lower=range_product(q.lower.low,dl.low);IntegerWide upper=range_subtract(range_add(range_product(q.upper.low,d.upper.low),d.upper),relation_one());
  if(integer_wide_unsigned_less(scalar.upper,lower)){return 0;}
  if(integer_wide_unsigned_less(scalar.upper,upper)){upper=scalar.upper;}
  return relation_retain(store,output,numerator.identity,scalar_ref,lower,upper,info);
 }
 let positive=signed_quotient_numerator(q,d,scalar);
 let negative=signed_quotient_numerator(negate_relation_range(q),negate_relation_range(d),scalar);
 RelationRange result=join_relation_ranges(positive,negative);
 IntegerWide minus_one=relation_minus_one();
 if(!range_less(scalar.lower,q.lower)&&!range_less(q.upper,scalar.lower)&&!range_less(minus_one,d.lower)&&!range_less(d.upper,minus_one)){
  if(result.present!=0){result.lower=scalar.lower;}else{result=RelationRange(1,scalar.lower,scalar.lower);}
 }
 if(result.present==0){return 0;}return relation_retain(store,output,numerator.identity,scalar_ref,result.lower,result.upper,info);
}

u32 relation_at_most_zero(RelationBoundStore store,address output,RelationAffine value,address scalar,InternalScalar info) on cpu {
 if(value.sourced==0){return !range_less(relation_zero(),value.offset) ? 1 : 0;}
 let source=unsafe_address(address_bits(address_of(value.source)));
 RelationRange bounds=relation_scalar_bounds(info);IntegerWide magnitude=(value.offset.high>>63u64)!=0u64 ? range_negate(value.offset) : value.offset;
 IntegerWide divisor=(value.scale.high>>63u64)!=0u64 ? range_negate(value.scale) : value.scale;
 IntegerWideDivision divided=integer_wide_unsigned_divide(magnitude,divisor);IntegerWide quotient=divided.quotient;
 if(range_less(relation_zero(),value.scale)){
  IntegerWide upper;
  if(!range_less(relation_zero(),value.offset)){
   if(!integer_wide_unsigned_less(quotient,bounds.upper)){return 1;}upper=quotient;
  }else{
   if(relation_wide_nonzero(divided.remainder)){quotient=range_add(quotient,relation_one());}
   IntegerWide limit=range_negate(bounds.lower);if(integer_wide_unsigned_less(limit,quotient)){return 0;}upper=range_negate(quotient);
  }return relation_retain(store,output,source,scalar,bounds.lower,upper,info);
 }
 IntegerWide lower;
 if(!range_less(value.offset,relation_zero())){
  if(relation_wide_nonzero(divided.remainder)){quotient=range_add(quotient,relation_one());}
  if(integer_wide_unsigned_less(bounds.upper,quotient)){return 0;}lower=quotient;
 }else{
  IntegerWide limit=range_negate(bounds.lower);if(!integer_wide_unsigned_less(quotient,limit)){return 1;}lower=range_negate(quotient);
 }return relation_retain(store,output,source,scalar,lower,bounds.upper,info);
}

extern "C" u32 keep_inferred_relation(address facts,address key) on cpu {
 return u32(fact_tree_contains(facts,key)==0);
}

u32 infer_relation_fact(RelationOperandInput input,address output,FactView fact,address selection_scalar) on cpu {
    if(fact.kind==FactKind::Below){
        let info=relation_scalar_info(fact.scalar);
        if(info.kind>=2){return 1;}
        let left=relation_operand(input,InternalOperand(fact.first,0u64,address(),0),fact.scalar);
        let right=relation_operand(input,InternalOperand(fact.second,0u64,address(),0),fact.scalar);
        RelationAffine difference=relation_plus(left,relation_scaled(right,relation_minus_one()));
        if(difference.present!=0){
            let offset=integer_wide_checked_add(difference.offset,IntegerWide(u64(fact.flag),0u64));
            if(offset.present!=0){
                difference.offset=offset.value;
                return relation_at_most_zero(input.bounds,output,difference,fact.scalar,info);
            }
        }
        return 1;
    }
    if(fact.kind!=FactKind::Index){return 1;}

    let expression=read_relation_expression(fact.payload,selection_scalar);
    if(expression.present==0){return 1;}
    let info=relation_scalar_info(expression.scalar);
    if(info.kind>=2){return 1;}
    if(expression.operation==3
        && relation_quotient(input.bounds,output,fact.first,expression.scalar,expression.left,expression.right,info)==0){
        return 0;
    }
    let value=evaluate_relation_expression(input,expression,expression.scalar);
    if(value.present==0){return 1;}
    let id=relation_root(input.bounds,fact.first);
    if(value.sourced!=0&&same_relation_source(value.source,make_key_identity(capture_key_identity(id)))){
        let difference=relation_plus(value,relation_symbol(id,relation_minus_one()));
        if(difference.present==0){return 1;}
        if(relation_at_most_zero(input.bounds,output,difference,expression.scalar,info)==0){return 0;}
        let reverse=relation_scaled(difference,relation_minus_one());
        if(reverse.present==0){return 1;}
        return relation_at_most_zero(input.bounds,output,reverse,expression.scalar,info);
    }
    let range=relation_interval(input.bounds,value,expression.scalar);
    if(range.present==0){return 1;}
    return relation_retain(input.bounds,output,id,expression.scalar,range.lower,range.upper,info);
}

u32 infer_relation_facts(RelationOperandInput input,address output) on cpu {
    u8 selection_scalar=u8(u32(BuiltinScalar::U32));
    FactCursor cursor=fact_tree_cursor(input.facts);
    while(true){
        address key=fact_tree_next(input.facts,address_of(cursor),0);
        if(key==address()){break;}
        if(infer_relation_fact(input,output,inspect_fact(key),address_of(selection_scalar))==0){return 0;}
    }
    fact_tree_retain(output,input.facts,c_function(keep_inferred_relation));
    return 1;
}

RelationFactsResult relation_facts(address roots,address facts) on cpu {
 OrderedTree output=OrderedTree(address(),0u64,0u64,0u64);
 OrderedTree limits=OrderedTree(address(),0u64,0u64,0u64);
 OrderedTree memo=OrderedTree(address(),0u64,0u64,0u64);
 let bounds=address_of(limits);
 let memo_owner=address_of(memo);
 numeric_bounds(facts,roots,bounds);
 let possible=infer_relation_facts(RelationOperandInput(facts,RelationBoundStore(bounds,roots),memo_owner),address_of(output));
 fact_tree_clear(memo_owner);
 fact_tree_clear(bounds);
 if(possible==0){
  fact_tree_clear(address_of(output));
  return RelationFactsResult::Impossible();
 }
 return RelationFactsResult::Facts(output);
}
