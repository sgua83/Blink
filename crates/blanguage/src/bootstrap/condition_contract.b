module bootstrap.condition_contract;
import codec.builtin_type;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.fact_key;
import bootstrap.scalar_values;
import bootstrap.clause_storage;
import bootstrap.condition_index;
import bootstrap.contract_apply;
import bootstrap.contract_codec;
import bootstrap.condition_evaluation;

struct ContractDescriptions { OrderedTree scalars; OrderedTree lengths; };
struct ContractNormalizer {
    ContractDescriptions descriptions;
    OrderedTree decisions;
    ContractOperationMemo operations;
    ContractClauseMemo memo;
};

enum ContractVariableKind:u32 { Range=0; Atom=1; };
struct ContractVariableKey { ContractVariableKind kind; FactKey payload; };
struct ContractEnd { u64 low; u64 high; };
struct DecisionCellPair { ContractDecisionCell a; ContractDecisionCell b; };
struct DecisionCellTriple { ContractDecisionCell a; ContractDecisionCell b; ContractDecisionCell c; };
struct EmitWork { usize index; u32 ready; };
struct ImportWork { address clause; TraversalStack operands; u32 fold; u32 either; usize next; usize result; };

address physical_slot(address value) on cpu {
    return unsafe_address(address_bits(value));
}

bool contract_end_equal(ContractEnd a,ContractEnd b) on cpu {
    return a.high==b.high&&a.low==b.low;
}

ContractEnd end_plus_one(u64 value) on cpu {
    return value==18446744073709551615u64
        ? ContractEnd(0u64,1u64)
        : ContractEnd(value+1u64,0u64);
}

bool same_scalar_byte(address a,address b) on cpu {
    return unsafe_position<u8>(a)==unsafe_position<u8>(b);
}

BinaryOperation predicate_operation(u8 op) on cpu {
    if(op==u8(0)){return BinaryOperation::Equal;}
    if(op==u8(1)){return BinaryOperation::NotEqual;}
    if(op==u8(2)){return BinaryOperation::Less;}
    if(op==u8(3)){return BinaryOperation::Greater;}
    if(op==u8(4)){return BinaryOperation::LessEqual;}
    return BinaryOperation::GreaterEqual;
}

InternalOperand read_contract_operand(address op) on cpu {
    u64 b=address_bits(op);
    if(unsafe_position<u32>(op)==0){
        return InternalOperand(unsafe_address(b+8u64),0u64,address(),0);
    }
    return InternalOperand(address(),unsafe_position<u64>(unsafe_address(b+8u64)),
        unsafe_address(b+4u64),1);
}

usize contract_operation(address normal,usize left,usize right,u32 either) on cpu {
    address decisions=address_of(unsafe_position<ContractNormalizer>(normal).decisions);
    address operations=address_of(unsafe_position<ContractNormalizer>(normal).operations);
    return apply_contract_decisions(decisions,operations,left,right,either);
}

usize contract_invert(address normal,usize root) on cpu {
    address decisions=address_of(unsafe_position<ContractNormalizer>(normal).decisions);
    address memo=address_of(unsafe_position<ContractNormalizer>(normal).memo);
    return negate_contract_decision(decisions,memo,root);
}

usize contract_atom_key(address normal,address key) on cpu {
    ContractVariableKey variable;
    address var_slot=physical_slot(address_of(variable));
    unsafe_position<ContractVariableKind>(var_slot)=ContractVariableKind::Atom;
    unsafe_position<FactKey>(unsafe_address(address_bits(var_slot)+8u64))=unsafe_position<FactKey>(key);
    DecisionCellPair cells=DecisionCellPair(
        ContractDecisionCell(1u64,0u64,0u64),
        ContractDecisionCell(2u64,0u64,1u64));
    address decisions=address_of(unsafe_position<ContractNormalizer>(normal).decisions);
    return normalize_contract_decision(decisions,
        ContractDecision(var_slot,physical_slot(address_of(cells)),2u64));
}

usize contract_atom_signed_key(address normal,address key,u32 truth) on cpu {
    usize value=contract_atom_key(normal,key);
    return truth!=0?value:contract_invert(normal,value);
}

