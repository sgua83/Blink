module bootstrap.prefix_facts_proof;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;
import bootstrap.known_bits;
import bootstrap.scalar_fold;
import bootstrap.ordered_tree;

bool element_write_overlaps(ElementWriteSpan write,ElementComponentSpan field) on cpu {
    return field.word < write.last && u64(write.first) < u64(field.word) + u64(field.bytes);
}
void intersect_element_proof(address slot,RangeInput other) on cpu requires nonzero(other.get) {
    ProofRangeStorage result=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    intersect_ranges(RangeInput(proof_range_records(slot),unsafe_position<ProofRangeStorage>(slot).count,
        c_function(proof_range_record)),other,address_of(result),c_function(proof_range_push));
    proof_range_drop(slot);
    unsafe_position<ProofRangeStorage>(slot)=result;
}
void set_element_nonzero(address column,usize component) on cpu {
    let width=max(unsafe_position<ProofColumn>(column).count,component+1u64);
    let rows=proof_column_resize(column,ProofColumnKind::Nonzero,width);
    unsafe_position<u8>(proof_field_address(rows,component,1u64))=u8(1);
}
ElementProofView borrowed_element_proof(ProofRecordColumns fields,usize component,address full) on cpu {
    let ranges=unsafe_position<ProofColumn>(fields.ranges);
    let domains=unsafe_position<ProofColumn>(fields.domains);
    let nonzero=unsafe_position<ProofColumn>(fields.nonzero);
    address records=full;
    usize count=1u64;
    if(component<ranges.count){
        let range=proof_field_address(ranges.rows,component,size_of<ProofRangeStorage>());
        records=proof_range_records(range);
        count=unsafe_position<ProofRangeStorage>(range).count;
    }
    let domain=component<domains.count ? proof_field_address(domains.rows,component,size_of<OrderedTree>()) : address();
    let present=component<nonzero.count && unsafe_position<u8>(proof_field_address(nonzero.rows,component,1u64))!=u8(0);
    return ElementProofView(records,count,domain,u32(present));
}
bool visible_element_range(FactScalarView scalar,RangeInput range,BitPattern known) on cpu
    requires nonzero(range.get) {
    if(known.mask!=0u64 || range.count!=1u64){return true;}
    let interval=range.get(range.values,0u64);
    return interval.lower!=0u64 || interval.upper!=scalar.mask;
}
address proof_field_address(address records,usize component,usize stride) on cpu {
    return unsafe_address(address_bits(records)+component*stride);
}
void constrain_proof_range(address storage,u64 limit) on cpu {
    usize count=unsafe_position<ProofRangeStorage>(storage).count;
    while(count!=0u64){
        let last=proof_range_get(storage,count-1u64);
        if(last.lower<limit){
            if(last.upper>=limit){proof_range_set(storage,count-1u64,BitRange(last.lower,limit-1u64));}
            break;
        }
        count-=1u64;
    }
    proof_range_truncate(storage,count);
}
