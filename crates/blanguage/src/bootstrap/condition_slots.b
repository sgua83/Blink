module bootstrap.condition_slots;
import bootstrap.proof_facts;
import bootstrap.fact_key;
import bootstrap.clause_storage;

address slot_at(address owner,usize index) on cpu {
    return unsafe_address(address_bits(unsafe_position<OrderedTree>(owner).records)+index*size_of<address>());
}

extern "C" address condition_slots_take(address owner,usize index) on cpu {
    address slot=slot_at(owner,index);
    address previous=unsafe_position<address>(slot);
    unsafe_position<address>(slot)=address();
    return previous;
}

void release_condition_slot(address owner,usize index) on cpu {
    address previous=condition_slots_take(owner,index);
    if(previous!=address()){clause_release(previous);}
}

extern "C" void condition_slots_push(address owner,address payload) on cpu {
    address slot=ordered_tree_prepare(owner,size_of<address>());
    unsafe_position<address>(slot)=payload;
    unsafe_position<OrderedTree>(owner).count+=1u64;
}

extern "C" void condition_slots_resize(address owner,usize width) on cpu {
    while(unsafe_position<OrderedTree>(owner).count>width){
        unsafe_position<OrderedTree>(owner).count-=1u64;
        release_condition_slot(owner,unsafe_position<OrderedTree>(owner).count);
    }
    while(unsafe_position<OrderedTree>(owner).count<width){
        condition_slots_push(owner,address());
    }
}

extern "C" void condition_slots_clear(address owner) on cpu {
    condition_slots_resize(owner,0u64);
    fact_tree_clear(owner);
}

extern "C" void condition_slots_copy(address original,address result) on cpu {
    ordered_tree_copy(original,result,size_of<address>());
    usize index=0u64;
    while(index<unsafe_position<OrderedTree>(result).count){
        address payload=unsafe_position<address>(slot_at(result,index));
        if(payload!=address()){clause_retain(payload);}
        index+=1u64;
    }
}

extern "C" void condition_slots_set(address owner,usize index,address payload) on cpu {
    release_condition_slot(owner,index);
    unsafe_position<address>(slot_at(owner,index))=payload;
}

extern "C" void condition_slots_replace_field(address output,usize index,address original,usize source) on cpu {
    address payload=address();
    if(original!=address() && source<unsafe_position<OrderedTree>(original).count){
        payload=unsafe_position<address>(slot_at(original,source));
        if(payload!=address()){clause_retain(payload);}
    }
    condition_slots_set(output,index,payload);
}

extern "C" void condition_slots_move_field(address output,usize index,address original,usize source) on cpu {
    address payload=address();
    if(source<unsafe_position<OrderedTree>(original).count){payload=condition_slots_take(original,source);}
    condition_slots_set(output,index,payload);
}

extern "C" void condition_slots_conjoin_field(address output,usize index,address original) on cpu {
    if(index>=unsafe_position<OrderedTree>(original).count){return;}
    let payload=unsafe_position<address>(slot_at(original,index));
    if(payload!=address()){
        let cases=clause_source(address_of(payload));
        condition_slots_conjoin(output,index,unsafe_position<address>(cases.left),unsafe_position<address>(cases.right));
    }
}

address retained_condition_case(address node) on cpu {
    clause_retain(node);
    return node;
}

address combine_path_case(address original,address path,address environment) on cpu {
    if(environment==address()){return combine_clause_both(original,path);}
    address captured=combine_clause_both(original,environment);
    address result=combine_clause_both(captured,path);
    clause_release(captured);
    return result;
}

void conjoin_slot(address slot,address original,address no,address yes,address environment) on cpu {
    address first=address();
    address second=address();
    if(original==address()){
        first=retained_condition_case(no);
        second=retained_condition_case(yes);
    }else{
        SourceNode current=clause_source(address_of(original));
        first=combine_path_case(unsafe_position<address>(current.left),no,environment);
        second=combine_path_case(unsafe_position<address>(current.right),yes,environment);
        clause_release(original);
    }
    unsafe_position<address>(slot)=clause_pair(StoredClauseKind::Condition,0,first,second);
}