usize contract_range_node(address normal,address identity,address scalar,u64 upper,u64 mask) on cpu {
    ContractVariableKey variable;
    address var_slot=physical_slot(address_of(variable));
    unsafe_position<ContractVariableKind>(var_slot)=ContractVariableKind::Range;
    address payload=unsafe_address(address_bits(var_slot)+8u64);
    unsafe_position<IdentityKey>(payload)=unsafe_position<IdentityKey>(identity);
    unsafe_position<u8>(unsafe_address(address_bits(payload)+32u64))=unsafe_position<u8>(scalar);
    ContractEnd cut=end_plus_one(upper);
    ContractEnd limit=end_plus_one(mask);
    DecisionCellPair cells=DecisionCellPair(
        ContractDecisionCell(cut.low,cut.high,1u64),
        ContractDecisionCell(limit.low,limit.high,0u64));
    address decisions=address_of(unsafe_position<ContractNormalizer>(normal).decisions);
    return normalize_contract_decision(decisions,
        ContractDecision(var_slot,physical_slot(address_of(cells)),2u64));
}

usize contract_cut(address normal,address identity,address scalar,u64 upper,u64 mask) on cpu {
    if(upper>=mask){return 1u64;}
    return contract_range_node(normal,identity,scalar,upper,mask);
}

usize contract_minimum(address normal,address identity,address scalar,u64 lower,u64 mask) on cpu {
    if(lower==0u64){return 1u64;}
    return contract_invert(normal,contract_cut(normal,identity,scalar,lower-1u64,mask));
}

usize contract_zero(address normal,address identity,address scalar,FactScalarView info) on cpu {
    u64 zero=info.bias;
    usize upper=contract_cut(normal,identity,scalar,zero,info.mask);
    usize lower=contract_minimum(normal,identity,scalar,zero,info.mask);
    return contract_operation(normal,lower,upper,0);
}

usize contract_less(address normal,address a,address b,address scalar,u64 mask) on cpu {
    if(order_identity(a,b)==i32(0)){return 0u64;}
    FactKey key;
    address slot=physical_slot(address_of(key));
    u64 kb=address_bits(slot);
    unsafe_position<FactKind>(slot)=FactKind::Below;
    unsafe_position<IdentityKey>(unsafe_address(kb+8u64))=unsafe_position<IdentityKey>(a);
    unsafe_position<IdentityKey>(unsafe_address(kb+40u64))=unsafe_position<IdentityKey>(b);
    unsafe_position<u8>(unsafe_address(kb+72u64))=u8(1);
    unsafe_position<u8>(unsafe_address(kb+73u64))=unsafe_position<u8>(scalar);
    usize relation=contract_atom_key(normal,slot);
    usize before=contract_cut(normal,a,scalar,mask-1u64,mask);
    usize after=contract_minimum(normal,b,scalar,1u64,mask);
    relation=contract_operation(normal,relation,before,0);
    return contract_operation(normal,relation,after,0);
}

usize contract_comparison_less(address normal,InternalOperand a,InternalOperand b,address scalar,FactScalarView info) on cpu {
    if(a.is_constant==0&&b.is_constant==0){
        return contract_less(normal,a.identity,b.identity,scalar,info.mask);
    }
    if(a.is_constant==0){
        u64 order=(b.bits&info.mask)^info.bias;
        return order!=0u64?contract_cut(normal,a.identity,scalar,order-1u64,info.mask):0u64;
    }
    if(b.is_constant==0){
        u64 order=(a.bits&info.mask)^info.bias;
        return order!=info.mask?contract_minimum(normal,b.identity,scalar,order+1u64,info.mask):0u64;
    }
    return ((a.bits&info.mask)^info.bias)<((b.bits&info.mask)^info.bias)?1u64:0u64;
}

bool contract_compare_ready(FactScalarView info,address scalar,InternalOperand a,InternalOperand b) on cpu {
    if(info.kind>=2){return false;}
    if(a.is_constant!=0&&!same_scalar_byte(a.scalar,scalar)){return false;}
    if(b.is_constant!=0&&!same_scalar_byte(b.scalar,scalar)){return false;}
    return true;
}

usize contract_compare_valid(address normal,BinaryOperation operation,address scalar,FactScalarView info,InternalOperand a,InternalOperand b) on cpu {
    bool need_ab=operation!=BinaryOperation::Greater&&operation!=BinaryOperation::LessEqual;
    bool need_ba=operation!=BinaryOperation::Less&&operation!=BinaryOperation::GreaterEqual;
    usize ab=need_ab?contract_comparison_less(normal,a,b,scalar,info):0u64;
    usize ba=need_ba?contract_comparison_less(normal,b,a,scalar,info):0u64;
    if(operation==BinaryOperation::Less){return ab;}
    if(operation==BinaryOperation::Greater){return ba;}
    if(operation==BinaryOperation::LessEqual){return contract_invert(normal,ba);}
    if(operation==BinaryOperation::GreaterEqual){return contract_invert(normal,ab);}
    usize diff=contract_operation(normal,ab,ba,1);
    return operation==BinaryOperation::Equal?contract_invert(normal,diff):diff;
}

