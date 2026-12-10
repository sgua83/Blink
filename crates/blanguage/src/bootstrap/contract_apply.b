module bootstrap.contract_apply;
import blink.windows.native_rows;
import bootstrap.condition_index;

const usize NO_APPLY_PAIR = 0xffffffffffffffffu64;

struct ApplyMemoEntry { u64 key; u32 answer_plus_one; u32 pad; };

usize apply_capacity(usize capacity,usize stride) on cpu requires nonzero(stride) {
    if(capacity>9223372036854775807u64/stride/2u64){abort_memory();}
    return capacity==0u64?16u64:capacity*2u64;
}

address apply_memo_slot(ContractOperationMemo memo,u64 key) on cpu {
    usize mask=memo.capacity-1u64;
    u64 h=(key^(key>>32u64))*0x9e3779b97f4a7c15u64;
    usize index=(h^(h>>32u64))&mask;
    u64 base=address_bits(memo.entries);
    while(true){
        address slot=unsafe_address(base+(index<<4u64));
        let entry=unsafe_position<ApplyMemoEntry>(slot);
        if(entry.answer_plus_one==0||entry.key==key){return slot;}
        index=(index+1u64)&mask;
    }
}

void grow_apply_memo(inout ContractOperationMemo memo) on cpu {
    let capacity=apply_capacity(memo.capacity,size_of<ApplyMemoEntry>());
    let entries=alloc_zeroed(capacity*size_of<ApplyMemoEntry>());
    usize mask=capacity-1u64;
    u64 new_base=address_bits(entries);
    u64 old_base=address_bits(memo.entries);
    usize index=0u64;
    while(index<memo.capacity){
        let item=unsafe_position<ApplyMemoEntry>(unsafe_address(old_base+(index<<4u64)));
        if(item.answer_plus_one!=0){
            u64 h=(item.key^(item.key>>32u64))*0x9e3779b97f4a7c15u64;
            usize at=(h^(h>>32u64))&mask;
            while(unsafe_position<ApplyMemoEntry>(unsafe_address(new_base+(at<<4u64))).answer_plus_one!=0){
                at=(at+1u64)&mask;
            }
            unsafe_position<ApplyMemoEntry>(unsafe_address(new_base+(at<<4u64)))=item;
        }
        index+=1u64;
    }
    if(memo.entries!=address()){free_bytes(memo.entries);}
    memo=ContractOperationMemo(entries,memo.count,capacity);
}

struct ApplyBuffer { address data; usize count; usize capacity; };

address append_apply_record(inout ApplyBuffer buffer,usize stride) on cpu requires nonzero(stride) {
    if(buffer.count==buffer.capacity){
        let capacity=apply_capacity(buffer.capacity,stride);
        buffer.data=buffer.data==address()?alloc_bytes(capacity*stride):
            realloc_bytes(buffer.data,capacity*stride);
        buffer.capacity=capacity;
    }
    let slot=unsafe_address(address_bits(buffer.data)+buffer.count*stride);
    buffer.count+=1u64;
    return slot;
}

void free_apply_buffer(ApplyBuffer buffer) on cpu {
    if(buffer.data!=address()){free_bytes(buffer.data);}
}

struct ApplyFrame {
    usize left;
    usize right;
    address variable;
    usize pairs_start;
    usize pairs_count;
    usize target_pair;
    u32 either;
    u32 ready;
};

struct ApplyPair {
    u64 low;
    u64 high;
    usize left;
    usize right;
    usize answer_plus_one;
};

usize apply_answer(ContractOperationMemo memo,usize left,usize right,u32 either) on cpu {
    if(left==right){return left+1u64;}
    if(either!=0){
        if(left==1u64||right==1u64){return 2u64;}
        if(left==0u64){return right+1u64;}
    }else{
        if(left==0u64){return 1u64;}
        if(left==1u64){return right+1u64;}
    }
    if(memo.capacity==0u64){return 0u64;}
    u64 key=(left<<33u64)|(right<<1u64)|u64(either);
    usize mask=memo.capacity-1u64;
    u64 h=(key^(key>>32u64))*0x9e3779b97f4a7c15u64;
    usize index=(h^(h>>32u64))&mask;
    u64 base=address_bits(memo.entries);
    while(true){
        let entry=unsafe_position<ApplyMemoEntry>(unsafe_address(base+(index<<4u64)));
        if(entry.answer_plus_one==0||entry.key==key){return u64(entry.answer_plus_one);}
        index=(index+1u64)&mask;
    }
}