extern "C" void condition_slots_conjoin(address owner,usize index,address no,address yes) on cpu {
    address slot=slot_at(owner,index);
    conjoin_slot(slot,unsafe_position<address>(slot),no,yes,address());
}

address bind_fact_to_path(address path,address identity,FactKind kind,u32 truth) on cpu {
    FactKey key;
    address raw=unsafe_address(address_bits(address_of(key)));
    materialize_fact(FactView(1,kind,identity,address(),address(),address(),0u64,0u64,truth,0),raw);
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    fact_tree_insert(address_of(facts),raw);
    address predicate=clause_facts(address_of(facts));
    address result=combine_clause_both(predicate,path);
    clause_release(predicate);
    return result;
}

extern "C" void condition_slots_bind_path(address owner,usize width,address path,PathConditionSource source) on cpu
    requires nonzero(source.component) requires nonzero(source.capture) {
    if(unsafe_position<OrderedTree>(owner).count<width){condition_slots_resize(owner,width);}
    address environment=address();
    usize index=0u64;
    while(index<width){
        address slot=slot_at(owner,index);
        address original=unsafe_position<address>(slot);
        if(original!=address()){
            if(environment==address()&&source.environment!=address()){
                environment=source.capture(source.environment);
            }
            conjoin_slot(slot,original,path,path,environment);
        }else{
            PathConditionComponent component=source.component(source.context,index);
            if(component.kind!=PathConditionKind::Other){
                address no=address();
                address yes=address();
                if(component.identity==address()){
                    no=retained_condition_case(path);
                    yes=retained_condition_case(path);
                }else if(component.kind==PathConditionKind::Boolean){
                    no=bind_fact_to_path(path,component.identity,FactKind::Boolean,0);
                    yes=bind_fact_to_path(path,component.identity,FactKind::Boolean,1);
                }else{
                    no=bind_fact_to_path(path,component.identity,FactKind::Zero,0);
                    yes=bind_fact_to_path(path,component.identity,FactKind::NonZero,0);
                }
                unsafe_position<address>(slot)=clause_pair(StoredClauseKind::Condition,0,no,yes);
            }
        }
        index+=1u64;
    }
    if(environment!=address()){clause_release(environment);}
}