extern "C" usize contract_normalizer_apply_predicate(address normal,usize current,address entry) on cpu {
    u64 eb=address_bits(entry);
    address payload=unsafe_address(eb+8u64);
    u32 truth=u32(unsafe_position<u8>(unsafe_address(eb+96u64)));
    address scalar=unsafe_address(eb+9u64);
    BinaryOperation operation=predicate_operation(unsafe_position<u8>(payload));
    InternalOperand left=read_contract_operand(unsafe_address(eb+16u64));
    InternalOperand right=read_contract_operand(unsafe_address(eb+56u64));
    FactScalarView info=inspect_fact_scalar(scalar);
    if(!contract_compare_ready(info,scalar,left,right)){
        FactKey key=unsafe_position<FactKey>(entry);
        address slot=physical_slot(address_of(key));
        unsafe_position<u8>(unsafe_address(address_bits(slot)+96u64))=u8(1);
        return contract_operation(normal,current,contract_atom_signed_key(normal,slot,truth),0);
    }
    usize value=contract_compare_valid(normal,operation,scalar,info,left,right);
    return contract_operation(normal,current,truth!=0?value:contract_invert(normal,value),0);
}

usize contract_value_below(address normal,address a,address b,address scalar,u64 mask,bool strict) on cpu {
    if(strict){return contract_less(normal,a,b,scalar,mask);}
    return contract_invert(normal,contract_less(normal,b,a,scalar,mask));
}

usize contract_fact_index_atom(address normal,address entry,bool is_index) on cpu {
    FactKey key=unsafe_position<FactKey>(entry);
    address slot=physical_slot(address_of(key));
    unsafe_position<FactKind>(slot)=FactKind::Index;
    return contract_atom_signed_key(normal,slot,is_index?1:0);
}

usize contract_apply_index_compare(address normal,usize current,address descriptions,address u32_addr,address entry,bool is_index,address target,bool strict) on cpu {
    address first=unsafe_address(address_bits(entry)+8u64);
    address scalar=described_contract_integer(descriptions,first,u32_addr);
    address other=described_contract_integer(descriptions,target,u32_addr);
    if(scalar==address()||other==address()||!same_scalar_byte(scalar,other)){
        return contract_operation(normal,current,contract_fact_index_atom(normal,entry,is_index),0);
    }
    FactScalarView info=inspect_fact_scalar(scalar);
    if(info.kind!=0){return contract_operation(normal,current,contract_fact_index_atom(normal,entry,is_index),0);}
    usize value=contract_value_below(normal,first,target,scalar,info.mask,strict);
    return contract_operation(normal,current,is_index?value:contract_invert(normal,value),0);
}

address contract_index_target(address descriptions,address payload,DomainKind kind,inout u32 strict) on cpu {
    u64 b=address_bits(payload);
    if(kind==DomainKind::Upper){
        u32 distance=unsafe_position<u32>(unsafe_address(b+40u64));
        if(distance<=1){
            strict=distance!=0?1:0;
            return unsafe_address(b+8u64);
        }
        return address();
    }
    if(kind==DomainKind::ApplicationData||kind==DomainKind::ApplicationLength){
        address length=described_contract_length(descriptions,unsafe_address(b+8u64));
        if(length!=address()){
            strict=kind==DomainKind::ApplicationData?1:0;
            return physical_slot(length);
        }
    }
    return address();
}

extern "C" usize contract_normalizer_apply_index(address normal,usize current,address entry) on cpu {
    u8 u32_tag=u8(u32(BuiltinScalar::U32));
    address u32_addr=physical_slot(address_of(u32_tag));
    address descriptions=address_of(unsafe_position<ContractNormalizer>(normal).descriptions);
    bool is_index=unsafe_position<FactKind>(entry)==FactKind::Index;
    u64 eb=address_bits(entry);
    address first=unsafe_address(eb+8u64);
    address payload=unsafe_address(eb+40u64);
    DomainKind kind=unsafe_position<DomainKind>(payload);
    if(kind==DomainKind::Fixed){
        u32 count=unsafe_position<u32>(unsafe_address(eb+44u64));
        usize value=count!=0?contract_cut(normal,first,u32_addr,u64(count)-1u64,4294967295u64):0u64;
        return contract_operation(normal,current,is_index?value:contract_invert(normal,value),0);
    }
    u32 strict=0;
    address target=contract_index_target(descriptions,payload,kind,strict);
    if(target!=address()){
        return contract_apply_index_compare(normal,current,descriptions,u32_addr,entry,is_index,target,strict!=0);
    }
    return contract_operation(normal,current,contract_fact_index_atom(normal,entry,is_index),0);
}