void remember_apply_answer(inout ContractOperationMemo memo,usize left,usize right,u32 either,usize result) on cpu {
    if(left>=2147483648u64||right>=2147483648u64||result>=2147483647u64){abort_memory();}
    if(memo.count==memo.capacity/2u64){grow_apply_memo(memo);}
    u64 key=(left<<33u64)|(right<<1u64)|u64(either);
    let slot=apply_memo_slot(memo,key);
    if(unsafe_position<ApplyMemoEntry>(slot).answer_plus_one==0){memo.count+=1u64;}
    unsafe_position<ApplyMemoEntry>(slot)=ApplyMemoEntry(key,u32(result+1u64),0);
}

bool earlier_end(ContractDecisionCell a,ContractDecisionCell b) on cpu {
    return a.high<b.high||(a.high==b.high&&a.low<b.low);
}

address split_apply_operands(
    address decisions,usize left_id,usize right_id,inout ApplyBuffer pairs
) on cpu {
    let left=contract_decision_at(decisions,left_id);
    let right=contract_decision_at(decisions,right_id);
    let order=order_contract_variable(left.variable,right.variable);
    if(order!=i32(0)){
        let split=order<i32(0)?left:right;
        u64 cells_base=address_bits(split.cells);
        usize index=0u64;
        while(index<split.count){
            let cell=unsafe_position<ContractDecisionCell>(unsafe_address(cells_base+index*size_of<ContractDecisionCell>()));
            let slot=append_apply_record(pairs,size_of<ApplyPair>());
            usize cl=order<i32(0)?cell.child:left_id;
            usize cr=order<i32(0)?right_id:cell.child;
            unsafe_position<ApplyPair>(slot)=cl<=cr
                ? ApplyPair(cell.low,cell.high,cl,cr,0u64)
                : ApplyPair(cell.low,cell.high,cr,cl,0u64);
            index+=1u64;
        }
        return split.variable;
    }

    u64 left_base=address_bits(left.cells);
    u64 right_base=address_bits(right.cells);
    usize a=0u64;
    usize b=0u64;
    while(a<left.count&&b<right.count){
        let x=unsafe_position<ContractDecisionCell>(unsafe_address(left_base+a*size_of<ContractDecisionCell>()));
        let y=unsafe_position<ContractDecisionCell>(unsafe_address(right_base+b*size_of<ContractDecisionCell>()));
        let end=earlier_end(x,y)?x:y;
        let slot=append_apply_record(pairs,size_of<ApplyPair>());
        unsafe_position<ApplyPair>(slot)=x.child<=y.child
            ? ApplyPair(end.low,end.high,x.child,y.child,0u64)
            : ApplyPair(end.low,end.high,y.child,x.child,0u64);
        if(x.low==end.low&&x.high==end.high){a+=1u64;}
        if(y.low==end.low&&y.high==end.high){b+=1u64;}
    }
    return left.variable;
}

usize emit_apply_cells(
    address decisions,address variable,ApplyBuffer pairs,usize pstart,usize pcount,inout ApplyBuffer cells
) on cpu {
    cells.count=0u64;
    u64 pbase=address_bits(pairs.data);
    usize last_child=0u64;
    usize index=0u64;
    while(index<pcount){
        let pair=unsafe_position<ApplyPair>(unsafe_address(pbase+(pstart+index)*size_of<ApplyPair>()));
        usize child=pair.answer_plus_one-1u64;
        if(cells.count!=0u64&&child==last_child){
            address last=unsafe_address(address_bits(cells.data)+(cells.count-1u64)*size_of<ContractDecisionCell>());
            unsafe_position<ContractDecisionCell>(last)=ContractDecisionCell(pair.low,pair.high,child);
        }else{
            let slot=append_apply_record(cells,size_of<ContractDecisionCell>());
            unsafe_position<ContractDecisionCell>(slot)=ContractDecisionCell(pair.low,pair.high,child);
            last_child=child;
        }
        index+=1u64;
    }
    if(cells.count==1u64){return last_child;}
    return intern_contract_decision(decisions,ContractDecision(variable,cells.data,cells.count));
}

bool probe_apply_pairs(
    ContractOperationMemo memo,u32 either,ApplyBuffer pairs,usize pstart,usize pcount
) on cpu {
    bool missing=false;
    u64 pbase=address_bits(pairs.data);
    usize index=0u64;
    while(index<pcount){
        address pslot=unsafe_address(pbase+(pstart+index)*size_of<ApplyPair>());
        let pair=unsafe_position<ApplyPair>(pslot);
        usize ans=apply_answer(memo,pair.left,pair.right,either);
        unsafe_position<ApplyPair>(pslot).answer_plus_one=ans;
        if(ans==0u64){missing=true;}
        index+=1u64;
    }
    return missing;
}

