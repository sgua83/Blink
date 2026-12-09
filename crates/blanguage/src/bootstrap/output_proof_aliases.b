module bootstrap.output_proof_aliases;
import bootstrap.condition_slots;
import bootstrap.condition_slot_fields;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_columns;
import bootstrap.proof_projection;

address conjoin_output_truth(address clause,address identity,u32 truth) on cpu {
    OrderedTree fact=OrderedTree(address(),0u64,0u64,0u64);
    let owner=address_of(fact);
    append_proof_fact(owner,FactView(1,FactKind::Boolean,identity,address(),address(),address(),0u64,0u64,truth,0));
    let literal=checked_clause_facts(owner);
    let result=combine_clause_both(clause,literal);
    clause_release(literal);
    return result;
}

address output_alias_constraint(ProofConditionCases cases,address identity) on cpu {
    let no=conjoin_output_truth(cases.no,identity,0);
    let yes=conjoin_output_truth(cases.yes,identity,1);
    let result=combine_clause_either(no,yes);
    clause_release(no);
    clause_release(yes);
    return result;
}

address project_output_component(ProofRecordColumns proof,address facts,address binding,
    address scalar,u32 kind,usize register,usize component,ProofConditionCases cases,bool has_condition) on cpu {
    if (kind==2) {
        let empty=ProofFactSpan(address(),0u64);
        proof_facts(facts,ProofFactsInput(scalar,address(),empty,empty,address(),binding,
            ProofFactCases(address(),address()),0u64,ProofFactsMode::Output,0,0,0));
        return address();
    }

    let key=make_key_identity(NumericIdentity(IdentityKind::Register,register,0u64,0u64));
    let identity=unsafe_address(address_bits(address_of(key)));
    let projected=ProofFactCases(cases.no,cases.yes);
    let branch=has_condition ? output_alias_constraint(cases,identity) : address();
    let fields=proof_fact_fields(proof,component);
    proof_facts(facts,ProofFactsInput(scalar,identity,fields.origins,fields.ranges,fields.domains,binding,
        projected,0u64,ProofFactsMode::Output,fields.nonzero,0,0));
    return branch;
}

address combine_output_branches(address previous,address branch) on cpu {
    if (branch==address()) { return previous; }
    if (previous==address()) { return branch; }
    let combined=combine_clause_both(previous,branch);
    clause_release(previous);
    clause_release(branch);
    return combined;
}

extern "C" address output_aliases(OutputAliasInput input) on cpu {
    OrderedTree numeric=OrderedTree(address(),0u64,0u64,0u64);
    let facts=address_of(numeric);
    let binding=unsafe_position<OrderedTree>(input.bindings).count==0u64 ? address() : input.bindings;
    let proof=proof_record_columns(input.proof);
    OutputRenaming renaming=begin_output_renaming();
    address branches=address();
    usize component=0u64;
    while (component<input.width) {
        let register=unsafe_position<usize>(unsafe_address(address_bits(input.registers)+component*size_of<usize>()));
        let scalar=unsafe_address(address_bits(input.scalar_types)+register*size_of<u8>());
        let kind=inspect_fact_scalar(scalar).kind;
        let original=kind==3 ? condition_field(proof.conditions,component) : address();
        let has_condition=original!=address();
        let rename=has_condition && binding!=address();
        ProofConditionCases cases=ProofConditionCases(address(),address());
        if (has_condition) {
            cases=borrowed_condition_cases(original);
            if (rename) { cases=rename_output_cases(renaming,cases,binding); }
        }
        let branch=project_output_component(proof,facts,binding,scalar,kind,register,component,cases,has_condition);
        if (rename) {
            clause_release(cases.no);
            clause_release(cases.yes);
        }
        branches=combine_output_branches(branches,branch);
        component+=1u64;
    }
    finish_output_renaming(renaming);
    return combine_output_branches(checked_clause_facts(facts),branches);
}