usize contract_apply_zero_identity(address normal,usize current,address descriptions,address u32_addr,address first,bool is_zero) on cpu {
    address scalar=described_contract_integer(descriptions,first,u32_addr);
    if(scalar!=address()){
        usize zero=contract_zero(normal,first,scalar,inspect_fact_scalar(scalar));
        return contract_operation(normal,current,is_zero?zero:contract_invert(normal,zero),0);
    }
    FactKey key;
    address slot=physical_slot(address_of(key));
    u64 kb=address_bits(slot);
    unsafe_position<IdentityKey>(unsafe_address(kb+8u64))=unsafe_position<IdentityKey>(first);
    if(described_contract_boolean(descriptions,first)!=0){
        unsafe_position<FactKind>(slot)=FactKind::Boolean;
        unsafe_position<u8>(unsafe_address(kb+40u64))=u8(1);
        return contract_operation(normal,current,contract_atom_signed_key(normal,slot,is_zero?0:1),0);
    }
    unsafe_position<FactKind>(slot)=FactKind::Zero;
    return contract_operation(normal,current,contract_atom_signed_key(normal,slot,is_zero?1:0),0);
}

extern "C" usize contract_normalizer_apply_zero(address normal,usize current,address entry) on cpu {
    u8 u32_tag=u8(u32(BuiltinScalar::U32));
    address u32_addr=physical_slot(address_of(u32_tag));
    address descriptions=address_of(unsafe_position<ContractNormalizer>(normal).descriptions);
    bool is_zero=unsafe_position<FactKind>(entry)==FactKind::Zero;
    return contract_apply_zero_identity(normal,current,descriptions,u32_addr,unsafe_address(address_bits(entry)+8u64),is_zero);
}

extern "C" usize contract_normalizer_apply_equal(address normal,usize current,address entry) on cpu {
    bool is_equal=unsafe_position<FactKind>(entry)==FactKind::Equal;
    u64 eb=address_bits(entry);
    address first=unsafe_address(eb+8u64);
    address second=unsafe_address(eb+40u64);
    i32 ord=order_identity(first,second);
    u32 truth=is_equal?1:0;
    if(ord==i32(0)){return contract_operation(normal,current,usize(truth),0);}
    FactKey key;
    address slot=physical_slot(address_of(key));
    u64 kb=address_bits(slot);
    unsafe_position<FactKind>(slot)=FactKind::Equal;
    if(ord>i32(0)){
        unsafe_position<IdentityKey>(unsafe_address(kb+8u64))=unsafe_position<IdentityKey>(second);
        unsafe_position<IdentityKey>(unsafe_address(kb+40u64))=unsafe_position<IdentityKey>(first);
    }else{
        unsafe_position<IdentityKey>(unsafe_address(kb+8u64))=unsafe_position<IdentityKey>(first);
        unsafe_position<IdentityKey>(unsafe_address(kb+40u64))=unsafe_position<IdentityKey>(second);
    }
    return contract_operation(normal,current,contract_atom_signed_key(normal,slot,truth),0);
}

extern "C" usize contract_normalizer_apply_bound(address normal,usize current,address entry) on cpu {
    u8 u32_tag=u8(u32(BuiltinScalar::U32));
    address u32_addr=physical_slot(address_of(u32_tag));
    address descriptions=address_of(unsafe_position<ContractNormalizer>(normal).descriptions);
    bool is_minimum=unsafe_position<FactKind>(entry)==FactKind::Minimum;
    u64 eb=address_bits(entry);
    address first=unsafe_address(eb+8u64);
    address scalar=unsafe_address(eb+40u64);
    u64 value=unsafe_position<u64>(unsafe_address(eb+48u64));
    FactScalarView info=inspect_fact_scalar(scalar);
    if(info.kind==0){
        if(is_minimum&&value==1u64){return contract_apply_zero_identity(normal,current,descriptions,u32_addr,first,false);}
        if(!is_minimum&&value==0u64){return contract_apply_zero_identity(normal,current,descriptions,u32_addr,first,true);}
    }
    usize bound=is_minimum
        ? contract_minimum(normal,first,scalar,value,info.mask)
        : contract_cut(normal,first,scalar,value,info.mask);
    return contract_operation(normal,current,bound,0);
}