extern "C" void condition_slots_deny(address owner,usize index,u32 branch) on cpu {
    address original=unsafe_position<address>(slot_at(owner,index));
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

extern "C" void normalize_public_proof(address owner,ProofBorrowSpan views,ProofBorrowSpan addresses,
    address context,ProofContractHost host) on cpu
    requires nonzero(host.clause) requires nonzero(host.borrow) requires nonzero(host.storage) {
    usize index=0u64;
    usize count=unsafe_position<OrderedTree>(owner).count;
    while(index<count){
        address slot=slot_at(owner,index);
        address previous=unsafe_position<address>(slot);
        if(previous!=address()){
            SourceNode cases=clause_source(address_of(previous));
            address no=host.clause(context,unsafe_position<address>(cases.left));
            address yes=host.clause(context,unsafe_position<address>(cases.right));
            unsafe_position<address>(slot)=clause_pair(StoredClauseKind::Condition,0,no,yes);
            clause_release(previous);
        }
        index+=1u64;
    }
    index=0u64;
    while(index<views.count){
        address borrow=unsafe_address(address_bits(views.data)+index*views.stride);
        host.borrow(context,borrow);
        index+=1u64;
    }
    index=0u64;
    while(index<addresses.count){
        address slot=unsafe_address(address_bits(addresses.data)+index*addresses.stride);
        address borrow=host.storage(slot);
        if(borrow!=address()){host.borrow(context,borrow);}
        index+=1u64;
    }
}

ProofConditionCases borrowed_condition_cases(address payload) on cpu {
    let view=clause_source(address_of(payload));
    return ProofConditionCases(unsafe_position<address>(view.left),unsafe_position<address>(view.right));
}

address share_condition_cases(ProofConditionCases cases) on cpu {
    clause_retain(cases.no);
    clause_retain(cases.yes);
    return clause_pair(StoredClauseKind::Condition,0,cases.no,cases.yes);
}

address choose_condition_case(address yes,address no,address selected) on cpu {
    let yes_case=combine_clause_branch(yes,selected,1);
    let no_case=combine_clause_branch(no,selected,0);
    let result=combine_clause_either(yes_case,no_case);
    clause_release(yes_case);
    clause_release(no_case);
    return result;
}

ProofConditionCases choose_condition_pair(ProofConditionCases yes,ProofConditionCases no,address selected) on cpu {
    return ProofConditionCases(choose_condition_case(yes.no,no.no,selected),
        choose_condition_case(yes.yes,no.yes,selected));
}

extern "C" ProofConditionCases select_condition_cases(ProofConditionCases branch,ProofConditionCases yes,ProofConditionCases no) on cpu {
    let selected=share_condition_cases(branch);
    let result=choose_condition_pair(yes,no,selected);
    clause_release(selected);
    return result;
}

address condition_field(address slots,usize component) on cpu {
    if(component>=unsafe_position<OrderedTree>(slots).count){return address();}
    return unsafe_position<address>(slot_at(slots,component));
}

address unconstrained_case() on cpu {
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    return clause_facts(address_of(facts));
}

ProofConditionCases proof_join_cases(ProofConditionOperand operand,usize component,address payload) on cpu {
    if(payload!=address()){return borrowed_condition_cases(payload);}
    u32 known=0;
    if(component<operand.nonzero_count){
        let flag=unsafe_address(address_bits(operand.nonzero)+component);
        known=u32(unsafe_position<u8>(flag)!=u8(0));
    }
    return ProofConditionCases(known!=0 ? clause_impossible() : unconstrained_case(),unconstrained_case());
}

ProofConditionCases common_condition_pair(ProofConditionCases left,ProofConditionCases right) on cpu {
    return ProofConditionCases(combine_clause_either(left.no,right.no),combine_clause_either(left.yes,right.yes));
}

extern "C" ProofConditionCases common_condition_terms(ProofConditionCases first,address terms,usize count) on cpu {
    clause_retain(first.no);
    clause_retain(first.yes);
    ProofConditionCases result=first;
    usize at=0u64;
    while(at<count){
        let slot=unsafe_address(address_bits(terms)+at*size_of<ProofConditionCases>());
        let merged=common_condition_pair(result,unsafe_position<ProofConditionCases>(slot));
        clause_release(result.no);
        clause_release(result.yes);
        result=merged;
        at+=1u64;
    }
    return result;
}

extern "C" ProofConditionCases read_condition_cases(ProofConditionOperand operand,usize component) on cpu {
    let payload=condition_field(operand.slots,component);
    let cases=proof_join_cases(operand,component,payload);
    if(payload!=address()){
        clause_retain(cases.no);
        clause_retain(cases.yes);
    }
    return cases;
}

extern "C" void join_condition_slots(address output,usize width,ProofConditionOperand left,
    ProofConditionOperand right,ProofConditionCases branch) on cpu {
    address selected=address();
    usize at=0u64;
    while(at<width){
        let left_payload=condition_field(left.slots,at);
        let right_payload=condition_field(right.slots,at);
        address merged=address();
        if(left_payload!=address() || right_payload!=address()){
            let left_cases=proof_join_cases(left,at,left_payload);
            let right_cases=proof_join_cases(right,at,right_payload);
            ProofConditionCases result;
            if(branch.no!=address()){
                if(selected==address()){selected=share_condition_cases(branch);}
                result=choose_condition_pair(left_cases,right_cases,selected);
            }else{
                result=common_condition_pair(left_cases,right_cases);
            }
            merged=clause_pair(StoredClauseKind::Condition,0,result.no,result.yes);
            if(left_payload==address()){clause_release(left_cases.no);clause_release(left_cases.yes);}
            if(right_payload==address()){clause_release(right_cases.no);clause_release(right_cases.yes);}
        }
        condition_slots_push(output,merged);
        at+=1u64;
    }
    if(selected!=address()){clause_release(selected);}
}
