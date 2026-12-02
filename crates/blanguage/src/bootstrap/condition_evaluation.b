module bootstrap.condition_evaluation;
import codec.builtin_type;
import bootstrap.clause_storage;
import bootstrap.proof_facts;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

struct TraversalStack { address records; u64 length; u64 capacity; };

struct PostorderFrame { address source; u32 expanded; };

address stack_slot(address records,u64 index,u64 stride) on cpu {
    return unsafe_address(address_bits(records)+index*stride);
}

void stack_push<T>(inout TraversalStack stack,T value) on cpu {
    u64 stride=size_of<T>();
    if(stack.length==stack.capacity){
        u64 limit=9223372036854775807u64/stride;
        if(stack.length==limit){abort();return;}
        u64 capacity=stack.capacity==0u64?4u64:stack.length+min(stack.length,limit-stack.length);
        address records=stack.capacity==0u64
            ? HeapAlloc(GetProcessHeap(),0,capacity*stride)
            : HeapReAlloc(GetProcessHeap(),0,stack.records,capacity*stride);
        if(records==address()){abort();return;}
        stack.records=records;
        stack.capacity=capacity;
    }
    unsafe_position<T>(stack_slot(stack.records,stack.length,stride))=value;
    stack.length+=1u64;
}

T stack_pop<T>(inout TraversalStack stack) on cpu {
    stack.length-=1u64;
    return unsafe_position<T>(stack_slot(stack.records,stack.length,size_of<T>()));
}

address postorder_right(SourceNode node,bool visit_branch_case) on cpu {
    if(node.kind!=4){return node.right;}
    if(!visit_branch_case){return address();}
    return node.truth==0 ? node.no : node.right;
}

address clause_postorder_step(inout TraversalStack stack,address table,bool visit_branch_case) on cpu {
    while(stack.length!=0u64){
        PostorderFrame frame=stack_pop<PostorderFrame>(stack);
        // Descendants finish before this frame and cannot visit their ancestor.
        if(frame.expanded!=0){return frame.source;}
        if(evaluation_complete(table,frame.source)!=0){continue;}
        SourceNode source=clause_source(frame.source);
        if(source.kind<2){return frame.source;}
        let right=postorder_right(source,visit_branch_case);
        stack_push(stack,PostorderFrame(frame.source,1));
        if(right!=address()){stack_push(stack,PostorderFrame(right,0));}
        stack_push(stack,PostorderFrame(source.left,0));
    }
    return address();
}

u64 numbered_clause_key(address clause) on cpu {
    return address_bits(unsafe_position<address>(clause));
}

void traversal_stack_drop(inout TraversalStack stack) on cpu {
    address records=stack.records;
    if(records!=address()){HeapFree(GetProcessHeap(),0,records);}
}

extern "C" FactView ordered_fact_equal(FactView value,i32 order) on cpu {
 FactView key=value;key.kind=FactKind::Equal;
 if(order>i32(0)){address first=key.first;key.first=key.second;key.second=first;}
 return key;
}
extern "C" FactView complement_fact(FactView value,address unsigned32,i32 order) on cpu {
 FactView fact=value;
 if(fact.kind==FactKind::Minimum){
  if(fact.value==0u64){fact.present=0;}else{fact.kind=FactKind::Maximum;fact.value-=1u64;}
 }else if(fact.kind==FactKind::Maximum){
  if(fact.value==fact.mask){fact.present=0;}else{fact.kind=FactKind::Minimum;fact.value+=1u64;}
 }else if(fact.kind==FactKind::NonZero){fact.kind=FactKind::Zero;
 }else if(fact.kind==FactKind::Zero){fact.kind=FactKind::NonZero;
 }else if(fact.kind==FactKind::Boolean||fact.kind==FactKind::Predicate){fact.flag=1-fact.flag;
 }else if(fact.kind==FactKind::Equal){fact.kind=FactKind::NotEqual;
 }else if(fact.kind==FactKind::NotEqual){fact=ordered_fact_equal(fact,order);
 }else if(fact.kind==FactKind::Below){
  address first=fact.first;fact.first=fact.second;fact.second=first;fact.flag=1-fact.flag;
 }else if(fact.kind==FactKind::Index){
  if(fact.fixed!=0){fact.kind=FactKind::Minimum;fact.scalar=unsigned32;}else{fact.kind=FactKind::Outside;}
 }else if(fact.kind==FactKind::Outside){fact.kind=FactKind::Index;}
 return fact;
}