extern "C" usize contract_normalizer_apply_below(address normal,usize current,address entry) on cpu {
    u64 eb=address_bits(entry);
    address first=unsafe_address(eb+8u64);
    address second=unsafe_address(eb+40u64);
    bool strict=unsafe_position<u8>(unsafe_address(eb+72u64))!=u8(0);
    address scalar=unsafe_address(eb+73u64);
    FactScalarView info=inspect_fact_scalar(scalar);
    if(info.kind<2){
        return contract_operation(normal,current,contract_value_below(normal,first,second,scalar,info.mask,strict),0);
    }
    return contract_operation(normal,current,contract_atom_key(normal,entry),0);
}

extern "C" usize contract_normalizer_apply_boolean(address normal,usize current,address entry) on cpu {
    u32 truth=u32(unsafe_position<u8>(unsafe_address(address_bits(entry)+40u64)));
    FactKey key=unsafe_position<FactKey>(entry);
    address slot=physical_slot(address_of(key));
    unsafe_position<u8>(unsafe_address(address_bits(slot)+40u64))=u8(1);
    return contract_operation(normal,current,contract_atom_signed_key(normal,slot,truth),0);
}

extern "C" usize contract_normalizer_apply_atom(address normal,usize current,address entry) on cpu {
    return contract_operation(normal,current,contract_atom_key(normal,entry),0);
}

cfn<usize,address,usize,address> contract_fact_handler(FactKind kind) on cpu {
    if(kind==FactKind::Minimum||kind==FactKind::Maximum){return c_function(contract_normalizer_apply_bound);}
    if(kind==FactKind::Zero||kind==FactKind::NonZero){return c_function(contract_normalizer_apply_zero);}
    if(kind==FactKind::Equal||kind==FactKind::NotEqual){return c_function(contract_normalizer_apply_equal);}
    if(kind==FactKind::Below){return c_function(contract_normalizer_apply_below);}
    if(kind==FactKind::Predicate){return c_function(contract_normalizer_apply_predicate);}
    if(kind==FactKind::Index||kind==FactKind::Outside){return c_function(contract_normalizer_apply_index);}
    if(kind==FactKind::Boolean){return c_function(contract_normalizer_apply_boolean);}
    return c_function(contract_normalizer_apply_atom);
}

usize contract_apply_fact(address normal,usize current,address entry) on cpu {
    cfn<usize,address,usize,address> handler=contract_fact_handler(unsafe_position<FactKind>(entry));
    return handler(normal,current,entry);
}

u32 contract_unary_entry(address entry) on cpu {
    FactKind kind=unsafe_position<FactKind>(entry);
    u64 eb=address_bits(entry);
    if(kind==FactKind::Minimum||kind==FactKind::Maximum||kind==FactKind::Zero||kind==FactKind::NonZero||kind==FactKind::Boolean){return 1;}
    if(kind==FactKind::Index||kind==FactKind::Outside){return unsafe_position<DomainKind>(unsafe_address(eb+40u64))==DomainKind::Fixed?1:0;}
    if(kind==FactKind::Predicate){
        return unsafe_position<u32>(unsafe_address(eb+16u64))!=0||unsafe_position<u32>(unsafe_address(eb+56u64))!=0?1:0;
    }
    return 0;
}

u32 contract_all_unary_tree(address facts_tree) on cpu {
    FactCursor cursor=fact_tree_cursor(facts_tree);
    while(true){
        address entry=fact_tree_next(facts_tree,address_of(cursor),0);
        if(entry==address()){return 1;}
        if(contract_unary_entry(entry)==0){return 0;}
    }
}

void push_address(inout TraversalStack stack,address value) on cpu {
    address slot=traversal_append(stack,size_of<address>());
    unsafe_position<address>(slot)=value;
}

TraversalStack collect_contract_operands(address memo,address root,u32 either) on cpu {
    TraversalStack pending=TraversalStack(address(),0u64,0u64);
    TraversalStack priority=TraversalStack(address(),0u64,0u64);
    TraversalStack remaining=TraversalStack(address(),0u64,0u64);
    HashTable seen=HashTable(address(),0u64,0u64);
    push_address(pending,root);
    while(pending.length!=0u64){
        address clause=unsafe_position<address>(traversal_pop(pending,size_of<address>()));
        if(hash_table_bind(address_of(seen),address_bits(clause),1u64)!=0u64){continue;}
        SourceNode node=clause_source(address_of(clause));
        bool flatten=(either==0&&(node.kind==2||node.kind==4))||(either!=0&&node.kind==3);
        if(flatten&&contract_memo_imported(memo,clause)==18446744073709551615u64){
            address second=node.kind==4&&node.truth==0?node.no:node.right;
            push_address(pending,unsafe_position<address>(physical_slot(second)));
            push_address(pending,unsafe_position<address>(physical_slot(node.left)));
        }else{
            u32 high=node.kind==0?1:0;
            if(node.kind==1){high=contract_all_unary_tree(physical_slot(node.left));}
            if(high!=0){push_address(priority,clause);}else{push_address(remaining,clause);}
        }
    }
    usize i=0u64;
    while(i<remaining.length){
        push_address(priority,unsafe_position<address>(stack_slot(remaining.records,i,size_of<address>())));
        i+=1u64;
    }
    hash_table_drop(address_of(seen));
    traversal_stack_drop(remaining);
    traversal_stack_drop(pending);
    return priority;
}

