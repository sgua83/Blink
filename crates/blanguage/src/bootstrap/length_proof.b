module bootstrap.length_proof;
import bootstrap.output_bindings;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_columns;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.proof_ranges;
import bootstrap.proof_range_storage;
import bootstrap.scalar_fold;
import codec.builtin_type;
import codec.scalar_ranges;

address length_origin(LengthProofInput input,usize index) on cpu {
    return unsafe_address(address_bits(input.origins)+index*size_of<IdentityKey>());
}

bool length_has_origin(LengthProofInput input,address identity,address roots) on cpu {
    let representative=roots==address() ? address() : find_output_binding(roots,identity);
    usize index=0u64;
    while(index<input.origin_count){
        let original=length_origin(input,index);
        if(order_identity(original,identity)==0){return true;}
        if(representative!=address()){
            let root=find_output_binding(roots,original);
            if(root!=address()&&order_identity(root,representative)==0){return true;}
        }
        index+=1u64;
    }
    return false;
}

bool same_length_origins(LengthProofInput left,LengthProofInput right,address roots) on cpu {
    usize index=0u64;
    while(index<left.origin_count){
        if(length_has_origin(right,length_origin(left,index),roots)){return true;}
        index+=1u64;
    }
    return false;
}

BitRange length_hull(LengthProofInput input) on cpu {
    address ranges=input.ranges;
    return range_set_hull(address_of(ranges),input.range_count,c_function(proof_range_side));
}

BitRange intersect_length_bounds(BitRange a,BitRange b) on cpu {
    return BitRange(max(a.lower,b.lower),min(a.upper,b.upper));
}

// These are the facts that change the ordered range of an unsigned length.
BitRange length_fact_bounds(FactView fact) on cpu {
    if(fact.kind==FactKind::Zero){return BitRange(0u64,0u64);}
    if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum){
        if(fact_scalar_tag(fact.scalar)==BuiltinScalar::U32){
            if(fact.kind==FactKind::Minimum){return BitRange(fact.value,fact.mask);}
            return BitRange(0u64,fact.value);
        }
    }
    if(fact.kind==FactKind::Index){
        if(fact.fixed!=0){
            if(fact.value==0u64){return BitRange(1u64,0u64);}
            return BitRange(0u64,fact.value-1u64);
        }
        let domain=unsafe_position<DomainKind>(fact.payload);
        if(domain==DomainKind::Data||domain==DomainKind::Tile||domain==DomainKind::View||domain==DomainKind::ApplicationData){
            return BitRange(0u64,4294967294u64);
        }
    }
    return BitRange(0u64,18446744073709551615u64);
}

BitRange length_projected_hull(LengthProofInput input,BitRange original,BitRange bounds) on cpu {
    if(bounds.lower==original.lower&&bounds.upper==original.upper){return original;}
    address ranges=input.ranges;
    return range_set_projected_hull(address_of(ranges),input.range_count,c_function(proof_range_side),
        RangeSetProjection(bounds.lower,bounds.upper,0u64,0));
}

bool same_length_point(BitRange a,BitRange b) on cpu {
    return a.lower==a.upper&&a.lower==b.lower&&b.lower==b.upper;
}

extern "C" bool equal_length_proofs(LengthProofInput left,LengthProofInput right,address context,
        cfn<LengthProofPath,address> required) on cpu requires nonzero(required) {
    let a=length_hull(left);
    let b=length_hull(right);
    if(same_length_point(a,b)||same_length_origins(left,right,address())){return true;}

    let path=required(context);
    if(path.facts==address()){return false;}
    if(same_length_origins(left,right,path.roots)){return true;}

    BitRange left_bounds=a;
    BitRange right_bounds=b;
    FactCursor cursor=fact_tree_cursor(path.facts);
    while(true){
        let key=fact_tree_next(path.facts,address_of(cursor),0);
        if(key==address()){break;}
        let fact=inspect_fact(key);
        let limit=length_fact_bounds(fact);
        if(limit.lower==0u64&&limit.upper==18446744073709551615u64){continue;}
        if(length_has_origin(left,fact.first,path.roots)){left_bounds=intersect_length_bounds(left_bounds,limit);}
        if(length_has_origin(right,fact.first,path.roots)){right_bounds=intersect_length_bounds(right_bounds,limit);}
    }

    return same_length_point(length_projected_hull(left,a,left_bounds),length_projected_hull(right,b,right_bounds));
}

LengthProofInput length_input_from_proof(address proof, address full_range) on cpu {
    ProofRecordColumns cols = proof_record_columns(proof);
    OriginStorageView rows = origin_storage_view(cols.origins);
    address orig_ptr = address();
    usize orig_cnt = 0u64;
    if (rows.count > 0u64) {
        OriginStorageView r0 = origin_storage_view(origin_row(cols.origins, 0u64));
        orig_ptr = r0.records;
        orig_cnt = r0.count;
    }
    ProofRangeColumn rcol = unsafe_position<ProofRangeColumn>(cols.ranges);
    address rng_ptr = full_range;
    usize rng_cnt = 1u64;
    if (rcol.count > 0u64) {
        address st = proof_range_column_row(cols.ranges, 0u64);
        rng_ptr = proof_range_records(st);
        rng_cnt = unsafe_position<ProofRangeStorage>(st).count;
    }
    return LengthProofInput(orig_ptr, orig_cnt, rng_ptr, rng_cnt);
}

extern "C" bool equal_length_proof_records(address left_proof, address right_proof, address context,
        cfn<LengthProofPath, address> required) on cpu requires nonzero(required) {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    return equal_length_proofs(
        length_input_from_proof(left_proof, full_addr),
        length_input_from_proof(right_proof, full_addr),
        context, required
    );
}

extern "C" void build_equality_roots(address facts, address roots) on cpu {
    extend_equality_roots(roots, facts);
    close_computed_facts(roots, facts, address());
}