struct EvaluationPlan {
    u32 kind;
    address facts;
    address left;
    address right;
    EvaluatedCondition branch;
};

struct ConditionEvaluationEntry {
    address key;
    EvaluationPlan plan;
    EvaluatedCondition result;
    usize consumers;
    address next;
};

extern "C" i32 order_condition_evaluation(address key,address slot) on cpu {
    let first=address_bits(key);
    let second=address_bits(unsafe_position<ConditionEvaluationEntry>(slot).key);
    if(first==second){return i32(0);}
    return first<second ? -i32(1) : i32(1);
}

OrderedPlace evaluation_place(address table,address key) on cpu {
    return ordered_tree_seek(table,size_of<OrderedNode>()+size_of<ConditionEvaluationEntry>(),
        key,c_function(order_condition_evaluation));
}

u32 evaluation_complete(address table,address source) on cpu {
    let payload=unsafe_position<address>(source);
    return u32(evaluation_place(table,payload).entry!=address());
}
void evaluation_consumed(address slot) on cpu {
    usize remaining=unsafe_position<ConditionEvaluationEntry>(slot).consumers-1u64;
    unsafe_position<ConditionEvaluationEntry>(slot).consumers=remaining;
    if(remaining==0u64){
        let result=unsafe_position<ConditionEvaluationEntry>(slot).result;
        clause_release(result.no);
        if(result.yes!=address()){clause_release(result.yes);}
    }
}

address empty_evaluation_clause() on cpu {
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    return clause_facts(address_of(empty));
}

address negate_evaluation_facts(address source) on cpu {
    u8 unsigned32=u8(u32(BuiltinScalar::U32));
    address result=clause_impossible();
    FactCursor cursor=fact_tree_cursor(source);
    while(true){
        let input=fact_tree_next(source,address_of(cursor),0);
        if(input==address()){return result;}
        let fact=inspect_fact(input);
        let order=fact.kind==FactKind::NotEqual ? order_identity(fact.first,fact.second) : i32(0);
        let opposite=complement_fact(fact,address_of(unsigned32),order);
        if(opposite.present!=0){
            FactKey key;
            let raw=unsafe_address(address_bits(address_of(key)));
            materialize_fact(opposite,raw);
            OrderedTree single=OrderedTree(address(),0u64,0u64,0u64);
            fact_tree_insert(address_of(single),raw);
            let alternative=checked_clause_facts(address_of(single));
            let output=combine_clause_either(result,alternative);
            clause_release(result);
            clause_release(alternative);
            result=output;
        }
    }
}

EvaluatedCondition evaluation_leaf(address payload,u32 kind,address facts,bool execution) on cpu {
    if(kind==0){
        return EvaluatedCondition(empty_evaluation_clause(),execution ? clause_impossible() : address());
    }
    address yes=address();
    if(execution){
        yes=payload;
        clause_retain(yes);
    }
    return EvaluatedCondition(negate_evaluation_facts(facts),yes);
}

EvaluatedCondition evaluation_pair(u32 kind,EvaluatedCondition left,EvaluatedCondition right,bool execution) on cpu {
    if(kind==3){
        return EvaluatedCondition(combine_clause_both(left.no,right.no),
            execution ? combine_clause_either(left.yes,right.yes) : address());
    }
    return EvaluatedCondition(combine_clause_either(left.no,right.no),
        execution ? combine_clause_both(left.yes,right.yes) : address());
}