void push_import_work(inout TraversalStack stack,ImportWork work) on cpu {
    address slot=traversal_append(stack,size_of<ImportWork>());
    unsafe_position<ImportWork>(slot)=work;
}

usize import_facts_phase(address normal,address facts_tree,usize initial,u32 want_unary) on cpu {
    usize result=initial;
    FactCursor cursor=fact_tree_cursor(facts_tree);
    while(true){
        address entry=fact_tree_next(facts_tree,address_of(cursor),0);
        if(entry==address()){return result;}
        if(contract_unary_entry(entry)==want_unary){
            result=contract_apply_fact(normal,result,entry);
        }
    }
}

usize import_facts_clause(address normal,address facts_tree) on cpu {
    usize result=import_facts_phase(normal,facts_tree,1u64,1);
    return import_facts_phase(normal,facts_tree,result,0);
}

usize advance_import_fold(address normal,address memo,inout ImportWork work) on cpu {
    usize next=work.next;
    usize result=work.result;
    while(next<work.operands.length&&result!=usize(work.either)){
        address operand=unsafe_position<address>(stack_slot(work.operands.records,next,size_of<address>()));
        usize value=contract_memo_imported(memo,operand);
        if(value==18446744073709551615u64){break;}
        result=contract_operation(normal,result,value,work.either);
        next+=1u64;
    }
    work.next=next;
    work.result=result;
    return next;
}

extern "C" usize contract_normalizer_import_clause(address normal,address root) on cpu {
    address memo=address_of(unsafe_position<ContractNormalizer>(normal).memo);
    TraversalStack empty=TraversalStack(address(),0u64,0u64);
    TraversalStack pending=TraversalStack(address(),0u64,0u64);
    push_import_work(pending,ImportWork(root,empty,0,0,0u64,0u64));
    while(pending.length!=0u64){
        ImportWork work=unsafe_position<ImportWork>(traversal_pop(pending,size_of<ImportWork>()));
        if(work.fold==0){
            if(contract_memo_imported(memo,work.clause)!=18446744073709551615u64){continue;}
            SourceNode node=clause_source(address_of(work.clause));
            if(node.kind==0){
                remember_contract_import(memo,work.clause,0u64);
            }else if(node.kind==1){
                remember_contract_import(memo,work.clause,import_facts_clause(normal,physical_slot(node.left)));
            }else{
                u32 either=node.kind==3?1:0;
                TraversalStack operands=collect_contract_operands(memo,work.clause,either);
                push_import_work(pending,ImportWork(work.clause,operands,1,either,0u64,either!=0?0u64:1u64));
            }
        }else{
            usize next=advance_import_fold(normal,memo,work);
            if(next<work.operands.length&&work.result!=usize(work.either)){
                address operand=unsafe_position<address>(stack_slot(work.operands.records,next,size_of<address>()));
                push_import_work(pending,work);
                push_import_work(pending,ImportWork(operand,empty,0,0,0u64,0u64));
            }else{
                remember_contract_import(memo,work.clause,work.result);
                traversal_stack_drop(work.operands);
            }
        }
    }
    traversal_stack_drop(pending);
    return contract_memo_imported(memo,root);
}

ContractDecisionCell read_cell_at(ContractDecision decision,usize index) on cpu {
    return unsafe_position<ContractDecisionCell>(
        unsafe_address(address_bits(decision.cells)+index*size_of<ContractDecisionCell>()));
}

void push_emit_work(inout TraversalStack stack,usize index,u32 ready) on cpu {
    address slot=traversal_append(stack,size_of<EmitWork>());
    unsafe_position<EmitWork>(slot)=EmitWork(index,ready);
}

