module bootstrap.condition_slot_fields;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;

address retained_condition_case(address node) on cpu {
    clause_retain(node);
    return node;
}

address condition_field(address slots,usize component) on cpu {
    if(component>=unsafe_position<OrderedTree>(slots).count){return address();}
    return unsafe_position<address>(condition_slot_at(slots,component));
}

ProofConditionCases borrowed_condition_cases(address payload) on cpu {
    let view=clause_source(address_of(payload));
    return ProofConditionCases(unsafe_position<address>(view.left),unsafe_position<address>(view.right));
}

address combine_path_case(address original,address path,address environment) on cpu {
    if(environment==address()){return combine_clause_both(original,path);}
    address captured=combine_clause_both(original,environment);
    address result=combine_clause_both(captured,path);
    clause_release(captured);
    return result;
}

ProofConditionCases constrain_condition_cases(address original,address no,address yes,address environment) on cpu {
    if(original==address()){
        return ProofConditionCases(retained_condition_case(no),retained_condition_case(yes));
    }
    let cases=borrowed_condition_cases(original);
    return ProofConditionCases(combine_path_case(cases.no,no,environment),
        combine_path_case(cases.yes,yes,environment));
}

address condition_payload(ProofConditionCases cases) on cpu {
    return clause_pair(StoredClauseKind::Condition,0,cases.no,cases.yes);
}

extern "C" void condition_slots_conjoin(address owner,usize index,address no,address yes) on cpu {
    let original=unsafe_position<address>(condition_slot_at(owner,index));
    let cases=constrain_condition_cases(original,no,yes,address());
    condition_slots_set(owner,index,condition_payload(cases));
}

extern "C" void condition_slots_conjoin_field(address output,usize index,address original) on cpu {
    if(index>=unsafe_position<OrderedTree>(original).count){return;}
    let payload=unsafe_position<address>(condition_slot_at(original,index));
    if(payload!=address()){
        let cases=clause_source(address_of(payload));
        condition_slots_conjoin(output,index,unsafe_position<address>(cases.left),unsafe_position<address>(cases.right));
    }
}

extern "C" void condition_slots_deny(address owner,usize index,u32 branch) on cpu {
    address original=unsafe_position<address>(condition_slot_at(owner,index));
    address other=address();
    if(original==address()){
        OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
        other=clause_facts(address_of(facts));
    }else{
        SourceNode current=clause_source(address_of(original));
        other=retained_condition_case(unsafe_position<address>(branch==0 ? current.right : current.left));
    }
    address blocked=clause_impossible();
    address no=branch==0 ? blocked : other;
    address yes=branch==0 ? other : blocked;
    condition_slots_set(owner,index,clause_pair(StoredClauseKind::Condition,0,no,yes));
}

extern "C" address condition_slots_rows(address owner,address count) on cpu {
    let slots=unsafe_position<OrderedTree>(owner);
    unsafe_position<usize>(count)=slots.count;
    return slots.records;
}