EvaluatedCondition evaluation_branch_cases(SourceNode node) on cpu {
    let no=unsafe_position<address>(node.no);
    let yes=unsafe_position<address>(node.right);
    return node.truth==0 ? EvaluatedCondition(yes,no) : EvaluatedCondition(no,yes);
}

EvaluationPlan make_plan(address table,SourceNode node,bool execution) on cpu {
    EvaluatedCondition branch=EvaluatedCondition(address(),address());
    if(node.kind<=1){return EvaluationPlan(node.kind,node.left,address(),address(),branch);}
    let left=unsafe_position<address>(node.left);
    let left_slot=evaluation_place(table,left).entry;
    unsafe_position<ConditionEvaluationEntry>(left_slot).consumers+=1u64;
    let source=postorder_right(node,!execution);
    if(source==address()){
        return EvaluationPlan(node.kind,address(),left,address(),evaluation_branch_cases(node));
    }
    let right=unsafe_position<address>(source);
    let right_slot=evaluation_place(table,right).entry;
    unsafe_position<ConditionEvaluationEntry>(right_slot).consumers+=1u64;
    return EvaluationPlan(node.kind,address(),left,right,branch);
}

address index_evaluation_nodes(address root,inout OrderedTree results,bool execution) on cpu {
    TraversalStack stack=TraversalStack(address(),0u64,0u64);
    stack_push(stack,PostorderFrame(root,0));
    let table=address_of(results);
    let stride=size_of<OrderedNode>()+size_of<ConditionEvaluationEntry>();
    address first=address();
    address previous=address();
    while(true) {
        let source=clause_postorder_step(stack,table,!execution);
        if(source==address()){break;}
        let payload=unsafe_position<address>(source);
        let plan=make_plan(table,clause_source(source),execution);
        if(previous!=address()){
            let last=evaluation_place(table,previous).entry;
            unsafe_position<ConditionEvaluationEntry>(last).next=payload;
        }else{
            first=payload;
        }
        let place=evaluation_place(table,payload);
        let slot=ordered_tree_insert_slot(table,stride,place.parent,place.order);
        unsafe_position<ConditionEvaluationEntry>(slot)=ConditionEvaluationEntry(payload,plan,
            EvaluatedCondition(address(),address()),0u64,address());
        previous=payload;
    }
    traversal_stack_drop(stack);
    return first;
}

EvaluatedCondition resolve_evaluation_plan(address table,EvaluationPlan plan,bool execution) on cpu {
    let left_slot=evaluation_place(table,plan.left).entry;
    let left=unsafe_position<ConditionEvaluationEntry>(left_slot).result;
    if(execution && plan.kind==4) {
        let output=evaluation_pair(plan.kind,left,plan.branch,execution);
        evaluation_consumed(left_slot);
        return output;
    }
    let right_slot=evaluation_place(table,plan.right).entry;
    let right=unsafe_position<ConditionEvaluationEntry>(right_slot).result;
    let output=evaluation_pair(plan.kind,left,right,execution);
    evaluation_consumed(right_slot);
    evaluation_consumed(left_slot);
    return output;
}

EvaluatedCondition evaluate_condition_graph(address root,bool execution) on cpu {
    OrderedTree results=OrderedTree(address(),0u64,0u64,0u64);
    address payload=index_evaluation_nodes(root,results,execution);
    let table=address_of(results);
    while(true) {
        let slot=evaluation_place(table,payload).entry;
        let item=unsafe_position<ConditionEvaluationEntry>(slot);
        let plan=item.plan;
        let output=plan.kind<2 ? evaluation_leaf(payload,plan.kind,plan.facts,execution)
            : resolve_evaluation_plan(table,plan,execution);
        payload=item.next;
        if(payload==address()){
            fact_tree_clear(table);
            return output;
        }
        unsafe_position<ConditionEvaluationEntry>(slot).result=output;
    }
}
extern "C" address negate_graph(address root) on cpu {
    return evaluate_condition_graph(root,false).no;
}

extern "C" EvaluatedCondition execution_condition(address root) on cpu {
    return evaluate_condition_graph(root,true);
}