void insert_bound_fact(address facts_tree,address identity,address scalar,u64 value,bool is_minimum) on cpu {
    FactKey key;
    address slot=physical_slot(address_of(key));
    u64 kb=address_bits(slot);
    unsafe_position<FactKind>(slot)=is_minimum?FactKind::Minimum:FactKind::Maximum;
    unsafe_position<IdentityKey>(unsafe_address(kb+8u64))=unsafe_position<IdentityKey>(identity);
    unsafe_position<u8>(unsafe_address(kb+40u64))=unsafe_position<u8>(scalar);
    unsafe_position<u64>(unsafe_address(kb+48u64))=value;
    fact_tree_insert(facts_tree,slot);
}

usize emit_guard_interval(address decisions,address variable,ContractEnd begin,ContractEnd end,ContractEnd limit) on cpu {
    DecisionCellTriple cells=DecisionCellTriple(
        ContractDecisionCell(0u64,0u64,0u64),
        ContractDecisionCell(0u64,0u64,0u64),
        ContractDecisionCell(0u64,0u64,0u64));
    address base=physical_slot(address_of(cells));
    usize count=0u64;
    if(begin.low!=0u64||begin.high!=0u64){
        unsafe_position<ContractDecisionCell>(base)=ContractDecisionCell(begin.low,begin.high,0u64);
        count=1u64;
    }
    unsafe_position<ContractDecisionCell>(unsafe_address(address_bits(base)+count*size_of<ContractDecisionCell>()))=
        ContractDecisionCell(end.low,end.high,1u64);
    count+=1u64;
    if(!contract_end_equal(end,limit)){
        unsafe_position<ContractDecisionCell>(unsafe_address(address_bits(base)+count*size_of<ContractDecisionCell>()))=
            ContractDecisionCell(limit.low,limit.high,0u64);
        count+=1u64;
    }
    return normalize_contract_decision(decisions,ContractDecision(variable,base,count));
}

address emit_range_guard(address decisions,address memo,address variable,ContractEnd begin,ContractEnd end,ContractEnd limit) on cpu {
    usize interval=emit_guard_interval(decisions,variable,begin,end,limit);
    address cached=contract_memo_emitted(memo,interval,1);
    if(cached!=address()){return cached;}
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    address payload=unsafe_address(address_bits(variable)+8u64);
    address scalar=unsafe_address(address_bits(payload)+32u64);
    if(begin.low!=0u64||begin.high!=0u64){
        insert_bound_fact(address_of(facts),payload,scalar,begin.low,true);
    }
    if(!contract_end_equal(end,limit)){
        insert_bound_fact(address_of(facts),payload,scalar,end.low-1u64,false);
    }
    address guard=checked_clause_facts(address_of(facts));
    clause_retain(guard);
    remember_contract_emission(memo,interval,guard);
    return guard;
}

address emit_atom_guard(address variable,ContractEnd begin) on cpu {
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    fact_tree_insert(address_of(facts),unsafe_address(address_bits(variable)+8u64));
    address guard=checked_clause_facts(address_of(facts));
    if(begin.low==0u64&&begin.high==0u64){
        SourceNode shape=clause_source(address_of(guard));
        address inverted=address();
        if(shape.kind==0){
            OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
            inverted=clause_facts(address_of(empty));
        }else{
            inverted=negate_evaluation_facts(physical_slot(shape.left));
        }
        clause_release(guard);
        return inverted;
    }
    return guard;
}

void push_decision_children(inout TraversalStack pending,ContractDecision decision) on cpu {
    usize count=decision.count;
    while(count!=0u64){
        count-=1u64;
        push_emit_work(pending,read_cell_at(decision,count).child,0);
    }
}

address combine_emitted_term(address memo,address guard,usize child_index) on cpu {
    if(child_index==1u64){return guard;}
    SourceNode shape=clause_source(address_of(guard));
    address child=contract_memo_emitted(memo,child_index,1);
    if(shape.kind==1&&shape.empty!=0){
        clause_release(guard);
        return child;
    }
    return clause_pair(StoredClauseKind::Both,0,guard,child);
}