void push_missing_pairs(
    inout ApplyBuffer pending,ApplyBuffer pairs,usize pstart,usize pcount,u32 either
) on cpu {
    u64 pbase=address_bits(pairs.data);
    usize index=pcount;
    while(index!=0u64){
        index-=1u64;
        usize pair_idx=pstart+index;
        let pair=unsafe_position<ApplyPair>(unsafe_address(pbase+pair_idx*size_of<ApplyPair>()));
        if(pair.answer_plus_one==0u64){
            unsafe_position<ApplyFrame>(append_apply_record(pending,size_of<ApplyFrame>()))=
                ApplyFrame(pair.left,pair.right,address(),0u64,0u64,pair_idx,either,0);
        }
    }
}

usize evaluate_apply(
    address decisions,inout ContractOperationMemo memo,usize root_left,usize root_right,u32 either
) on cpu {
    let cached=apply_answer(memo,root_left,root_right,either);
    if(cached!=0u64){return cached-1u64;}

    ApplyBuffer pending=ApplyBuffer(address(),0u64,0u64);
    ApplyBuffer pairs=ApplyBuffer(address(),0u64,0u64);
    ApplyBuffer cells=ApplyBuffer(address(),0u64,0u64);

    unsafe_position<ApplyFrame>(append_apply_record(pending,size_of<ApplyFrame>()))=
        ApplyFrame(root_left,root_right,address(),0u64,0u64,NO_APPLY_PAIR,either,0);
    usize root_result=0u64;
    while(pending.count!=0u64){
        pending.count-=1u64;
        ApplyFrame work=unsafe_position<ApplyFrame>(
            unsafe_address(address_bits(pending.data)+pending.count*size_of<ApplyFrame>()));
        if(work.ready==0){
            let existing=apply_answer(memo,work.left,work.right,work.either);
            if(existing!=0u64){
                if(work.target_pair!=NO_APPLY_PAIR){
                    unsafe_position<ApplyPair>(unsafe_address(address_bits(pairs.data)+work.target_pair*size_of<ApplyPair>())).answer_plus_one=existing;
                }else{
                    root_result=existing-1u64;
                }
                continue;
            }
            usize pstart=pairs.count;
            let variable=split_apply_operands(decisions,work.left,work.right,pairs);
            usize pcount=pairs.count-pstart;
            if(!probe_apply_pairs(memo,work.either,pairs,pstart,pcount)){
                let value=emit_apply_cells(decisions,variable,pairs,pstart,pcount,cells);
                pairs.count=pstart;
                remember_apply_answer(memo,work.left,work.right,work.either,value);
                if(work.target_pair!=NO_APPLY_PAIR){
                    unsafe_position<ApplyPair>(unsafe_address(address_bits(pairs.data)+work.target_pair*size_of<ApplyPair>())).answer_plus_one=value+1u64;
                }else{
                    root_result=value;
                }
                continue;
            }
            unsafe_position<ApplyFrame>(append_apply_record(pending,size_of<ApplyFrame>()))=
                ApplyFrame(work.left,work.right,variable,pstart,pcount,work.target_pair,work.either,1);
            push_missing_pairs(pending,pairs,pstart,pcount,work.either);
        }else{
            let value=emit_apply_cells(decisions,work.variable,pairs,work.pairs_start,work.pairs_count,cells);
            pairs.count=work.pairs_start;
            remember_apply_answer(memo,work.left,work.right,work.either,value);
            if(work.target_pair!=NO_APPLY_PAIR){
                unsafe_position<ApplyPair>(unsafe_address(address_bits(pairs.data)+work.target_pair*size_of<ApplyPair>())).answer_plus_one=value+1u64;
            }else{
                root_result=value;
            }
        }
    }
    free_apply_buffer(cells);
    free_apply_buffer(pairs);
    free_apply_buffer(pending);
    return root_result;
}

extern "C" usize apply_contract_decisions(
    address decisions,address memo,usize left,usize right,u32 either
) on cpu {
    usize a=left<=right?left:right;
    usize b=left<=right?right:left;
    return evaluate_apply(decisions,unsafe_position<ContractOperationMemo>(memo),a,b,either);
}

