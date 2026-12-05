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

u32 apply_relation_limit(RelationBoundStore store,address output,address id,address scalar,
    InternalScalar info,IntegerRelationLimit limit) on cpu {
    if (limit.kind==IntegerRelationKind::Impossible) { return 0; }
    if (limit.kind==IntegerRelationKind::Unchanged) { return 1; }
    return relation_retain(store,output,id,scalar,limit.lower,limit.upper,info);
}

u32 relation_quotient(RelationBoundStore store,address output,address id,address scalar_ref,
    InternalOperand numerator,InternalOperand divisor,InternalScalar info) on cpu {
    if (numerator.is_constant!=0) { return 1; }
    let quotient=relation_bounds(store,id,scalar_ref,info);
    let denominator=relation_operand_range(store,divisor,scalar_ref,info);
    let scalar=relation_scalar_bounds(info);
    let limit=integer_quotient_limit(IntegerWideRange(quotient.lower,quotient.upper),
        IntegerWideRange(denominator.lower,denominator.upper),IntegerWideRange(scalar.lower,scalar.upper),info.kind==1);
    return apply_relation_limit(store,output,numerator.identity,scalar_ref,info,limit);
}

u32 relation_at_most_zero(RelationBoundStore store,address output,RelationAffine value,address scalar,InternalScalar info) on cpu {
    if (value.sourced==0) { return u32(!range_less(relation_zero(),value.offset)); }
    let source=unsafe_address(address_bits(address_of(value.source)));
    let limits=relation_scalar_bounds(info);
    let limit=integer_affine_limit(value.scale,value.offset,IntegerWideRange(limits.lower,limits.upper));
    return apply_relation_limit(store,output,source,scalar,info,limit);
}

extern "C" u32 keep_inferred_relation(address facts,address key) on cpu {
 return u32(fact_tree_contains(facts,key)==0);
}

u32 infer_order_relation(RelationOperandInput input,address output,FactView fact) on cpu {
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

u32 infer_index_relation(RelationOperandInput input,address output,FactView fact,address selection_scalar) on cpu {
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
    FactCursor index=fact_tree_kind_range(input.facts,u32(FactKind::Index),u32(FactKind::Index));
    while (true) {
        let key=fact_tree_next(input.facts,address_of(index),0);
        if (key==address()) { break; }
        if (infer_index_relation(input,output,inspect_fact(key),address_of(selection_scalar))==0) { return 0; }
    }
    FactCursor orders=fact_tree_kind_range(input.facts,u32(FactKind::Below),u32(FactKind::Below));
    while (true) {
        let key=fact_tree_next(input.facts,address_of(orders),0);
        if (key==address()) { break; }
        if (infer_order_relation(input,output,inspect_fact(key))==0) { return 0; }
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
