module bootstrap.output_proof_aliases;
import bootstrap.condition_slots;
import bootstrap.clause_storage;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.proof_projection;
import bootstrap.proof_sources;
import bootstrap.proof_range_storage;

struct OutputAliasBatch {
    OutputAliasInput input;
    address binding;
    OutputRenaming renaming;
    OrderedTree branches;
    IdentityKey identity;
    address owned_condition;
};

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

address output_alias_field(address fields,usize component,usize count,usize stride) on cpu {
    if(component>=count){return address();}
    return unsafe_address(address_bits(fields)+component*stride);
}

extern "C" usize next_output_alias_rows(address context) on cpu {
    let width=unsafe_position<OutputAliasBatch>(context).input.width;
    unsafe_position<OutputAliasBatch>(context).input.width=0u64;
    return width;
}

extern "C" ProofFactsInput output_alias_row(address context,usize component) on cpu {
    let input=unsafe_position<OutputAliasBatch>(context).input;
    let binding=unsafe_position<OutputAliasBatch>(context).binding;
    let previous=unsafe_position<OutputAliasBatch>(context).owned_condition;
    if(previous!=address()){clause_release(previous);}
    unsafe_position<OutputAliasBatch>(context).owned_condition=address();
    let register=unsafe_position<usize>(unsafe_address(address_bits(input.registers)+component*size_of<usize>()));
    let scalar=unsafe_address(address_bits(input.scalar_types)+register*size_of<u8>());
    let info=inspect_fact_scalar(scalar);
    if(info.kind==2){
        let empty=ProofFactSpan(address(),0u64);
        return ProofFactsInput(scalar,address(),empty,empty,address(),binding,
            ProofFactCases(address(),address()),0u64,ProofFactsMode::Output,0,0,0);
    }
    unsafe_position<OutputAliasBatch>(context).identity=make_key_identity(NumericIdentity(IdentityKind::Register,register,0u64,0u64));
    let identity=address_of(unsafe_position<OutputAliasBatch>(context).identity);
    let stored=info.kind==3 ? condition_field(input.conditions,component) : address();
    ProofFactCases fact_cases=ProofFactCases(address(),address());
    if(stored!=address()){
        ProofConditionCases cases=borrowed_condition_cases(stored);
        if(binding!=address()){
            let owned=rename_output_pair(unsafe_position<OutputAliasBatch>(context).renaming,cases.no,cases.yes,binding);
            unsafe_position<OutputAliasBatch>(context).owned_condition=owned;
            cases=borrowed_condition_cases(owned);
        }
        fact_cases=ProofFactCases(cases.no,cases.yes);
        let branch=output_alias_constraint(cases,identity);
        let branches=address_of(unsafe_position<OutputAliasBatch>(context).branches);
        unsafe_position<address>(ordered_tree_prepare(branches,size_of<address>()))=branch;
        unsafe_position<OrderedTree>(branches).count+=1u64;
    }
    let row_count=unsafe_position<OrderedTree>(input.origins).count;
    let origins=component<row_count ? unsafe_position<OrderedTree>(origin_row(input.origins,component))
        : OrderedTree(address(),0u64,0u64,0u64);
    let ranges=output_alias_field(input.ranges,component,input.range_count,size_of<ProofRangeStorage>());
    let domain=output_alias_field(input.domains,component,input.domain_count,size_of<OrderedTree>());
    let nonzero=output_alias_field(input.nonzero,component,input.nonzero_count,size_of<u8>());
    let known=u32(nonzero!=address() && unsafe_position<u8>(nonzero)!=u8(0));
    let intervals=ranges==address() ? ProofFactSpan(address(),1u64)
        : ProofFactSpan(proof_range_records(ranges),unsafe_position<ProofRangeStorage>(ranges).count);
    return ProofFactsInput(scalar,identity,ProofFactSpan(origins.records,origins.count),intervals,domain,binding,
        fact_cases,0u64,ProofFactsMode::Output,known,0,0);
}

extern "C" address output_aliases(OutputAliasInput input) on cpu {
    OrderedTree numeric=OrderedTree(address(),0u64,0u64,0u64);
    let binding=unsafe_position<OrderedTree>(input.bindings).count==0u64 ? address() : input.bindings;
    OutputAliasBatch batch=OutputAliasBatch(input,binding,begin_output_renaming(),OrderedTree(address(),0u64,0u64,0u64),
        IdentityKey(IdentityKind::Register,0,0u64,0u64,0u64),address());
    let facts=address_of(numeric);
    let rows=FactProjectionSource(c_function(next_output_alias_rows),c_function(output_alias_row));
    project_fact_sources(address_of(batch),facts,rows);
    if(batch.owned_condition!=address()){clause_release(batch.owned_condition);}
    finish_output_renaming(batch.renaming);
    address result=checked_clause_facts(facts);
    let alternatives=address_of(batch.branches);
    usize index=0u64;
    while(index<batch.branches.count){
        let branch=unsafe_position<address>(condition_slot_at(alternatives,index));
        let combined=combine_clause_both(result,branch);
        clause_release(result);
        clause_release(branch);
        result=combined;
        index+=1u64;
    }
    fact_tree_clear(alternatives);
    return result;
}