extern "C" usize normalize_contract_decision(
    address decisions,ContractDecision value
) on cpu {
    u64 base=address_bits(value.cells);
    usize merged=0u64;
    usize index=0u64;
    while(index<value.count){
        let next=unsafe_position<ContractDecisionCell>(unsafe_address(base+index*size_of<ContractDecisionCell>()));
        if(merged!=0u64){
            let last=unsafe_address(base+(merged-1u64)*size_of<ContractDecisionCell>());
            if(unsafe_position<ContractDecisionCell>(last).child==next.child){
                unsafe_position<ContractDecisionCell>(last)=next;
                index+=1u64;
                continue;
            }
        }
        unsafe_position<ContractDecisionCell>(unsafe_address(base+merged*size_of<ContractDecisionCell>()))=next;
        merged+=1u64;
        index+=1u64;
    }
    if(merged==1u64){return unsafe_position<ContractDecisionCell>(value.cells).child;}
    return intern_contract_decision(decisions,ContractDecision(value.variable,value.cells,merged));
}

extern "C" void drop_contract_operations(address memo) on cpu {
    let entries=unsafe_position<ContractOperationMemo>(memo).entries;
    if(entries!=address()){free_bytes(entries);}
    unsafe_position<ContractOperationMemo>(memo)=ContractOperationMemo(address(),0u64,0u64);
}

struct NegateWork { usize node; u32 ready; };

usize emit_negate_cells(
    address decisions,address memo,ContractDecision decision,inout ApplyBuffer cells
) on cpu {
    cells.count=0u64;
    u64 dbase=address_bits(decision.cells);
    usize last_child=0u64;
    usize index=0u64;
    while(index<decision.count){
        let cell=unsafe_position<ContractDecisionCell>(unsafe_address(dbase+index*size_of<ContractDecisionCell>()));
        usize child=contract_memo_negative(memo,cell.child);
        if(cells.count!=0u64&&child==last_child){
            address last=unsafe_address(address_bits(cells.data)+(cells.count-1u64)*size_of<ContractDecisionCell>());
            unsafe_position<ContractDecisionCell>(last)=ContractDecisionCell(cell.low,cell.high,child);
        }else{
            let slot=append_apply_record(cells,size_of<ContractDecisionCell>());
            unsafe_position<ContractDecisionCell>(slot)=ContractDecisionCell(cell.low,cell.high,child);
            last_child=child;
        }
        index+=1u64;
    }
    if(cells.count==1u64){return last_child;}
    return intern_contract_decision(decisions,ContractDecision(decision.variable,cells.data,cells.count));
}

extern "C" usize negate_contract_decision(
    address decisions,address memo,usize root
) on cpu {
    let cached=contract_memo_negative(memo,root);
    if(cached!=18446744073709551615u64){return cached;}

    ApplyBuffer pending=ApplyBuffer(address(),0u64,0u64);
    ApplyBuffer cells=ApplyBuffer(address(),0u64,0u64);
    unsafe_position<NegateWork>(append_apply_record(pending,size_of<NegateWork>()))=NegateWork(root,0);
    usize root_result=0u64;
    while(pending.count!=0u64){
        pending.count-=1u64;
        let work=unsafe_position<NegateWork>(
            unsafe_address(address_bits(pending.data)+pending.count*size_of<NegateWork>()));
        let existing=contract_memo_negative(memo,work.node);
        if(existing!=18446744073709551615u64){
            if(pending.count==0u64){root_result=existing;}
            continue;
        }
        let decision=contract_decision_at(decisions,work.node);
        u64 dbase=address_bits(decision.cells);
        if(work.ready==0){
            bool missing=false;
            usize index=0u64;
            while(index<decision.count){
                let cell=unsafe_position<ContractDecisionCell>(unsafe_address(dbase+index*size_of<ContractDecisionCell>()));
                if(contract_memo_negative(memo,cell.child)==18446744073709551615u64){missing=true;break;}
                index+=1u64;
            }
            if(!missing){
                let inverse=emit_negate_cells(decisions,memo,decision,cells);
                remember_contract_negative(memo,work.node,inverse);
                remember_contract_negative(memo,inverse,work.node);
                if(pending.count==0u64){root_result=inverse;}
                continue;
            }
            unsafe_position<NegateWork>(append_apply_record(pending,size_of<NegateWork>()))=NegateWork(work.node,1);
            index=decision.count;
            while(index!=0u64){
                index-=1u64;
                let child=unsafe_position<ContractDecisionCell>(unsafe_address(dbase+index*size_of<ContractDecisionCell>())).child;
                if(contract_memo_negative(memo,child)==18446744073709551615u64){
                    unsafe_position<NegateWork>(append_apply_record(pending,size_of<NegateWork>()))=NegateWork(child,0);
                }
            }
        }else{
            let inverse=emit_negate_cells(decisions,memo,decision,cells);
            remember_contract_negative(memo,work.node,inverse);
            remember_contract_negative(memo,inverse,work.node);
            if(pending.count==0u64){root_result=inverse;}
        }
    }
    free_apply_buffer(cells);
    free_apply_buffer(pending);
    return root_result;
}
