module bootstrap.condition_slots;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.fact_key;
import bootstrap.clause_storage;
import bootstrap.condition_index;
import bootstrap.output_bindings;
import bootstrap.proof_origins;
import bootstrap.scalar_values;

extern "C" void condition_slots_conjoin_field(address output,usize index,address original) on cpu {
    if(index>=unsafe_position<OrderedTree>(original).count){return;}
    let payload=unsafe_position<address>(condition_slot_at(original,index));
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

address first_condition_origin(address origins,usize index) on cpu {
    if(index>=unsafe_position<OrderedTree>(origins).count){return address();}
    let row=unsafe_position<OrderedTree>(origin_row(origins,index));
    return row.count==0u64 ? address() : row.records;
}

address path_condition_payload(address original,address path,address environment,PathConditionSource source,
    usize index) on cpu requires nonzero(source.shape.scalar) {
    if(original!=address()){return condition_payload(constrain_condition_cases(original,path,path,environment));}
    let scalar=scalar_encoding(source.shape.scalar(source.shape.model,index)).kind;
    if(scalar==ScalarKind::Float){return address();}
    let identity=first_condition_origin(source.origins,index);
    if(identity==address()){return condition_payload(constrain_condition_cases(address(),path,path,address()));}
    if(scalar==ScalarKind::Boolean){
        return condition_payload(ProofConditionCases(bind_fact_to_path(path,identity,FactKind::Boolean,0),
            bind_fact_to_path(path,identity,FactKind::Boolean,1)));
    }
    return condition_payload(ProofConditionCases(bind_fact_to_path(path,identity,FactKind::Zero,0),
        bind_fact_to_path(path,identity,FactKind::NonZero,0)));
}

extern "C" void condition_slots_bind_path(address owner,address path,PathConditionSource source,
    address backing,cfn<address,address> capture) on cpu
    requires nonzero(source.shape.scalar) requires nonzero(capture) {
    let width=source.shape.width;
    if(unsafe_position<OrderedTree>(owner).count<width){condition_slots_resize(owner,width);}
    address environment=address();
    usize index=0u64;
    while(index<width){
        let original=unsafe_position<address>(condition_slot_at(owner,index));
        if(original!=address()&&environment==address()&&backing!=address()){
            environment=capture(backing);
        }
        condition_slots_set(owner,index,path_condition_payload(original,path,environment,source,index));
        index+=1u64;
    }
    if(environment!=address()){clause_release(environment);}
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

extern "C" void normalize_public_proof(address owner,ProofBorrowSpan views,ProofBorrowSpan addresses,
    address context,ProofContractHost host) on cpu
    requires nonzero(host.clause) requires nonzero(host.borrow) requires nonzero(host.storage) {
    usize index=0u64;
    usize count=unsafe_position<OrderedTree>(owner).count;
    while(index<count){
        address slot=condition_slot_at(owner,index);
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

address output_result(address memo,address source) on cpu {
    return contract_memo_emitted(memo,address_bits(unsafe_position<address>(source)),0);
}

address output_condition(address memo,SourceNode node,address no,address yes) on cpu {
    let key = address_bits(unsafe_position<address>(node.condition));
    let previous = contract_memo_emitted(memo,key,0);
    if (previous != address()) { return previous; }
    clause_retain(no);
    clause_retain(yes);
    let result = clause_pair(StoredClauseKind::Condition,0,no,yes);
    remember_contract_emission(memo,key,result);
    return result;
}

address rename_output_facts(address original,address facts,address bindings) on cpu {
    FactCursor cursor = fact_tree_cursor(facts);
    FactKey key;
    let result = unsafe_address(address_bits(address_of(key)));
    address changed = address();
    while (true) {
        changed = fact_tree_next(facts,address_of(cursor),0);
        if (changed == address()) {
            clause_retain(original);
            return original;
        }
        rename_fact_key(changed,result,bindings,c_function(find_output_binding));
        if (order_fact<0>(changed,result) != i32(0)) { break; }
    }

    OrderedTree renamed = OrderedTree(address(),0u64,0u64,0u64);
    let output = address_of(renamed);
    FactCursor prefix = fact_tree_cursor(facts);
    while (true) {
        let fact = fact_tree_next(facts,address_of(prefix),0);
        if (fact == changed) { break; }
        fact_tree_insert(output,fact);
    }
    fact_tree_insert(output,result);
    while (true) {
        let fact = fact_tree_next(facts,address_of(cursor),0);
        if (fact == address()) { break; }
        rename_fact_key(fact,result,bindings,c_function(find_output_binding));
        fact_tree_insert(output,result);
    }
    if (fact_tree_compare(output,facts) == i32(0)) {
        fact_tree_clear(output);
        clause_retain(original);
        return original;
    }
    return checked_clause_facts(output);
}

address rename_output_node(address memo,address original,SourceNode node,address bindings) on cpu {
    if (node.kind == 1 && node.empty == 0) {
        return rename_output_facts(original,query_facts_read(original),bindings);
    }
    if (node.kind >= 2) {
        let left = output_result(memo,node.left);
        let right = output_result(memo,node.right);
        let left_same = left == unsafe_position<address>(node.left);
        let right_same = right == unsafe_position<address>(node.right);
        if (node.kind == 4) {
            let no = output_result(memo,node.no);
            let cases_same = right_same && no == unsafe_position<address>(node.no);
            if (!left_same || !cases_same) {
                let condition = cases_same ? unsafe_position<address>(node.condition)
                    : output_condition(memo,node,no,right);
                return combine_clause_branch(left,condition,node.truth);
            }
        } else if (!left_same || !right_same) {
            return node.kind == 2 ? combine_clause_both(left,right)
                : combine_clause_either(left,right);
        }
    }
    clause_retain(original);
    return original;
}

struct OutputRenameFrame { address payload; u32 expanded; };

address output_frame_slot(TraversalStack stack,usize index) on cpu {
    return unsafe_address(address_bits(stack.records)+index*size_of<OutputRenameFrame>());
}

void push_output_frame(inout TraversalStack stack,OutputRenameFrame frame) on cpu {
    if (stack.length == stack.capacity) { grow_traversal_stack(stack,size_of<OutputRenameFrame>()); }
    unsafe_position<OutputRenameFrame>(output_frame_slot(stack,stack.length)) = frame;
    stack.length += 1u64;
}

address rename_graph_root(address root,address bindings,inout OutputRenaming renaming) on cpu {
    if (unsafe_position<OrderedTree>(bindings).count == 0u64) {
        clause_retain(root);
        return root;
    }
    let memo = address_of(renaming.memo);
    push_output_frame(renaming.stack,OutputRenameFrame(root,0));
    while (renaming.stack.length != 0u64) {
        renaming.stack.length -= 1u64;
        let frame = unsafe_position<OutputRenameFrame>(output_frame_slot(renaming.stack,renaming.stack.length));
        let original = frame.payload;
        let key = address_bits(original);
        if (contract_memo_emitted(memo,key,0) != address()) { continue; }
        let node = clause_source(address_of(original));
        if (frame.expanded == 0 && node.kind >= 2) {
            push_output_frame(renaming.stack,OutputRenameFrame(original,1));
            push_output_frame(renaming.stack,OutputRenameFrame(unsafe_position<address>(node.right),0));
            if (node.kind == 4) { push_output_frame(renaming.stack,OutputRenameFrame(unsafe_position<address>(node.no),0)); }
            push_output_frame(renaming.stack,OutputRenameFrame(unsafe_position<address>(node.left),0));
            continue;
        }
        let result = rename_output_node(memo,original,node,bindings);
        remember_contract_emission(memo,key,result);
    }
    return contract_memo_emitted(memo,address_bits(root),1);
}

OutputRenaming begin_output_renaming() on cpu {
    let empty = IdentityTable(address(),0u64,0u64);
    return OutputRenaming(ContractClauseMemo(empty,empty,empty),TraversalStack(address(),0u64,0u64));
}

void finish_output_renaming(inout OutputRenaming renaming) on cpu {
    traversal_stack_drop(renaming.stack);
    drop_contract_clause_memo(address_of(renaming.memo));
}

ProofConditionCases rename_output_cases(inout OutputRenaming renaming,ProofConditionCases cases,address bindings) on cpu {
    let no=rename_graph_root(cases.no,bindings,renaming);
    let yes=rename_graph_root(cases.yes,bindings,renaming);
    return ProofConditionCases(no,yes);
}

address rename_output_pair(inout OutputRenaming renaming,address no,address yes,address bindings) on cpu {
    let cases=rename_output_cases(renaming,ProofConditionCases(no,yes),bindings);
    return clause_pair(StoredClauseKind::Condition,0,cases.no,cases.yes);
}

extern "C" void rename_output_clauses(address output,OutputClauseSpan roots,address bindings) on cpu {
    OutputRenaming renaming = begin_output_renaming();
    usize index = 0u64;
    while (index < roots.count) {
        let offset = index * size_of<address>();
        let entry = unsafe_address(address_bits(roots.data)+offset);
        let slot = roots.layout == OutputClauseLayout::References ? unsafe_position<address>(entry) : entry;
        let root = unsafe_position<address>(slot);
        let result = rename_graph_root(root,bindings,renaming);
        unsafe_position<address>(unsafe_address(address_bits(output)+offset)) = result;
        index += 1u64;
    }
    finish_output_renaming(renaming);
}

address rename_output_condition(address no,address yes,address bindings) on cpu {
    OutputRenaming renaming = begin_output_renaming();
    let result = rename_output_pair(renaming,no,yes,bindings);
    finish_output_renaming(renaming);
    return result;
}

extern "C" void rename_condition_slots(address output,address original,address bindings) on cpu {
    OutputRenaming renaming=begin_output_renaming();
    usize index=0u64;
    let width=unsafe_position<OrderedTree>(original).count;
    while(index<width){
        let payload=unsafe_position<address>(condition_slot_at(original,index));
        address result=address();
        if(payload!=address()){
            let cases=borrowed_condition_cases(payload);
            result=rename_output_pair(renaming,cases.no,cases.yes,bindings);
        }
        condition_slots_push(output,result);
        index+=1u64;
    }
    finish_output_renaming(renaming);
}

extern "C" void rename_captured_conditions(address output,usize width,address context,
    cfn<address,address,usize> capture,address bindings) on cpu requires nonzero(capture) {
    OrderedTree captured=OrderedTree(address(),0u64,0u64,0u64);
    let slots=address_of(captured);
    usize index=0u64;
    while(index<width){
        condition_slots_push(slots,capture(context,index));
        index+=1u64;
    }
    // The memo keys refer to the captured roots until every slot has been renamed.
    rename_condition_slots(output,slots,bindings);
    condition_slots_clear(slots);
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
    return unsafe_position<address>(condition_slot_at(slots,component));
}

address rename_condition_pair(ProofConditionCases cases,address source,usize output) on cpu {
    OrderedTree bindings=OrderedTree(address(),0u64,0u64,0u64);
    let table=unsafe_address(address_bits(address_of(bindings)));
    let target=make_key_identity(NumericIdentity(IdentityKind::Register,output,0u64,0u64));
    write_output_binding(table,source,unsafe_address(address_bits(address_of(target))));
    let result=rename_output_condition(cases.no,cases.yes,table);
    fact_tree_clear(table);
    clause_release(cases.no);
    clause_release(cases.yes);
    return result;
}

void bind_common_value_condition(CommonConditionOperand operand,usize component,address outputs) on cpu {
    let original=condition_field(operand.slots,component);
    if(original==address()){return;}
    let cases=constrain_condition_cases(original,operand.aliases,operand.aliases,address());
    if(outputs!=address()){
        let target=unsafe_address(address_bits(outputs)+component*size_of<usize>());
        let binding=rename_condition_pair(cases,first_condition_origin(operand.origins,component),unsafe_position<usize>(target));
        condition_slots_set(operand.slots,component,binding);
    }else{
        condition_slots_set(operand.slots,component,condition_payload(cases));
    }
}

extern "C" void bind_common_value_conditions(ProofConditionType shape,CommonConditionOperand left,
    CommonConditionOperand right,address outputs) on cpu requires nonzero(shape.scalar) {
    usize component=0u64;
    while(component<shape.width){
        let kind=scalar_encoding(shape.scalar(shape.model,component)).kind;
        if(kind==ScalarKind::Signed || kind==ScalarKind::Unsigned){
            bind_common_value_condition(left,component,outputs);
            bind_common_value_condition(right,component,outputs);
        }
        component+=1u64;
    }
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

address modeled_condition_field(ModeledConditionOperand operand,usize component,address original) on cpu
    requires nonzero(operand.source.shape.scalar) {
    if(operand.path==address() || component>=operand.source.shape.width){return original;}
    return path_condition_payload(original,operand.path,address(),operand.source,component);
}

extern "C" void join_condition_slots(address output,usize width,ModeledConditionOperand left,
    ModeledConditionOperand right,ProofConditionCases branch) on cpu
    requires nonzero(left.source.shape.scalar) requires nonzero(right.source.shape.scalar) {
    address selected=address();
    usize at=0u64;
    while(at<width){
        let left_original=condition_field(left.proof.slots,at);
        let right_original=condition_field(right.proof.slots,at);
        let left_payload=modeled_condition_field(left,at,left_original);
        let right_payload=modeled_condition_field(right,at,right_original);
        address merged=address();
        if(left_payload!=address() || right_payload!=address()){
            let left_cases=proof_join_cases(left.proof,at,left_payload);
            let right_cases=proof_join_cases(right.proof,at,right_payload);
            ProofConditionCases result;
            if(branch.no!=address()){
                if(selected==address()){selected=share_condition_cases(branch);}
                result=choose_condition_pair(left_cases,right_cases,selected);
            }else{
                result=common_condition_pair(left_cases,right_cases);
            }
            merged=condition_payload(result);
            if(left_payload==address()){clause_release(left_cases.no);clause_release(left_cases.yes);}
            if(right_payload==address()){clause_release(right_cases.no);clause_release(right_cases.yes);}
        }
        if(left_payload!=address() && left_payload!=left_original){clause_release(left_payload);}
        if(right_payload!=address() && right_payload!=right_original){clause_release(right_payload);}
        condition_slots_push(output,merged);
        at+=1u64;
    }
    if(selected!=address()){clause_release(selected);}
}
