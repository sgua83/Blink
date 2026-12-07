module bootstrap.proof_sources;
import bootstrap.proof_projection;
import bootstrap.proof_columns;
import bootstrap.value_proof_capture;
import bootstrap.value_conditions;
import bootstrap.proof_range_storage;
import bootstrap.proof_origins;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.condition_slots;
import bootstrap.clause_storage;

address proof_fact_row(address column,usize component,usize stride) on cpu {
    let fields=unsafe_position<ProofColumn>(column);
    if(component>=fields.count){return address();}
    return unsafe_address(address_bits(fields.rows)+component*stride);
}

ProofFactFields proof_fact_fields(ProofRecordColumns record,usize component) on cpu {
    let origins=component<unsafe_position<OrderedTree>(record.origins).count
        ? unsafe_position<OrderedTree>(origin_row(record.origins,component))
        : OrderedTree(address(),0u64,0u64,0u64);
    let ranges=proof_fact_row(record.ranges,component,size_of<ProofRangeStorage>());
    let domains=proof_fact_row(record.domains,component,size_of<OrderedTree>());
    let nonzero=proof_fact_row(record.nonzero,component,size_of<u8>());
    let intervals=ranges==address() ? ProofFactSpan(address(),1u64)
        : ProofFactSpan(proof_range_records(ranges),unsafe_position<ProofRangeStorage>(ranges).count);
    let known=u32(nonzero!=address() && unsafe_position<u8>(nonzero)!=u8(0));
    return ProofFactFields(ProofFactSpan(origins.records,origins.count),intervals,domains,known);
}

void project_fact_component(address facts,ProofFactSource input,ProofRecordColumns record,usize component) on cpu {
    let scalar=unsafe_address(address_bits(input.value.scalar_fields)+component*input.value.scalar_stride);
    let fields=proof_fact_fields(record,component);
    let value=input.mode==ProofFactsMode::Value;
    let constant=value&&input.value.constants!=address();
    let bits=constant ? unsafe_position<u64>(unsafe_address(address_bits(input.value.constants)+component*size_of<u64>())) : 0u64;
    IdentityKey key;
    address primary=input.primary;
    if(value){
        let register=unsafe_position<usize>(unsafe_address(address_bits(input.value.registers)+component*size_of<usize>()));
        key=make_key_identity(NumericIdentity(IdentityKind::Register,register,0u64,0u64));
        primary=unsafe_address(address_bits(address_of(key)));
    }
    ProofFactCases cases=ProofFactCases(address(),address());
    let boolean=inspect_fact_scalar(scalar).kind==3 && input.numeric_only==0;
    if(boolean){
        if(value){
            let owned=capture_value_cases(input.value,component);
            cases=ProofFactCases(owned.no,owned.yes);
        }else{
            let condition=condition_field(record.conditions,component);
            if(condition!=address()){
                let borrowed=borrowed_condition_cases(condition);
                cases=ProofFactCases(borrowed.no,borrowed.yes);
            }
        }
    }

    proof_facts(facts,ProofFactsInput(scalar,primary,fields.origins,fields.ranges,fields.domains,address(),
        cases,bits,input.mode,fields.nonzero,u32(constant),input.numeric_only));
    if(boolean&&value){
        clause_release(cases.no);
        clause_release(cases.yes);
    }
}

extern "C" void project_fact_source(address facts,ProofFactSource source) on cpu {
    let record=proof_record_columns(source.value.proof);
    usize index=0u64;
    while(index<source.count){
        project_fact_component(facts,source,record,source.first+index);
        index+=1u64;
    }
}
