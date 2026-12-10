module bootstrap.proof_sources;
import bootstrap.proof_projection;
import bootstrap.proof_columns;
import bootstrap.value_proof_capture;
import bootstrap.fact_key;
import bootstrap.condition_slot_fields;
import bootstrap.clause_storage;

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

extern "C" void proof_project_facts(
    address facts,
    ValueProofSource source,
    usize first,
    usize count,
    address primary,
    u32 mode,
    u32 numeric_only
) on cpu {
    ProofFactsMode pm = ProofFactsMode::Proof;
    if (mode == 1) { pm = ProofFactsMode::Value; }
    else if (mode == 2) { pm = ProofFactsMode::Identity; }
    else if (mode == 3) { pm = ProofFactsMode::Output; }
    project_fact_source(facts, ProofFactSource(source, first, count, primary, pm, numeric_only));
}