address emit_decision_node(address decisions,address memo,ContractDecision decision) on cpu {
    ContractVariableKind kind=unsafe_position<ContractVariableKind>(decision.variable);
    ContractEnd limit=ContractEnd(2u64,0u64);
    if(kind==ContractVariableKind::Range){
        address scalar=unsafe_address(address_bits(decision.variable)+40u64);
        limit=end_plus_one(inspect_fact_scalar(scalar).mask);
    }
    ContractEnd begin=ContractEnd(0u64,0u64);
    address result=address();
    usize at=0u64;
    while(at<decision.count){
        ContractDecisionCell cell=read_cell_at(decision,at);
        at+=1u64;
        ContractEnd end=ContractEnd(cell.low,cell.high);
        if(cell.child!=0u64){
            address guard=kind==ContractVariableKind::Range
                ? emit_range_guard(decisions,memo,decision.variable,begin,end,limit)
                : emit_atom_guard(decision.variable,begin);
            address term=combine_emitted_term(memo,guard,cell.child);
            if(result==address()){result=term;}
            else{result=clause_pair(StoredClauseKind::Either,0,result,term);}
        }
        begin=end;
    }
    return result==address()?clause_impossible():result;
}

extern "C" address contract_normalizer_emit_node(address normal,usize root) on cpu {
    address decisions=address_of(unsafe_position<ContractNormalizer>(normal).decisions);
    address memo=address_of(unsafe_position<ContractNormalizer>(normal).memo);
    TraversalStack pending=TraversalStack(address(),0u64,0u64);
    push_emit_work(pending,root,0);
    while(pending.length!=0u64){
        EmitWork work=unsafe_position<EmitWork>(traversal_pop(pending,size_of<EmitWork>()));
        if(contract_memo_emitted(memo,work.index,0)!=address()){continue;}
        ContractDecision decision=contract_decision_at(decisions,work.index);
        if(work.ready==0){
            push_emit_work(pending,work.index,1);
            push_decision_children(pending,decision);
        }else{
            remember_contract_emission(memo,work.index,emit_decision_node(decisions,memo,decision));
        }
    }
    traversal_stack_drop(pending);
    return contract_memo_emitted(memo,root,1);
}

extern "C" address contract_normalize_clause(address normal,address clause) on cpu {
    cfn<usize,address,address> importer=c_function(contract_normalizer_import_clause);
    cfn<address,address,usize> emitter=c_function(contract_normalizer_emit_node);
    usize root=importer(normal,unsafe_position<address>(clause));
    return emitter(normal,root);
}

extern "C" address contract_normalize_pair(address normal,address left,address right,u32 either) on cpu {
    cfn<usize,address,address> importer=c_function(contract_normalizer_import_clause);
    cfn<address,address,usize> emitter=c_function(contract_normalizer_emit_node);
    usize a=importer(normal,unsafe_position<address>(left));
    usize b=importer(normal,unsafe_position<address>(right));
    return emitter(normal,contract_operation(normal,a,b,either));
}

extern "C" void normalize_clause_slot(address normal,address clause_slot) on cpu {
    address old=unsafe_position<address>(clause_slot);
    address normalized=contract_normalize_clause(normal,clause_slot);
    clause_release(old);
    unsafe_position<address>(clause_slot)=normalized;
}

extern "C" void normalize_condition_slot(address normal,address cond_slot) on cpu {
    normalize_clause_slot(normal,cond_slot);
    normalize_clause_slot(normal,unsafe_address(address_bits(cond_slot)+size_of<address>()));
}

extern "C" void normalize_condition_union(address normal,address dst_cond,address incoming_cond) on cpu {
    address dst_yes=unsafe_address(address_bits(dst_cond)+size_of<address>());
    address inc_yes=unsafe_address(address_bits(incoming_cond)+size_of<address>());
    address old_no=unsafe_position<address>(dst_cond);
    address old_yes=unsafe_position<address>(dst_yes);
    address inc_no=unsafe_position<address>(incoming_cond);
    address inc_yes_val=unsafe_position<address>(inc_yes);
    address no=contract_normalize_pair(normal,dst_cond,incoming_cond,0);
    address yes=contract_normalize_pair(normal,dst_yes,inc_yes,1);
    clause_release(old_no);
    clause_release(old_yes);
    clause_release(inc_no);
    clause_release(inc_yes_val);
    unsafe_position<address>(dst_cond)=no;
    unsafe_position<address>(dst_yes)=yes;
}

extern "C" void normalize_public_initialization(PublicInitializationSpan values,address normal,
    PublicInitializationHost host) on cpu
    requires nonzero(host.origin) requires nonzero(host.borrow) {
    usize index=0u64;
    while(index<values.count){
        address entry=unsafe_address(address_bits(values.data)+index*values.stride);
        address payload=unsafe_address(address_bits(entry)+values.payload);
        if(unsafe_position<u32>(entry)==0){
            host.origin(normal,payload);
        }else{
            host.borrow(normal,payload);
        }
        normalize_condition_slot(normal,unsafe_address(address_bits(entry)+values.when));
        index+=1u64;
    }
}
