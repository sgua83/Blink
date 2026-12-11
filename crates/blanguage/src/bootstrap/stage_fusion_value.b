module bootstrap.stage_fusion_value;
import bootstrap.stage_fusion_state;
import bootstrap.stage_fusion_tables;
import bootstrap.ir_reduction;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;
import codec.ir_origin_store;

enum ValuePending:u32 { None=0; Scope=1; BranchThen=2; BranchElse=3; LoopTest=4; LoopBody=5; };
struct ValueJoin { VfFlow flow; VfValues else_values; VfExpressionMark mark; };
struct ValueFrame {
    address block;
    Span code;
    VfValues values;
    VfFlow flow;
    VfRows divisions;
    VfExpressionMark mark;
    u64 index;
    u64 kept;
    bool keep_expressions;
    bool continuing;
    ValuePending pending;
    ValueJoin join;
};
struct ValueChild { address block; VfValues values; bool keep_expressions; };

address value_frame_at(VfRows storage,usize index) on cpu {
    return unsafe_address(storage.data+index*size_of<ValueFrame>());
}

address value_frame_values(address frame) on cpu {
    return address_of(unsafe_position<ValueFrame>(frame).values);
}

VfRows value_frame_push(VfRows storage,usize index,ValueChild input,address expressions,VfHost host) on cpu
    requires nonzero(host.instruction_span) {
    VfRows frames=storage;
    vf_reserve(frames,index+1u64,size_of<ValueFrame>());
    address frame=value_frame_at(frames,index);
    unsafe_position<ValueFrame>(frame)=ValueFrame(input.block,host.instruction_span(input.block),input.values,
        VfFlow(vf_no_path(),vf_no_path()),vf_empty_rows(),vf_mark_expressions(expressions),0u64,0u64,
        input.keep_expressions,true,ValuePending::None,ValueJoin(VfFlow(vf_no_path(),vf_no_path()),vf_empty_values(),VfExpressionMark(0u64,0u64)));
    return frames;
}

bool value_frame_ready(address frame) on cpu {
    return unsafe_position<ValueFrame>(frame).continuing &&
        unsafe_position<ValueFrame>(frame).index<unsafe_position<ValueFrame>(frame).code.count;
}

void value_frame_keep(address frame,VfAction action) on cpu {
    if(action!=VfAction::Discard){
        usize kept=unsafe_position<ValueFrame>(frame).kept;
        usize index=unsafe_position<ValueFrame>(frame).index;
        if(kept!=index){
            Span code=unsafe_position<ValueFrame>(frame).code;
            swap_ir_rows(code,index,kept);
        }
        unsafe_position<ValueFrame>(frame).kept=kept+1u64;
        unsafe_position<ValueFrame>(frame).continuing=action!=VfAction::Stop;
    }
    unsafe_position<ValueFrame>(frame).index+=1u64;
}

void value_frame_close(address frame,address expressions,VfHost host) on cpu
    requires nonzero(host.truncate) {
    vf_release(unsafe_position<ValueFrame>(frame).divisions);
    if(!unsafe_position<ValueFrame>(frame).keep_expressions){
        vf_rewind_expressions(expressions,unsafe_position<ValueFrame>(frame).mark);
    }
    usize kept=unsafe_position<ValueFrame>(frame).kept;
    if(kept!=unsafe_position<ValueFrame>(frame).code.count){
        host.truncate(unsafe_position<ValueFrame>(frame).block,kept);
    }
}

VfFlow value_frame_finish(address frame,address expressions,VfHost host) on cpu
    requires nonzero(host.truncate) {
    value_frame_close(frame,expressions,host);
    VfFlow result=unsafe_position<ValueFrame>(frame).flow;
    if(unsafe_position<ValueFrame>(frame).continuing){
        result.next=vf_snapshot(vf_registers(value_frame_values(frame)));
    }
    return result;
}

ValueChild value_no_child() on cpu {
    return ValueChild(address(),vf_empty_values(),false);
}

VfAction value_instruction(View node,address instruction,address retained_at,address values,address expressions,
    inout VfRows divisions,inout VfFlow flow,address context,Span registers,VfHost host,bool keep_exits) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin) {
    address register_state=vf_registers(values);
    u32 kind=node.tag;
    address none=address();
    if(kind==OP_INTEGER_DIVIDE){
        View result=host.values.inspect(node.right);
        View divisor=host.values.inspect(node.left);
        u32 mask=result.tag==2 ? 3 : result.tag+1;
        u64 quotient_result=result.tag==1 ? 0u64 : result.a;
        u64 remainder_result=result.tag==2 ? result.b : (result.tag==1 ? result.a : 0u64);
        u64 divisor_kind=u64(divisor.tag)+1u64;
        u32 retained=0;
        u32 paired=mask==3 ? 1 : 0;
        if((mask&1)!=0){
            VfExpression key=VfExpression(10,0,node.a,divisor_kind,divisor.a,0u64);
            VfOptional old=vf_expression(expressions,key,0u64,quotient_result);
            if(old.present!=0){
                vf_put(register_state,VfRegMap::Aliases,quotient_result,old.value);
                vf_note_origin(context,old.value,instruction,VfReuse(none,VfReuseKind::Expression,VfRole::Quotient,paired),host);
            } else {retained|=1;}
        }
        if((mask&2)!=0){
            VfExpression key=VfExpression(10,1,node.a,divisor_kind,divisor.a,0u64);
            VfOptional old=vf_expression(expressions,key,0u64,remainder_result);
            if(old.present!=0){
                vf_put(register_state,VfRegMap::Aliases,remainder_result,old.value);
                vf_note_origin(context,old.value,instruction,VfReuse(none,VfReuseKind::Expression,VfRole::Remainder,paired),host);
            } else {retained|=2;}
        }
        if(retained==0){return VfAction::Discard;}
        u64 division=vf_division_lower(divisions,node.a,divisor_kind,divisor.a);
        VfDivision previous=vf_take_division(divisions,division,node.a,divisor_kind,divisor.a);
        if((previous.mask==1 && retained==2)||(previous.mask==2 && retained==1)){
            u64 quotient=retained==1 ? quotient_result : previous.quotient;
            u64 remainder=retained==2 ? remainder_result : previous.remainder;
            address earlier=unsafe_address(previous.instruction);
            address quotient_from=retained==1 ? instruction : earlier;
            address remainder_from=retained==2 ? instruction : earlier;
            write_division_result(host.storage(earlier).payload,3,quotient,remainder);
            host.pair_origin(earlier,quotient_from,remainder_from);
            return VfAction::Discard;
        }
        write_division_result(host.storage(instruction).payload,retained,quotient_result,remainder_result);
        if(retained!=3){
            VfDivision next=VfDivision(address_bits(retained_at),quotient_result,remainder_result,retained);
            vf_insert_division(divisions,division,VfDivisionEntry(node.a,divisor_kind,divisor.a,next));
        }
    }
    VfExpression expression=value_expression(node,registers,host.values);
    if(expression.kind!=0){
        VfOptional old=vf_expression(expressions,expression,address_bits(node.first.data),node.a);
        if(old.present!=0){
            vf_put(register_state,VfRegMap::Aliases,node.a,old.value);
            vf_note_origin(context,old.value,instruction,VfReuse(none,VfReuseKind::Expression,VfRole::Value,0),host);
            return VfAction::Discard;
        }
    }
    if(kind==OP_EXIT_VALUE){
        if(keep_exits){vf_merge(flow.exits,vf_snapshot(register_state));}
        return VfAction::Stop;
    }
    if(kind==OP_RAISE || kind==OP_BREAK_VALUE || kind==OP_CONTINUE_VALUE){return VfAction::Stop;}
    if(kind==OP_ATOMIC){
        if(host.values.inspect(node.right).tag!=0){
            vf_forget_indexed(host.values.inspect(node.left),values,false,host.values);
        }
        vf_clear_memory(values);
    } else if(kind==OP_APPEND || kind==OP_TILE_BARRIER){vf_clear_memory(values);}
    else if(kind==OP_LOAD_LOCAL){
        VfOptional old=vf_get(register_state,VfRegMap::Locals,node.b);
        if(old.present!=0){
            u64 value=vf_value_root(register_state,old.value);
            vf_put(register_state,VfRegMap::Aliases,node.a,value);
            vf_note_origin(context,value,instruction,VfReuse(none,VfReuseKind::LocalRead,VfRole::Value,0),host);
        }
        vf_put(register_state,VfRegMap::Locals,node.b,node.a);
    } else if(kind==OP_STORE_LOCAL){vf_put(register_state,VfRegMap::Locals,node.a,node.b);}
    else if(kind==OP_STORE_LOCAL_INDEXED){vf_remove_range(register_state,node.a,node.a+node.b);}
    else if(kind==OP_STORE_INDEXED){vf_forget_indexed(host.values.inspect(node.left),values,true,host.values);}
    else if(kind==OP_LOAD){
        VfMemory old=vf_memory_get(values,node.b,node.c,u32(node.d));
        if(old.present!=0){
            vf_put(register_state,VfRegMap::Aliases,node.a,old.value);
            VfReuseKind reuse;
            if(old.producer!=address()){reuse=VfReuseKind::IndexedStoreRead;}
            else {reuse=VfReuseKind::IndexedRead;}
            vf_note_origin(context,old.value,instruction,VfReuse(old.producer,reuse,VfRole::Value,0),host);
            return VfAction::Discard;
        }
        vf_memory_insert(values,node.b,node.c,u32(node.d),node.a,none);
    } else if(kind==OP_STORE){
        vf_memory_forget(values,node.a,true,node.b,u32(node.c));
        // Retained instructions stay at this prefix slot through all descendant consumers.
        vf_memory_insert(values,node.a,node.b,u32(node.c),node.d,retained_at);
    } else if(kind==OP_INVOKE){vf_forget_call(node.left,values,host);}
    return VfAction::Keep;
}
ValueChild value_frame_step(address frame,address expressions,address context,Span registers,VfHost host,bool keep_exits) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)


    requires nonzero(host.rewrite.inspect) requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin) {
    address values=value_frame_values(frame);
    address register_state=vf_registers(values);
    Span code=unsafe_position<ValueFrame>(frame).code;
    address instruction=span_item_at(code,unsafe_position<ValueFrame>(frame).index);
    if(unsafe_position<VfRegisters>(register_state).aliases.count!=0u64){
        rewrite_operands(RewriteNode(instruction,N_INSTRUCTION),host.rewrite,
            RewriteInputMap(register_state,c_function(vf_value_root)));
    }
    View node=host.values.inspect(Node(instruction,N_INSTRUCTION));
    u32 kind=node.tag;
    if(kind==OP_BRANCH || kind==OP_LOOP_VALUE || kind==OP_SCOPE || kind==OP_EXIT_VALUE || kind==OP_RAISE ||
        kind==OP_TILE_PUBLISH || kind==OP_TILE_COLLECTIVE || kind==OP_TILE_BARRIER || kind==OP_BREAK_VALUE ||
        kind==OP_CONTINUE_VALUE){
        unsafe_position<ValueFrame>(frame).divisions.count=0u64;
    }
    if(kind==OP_SCOPE){
        unsafe_position<ValueFrame>(frame).pending=ValuePending::Scope;
        return ValueChild(host.storage(instruction).first_code,vf_take_values(values),false);
    }
    if(kind==OP_BRANCH){
        VfValues yes=vf_fork_values(values);
        unsafe_position<ValueFrame>(frame).join.else_values=vf_take_values(values);
        unsafe_position<ValueFrame>(frame).pending=ValuePending::BranchThen;
        return ValueChild(host.storage(instruction).first_code,yes,false);
    }
    if(kind==OP_LOOP_VALUE){
        visit_local_writes(node.first,host.values,register_state,c_function(vf_remove_local));
        visit_local_writes(node.second,host.values,register_state,c_function(vf_remove_local));
        unsafe_position<ValueFrame>(frame).join.flow.next=vf_snapshot(register_state);
        vf_clear_memory(values);
        unsafe_position<ValueFrame>(frame).pending=ValuePending::LoopTest;
        return ValueChild(host.storage(instruction).first_code,vf_take_values(values),true);
    }
    address retained=span_item_at(code,unsafe_position<ValueFrame>(frame).kept);
    VfAction action=value_instruction(node,instruction,retained,values,expressions,
        unsafe_position<ValueFrame>(frame).divisions,unsafe_position<ValueFrame>(frame).flow,
        context,registers,host,keep_exits);
    value_frame_keep(frame,action);
    return value_no_child();
}

ValueChild value_frame_join(address frame,address descendant,VfFlow child,address expressions,VfHost host,
    bool keep_exits) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage) {
    address values=value_frame_values(frame);
    address registers=vf_registers(values);
    address child_values=value_frame_values(descendant);
    address child_registers=vf_registers(child_values);
    Span code=unsafe_position<ValueFrame>(frame).code;
    address instruction=span_item_at(code,unsafe_position<ValueFrame>(frame).index);
    ValuePending pending=unsafe_position<ValueFrame>(frame).pending;
    VfFlow result=child;
    if(pending==ValuePending::Scope){
        vf_move_rows(registers,child_registers,VfRegMap::Aliases);
        vf_merge(result.next,result.exits);
        result.exits=vf_no_path();
    } else if(pending==ValuePending::BranchThen){
        vf_move_rows(registers,child_registers,VfRegMap::Aliases);
        vf_release_values(child_values);
        unsafe_position<ValueFrame>(frame).join.flow=child;
        VfValues next=unsafe_position<ValueFrame>(frame).join.else_values;
        unsafe_position<ValueFrame>(frame).join.else_values=vf_empty_values();
        unsafe_position<ValueFrame>(frame).pending=ValuePending::BranchElse;
        return ValueChild(host.storage(instruction).second_code,next,false);
    } else if(pending==ValuePending::BranchElse){
        result=unsafe_position<ValueFrame>(frame).join.flow;
        vf_merge(result.next,child.next);
        vf_merge(result.exits,child.exits);
        vf_merge_aliases(registers,child_registers);
    } else if(pending==ValuePending::LoopTest){
        InstructionStorage storage=host.storage(instruction);
        View node=host.values.inspect(Node(instruction,N_INSTRUCTION));
        unsafe_position<u64>(storage.payload)=vf_value_root(child_registers,node.a);
        VfPath after=unsafe_position<ValueFrame>(frame).join.flow.next;
        if(child.next.reached!=0){
            vf_release(child.next.rows);
            unsafe_position<ValueFrame>(frame).join.flow.exits=child.exits;
            unsafe_position<ValueFrame>(frame).pending=ValuePending::LoopBody;
            unsafe_position<ValueFrame>(frame).join.mark=unsafe_position<ValueFrame>(descendant).mark;
            VfValues next=vf_take_values(child_values);
            return ValueChild(storage.second_code,next,true);
        }
        vf_release(after.rows);
        result=VfFlow(vf_no_path(),child.exits);
        vf_rewind_expressions(expressions,unsafe_position<ValueFrame>(descendant).mark);
        vf_move_rows(registers,child_registers,VfRegMap::Aliases);
    } else {
        vf_release(child.next.rows);
        result=unsafe_position<ValueFrame>(frame).join.flow;
        vf_merge(result.exits,child.exits);
        vf_rewind_expressions(expressions,unsafe_position<ValueFrame>(frame).join.mark);
        vf_move_rows(registers,child_registers,VfRegMap::Aliases);
    }
    bool continuing=vf_resume(values,unsafe_position<ValueFrame>(frame).flow,result,keep_exits);
    vf_release_values(child_values);
    value_frame_keep(frame,continuing ? VfAction::Keep : VfAction::Stop);
    return value_no_child();
}

void vf_walk_values(address block,address values,address expressions,address context,
    Span registers,VfHost host,bool keep_expressions) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.truncate) {
    ValueChild root=ValueChild(block,vf_take_values(values),keep_expressions);
    VfRows frames=value_frame_push(vf_empty_rows(),0u64,root,expressions,host);
    u64 depth=1u64;
    while(true){
        u64 index=depth-1u64;
        address frame=value_frame_at(frames,index);
        ValueChild next;
        if(value_frame_ready(frame)){
            next=value_frame_step(frame,expressions,context,registers,host,index!=0u64);
        }else{
            if(index==0u64){break;}
            VfFlow done=value_frame_finish(frame,expressions,host);
            depth=index;
            next=value_frame_join(value_frame_at(frames,index-1u64),frame,done,expressions,host,index!=1u64);
        }
        if(next.block!=address()){
            frames=value_frame_push(frames,depth,next,expressions,host);
            depth+=1u64;
        }
    }
    address frame=value_frame_at(frames,0u64);
    value_frame_close(frame,expressions,host);
    unsafe_position<VfValues>(values)=vf_take_values(value_frame_values(frame));
    vf_release(frames);
}

extern "C" void impl_value_block(VfBlockInput input,VfHost host,VfOriginWriter writer,address inputs) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin) requires nonzero(host.discard_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.truncate)
    requires nonzero(writer.attach) {
    VfExpressions expressions=VfExpressions(vf_empty_rows(),vf_empty_rows(),vf_empty_rows());
    VfValues values=vf_empty_values();
    VfOriginBook pending=VfOriginBook(vf_empty_rows(),vf_empty_rows());
    address state=address_of(values);
    address table=address_of(expressions);
    address book=address_of(pending);
    vf_walk_values(input.code,state,table,book,input.registers,host,true);
    vf_release_expressions(table);
    Span code=host.instruction_span(input.code);
    value_retain_origins(RewriteSpan(code.data,code.count,code.stride),book,host.values,host.rewrite,
        host.origin_stride,writer);
    vf_rebind_roots(vf_registers(state),input.outputs);
    vf_read_input_origins(book,RewriteSpan(input.inputs.data,input.inputs.count,input.inputs.stride),false,0,
        host.origin_stride,host.discard_origin,inputs);
    value_release_origins(book,host.origin_stride,host.discard_origin);
    vf_release_values(state);
}

address vf_reduction_part(address blocks,u64 part) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(blocks)+part*size_of<address>()));
}

RewriteSpan vf_reduction_root(address roots,u64 index) on cpu {
    return unsafe_position<RewriteSpan>(unsafe_address(address_bits(roots)+index*size_of<RewriteSpan>()));
}

struct VfReduction { address parts; Span registers; address roots; };

void value_reduction(VfReduction input,VfHost host,VfOriginWriter writer,address inputs) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin) requires nonzero(host.discard_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.truncate)
    requires nonzero(writer.attach) {
    VfValues entry=vf_empty_values();
    VfExpressions expressions=VfExpressions(vf_empty_rows(),vf_empty_rows(),vf_empty_rows());
    VfOriginBook pending=VfOriginBook(vf_empty_rows(),vf_empty_rows());
    address state=address_of(entry);
    address table=address_of(expressions);
    address book=address_of(pending);
    address entry_block=vf_reduction_part(input.parts,0u64);
    vf_walk_values(entry_block,state,table,book,input.registers,host,true);
    VfRows seed=unsafe_position<VfRegisters>(vf_registers(state)).aliases;
    VfRegisters aliases=VfRegisters(vf_copy_rows(seed,size_of<LocalValue>()),vf_empty_rows());
    address merged=address_of(aliases);
    u64 last=3u64;
    while(last!=0u64 && host.instruction_span(vf_reduction_part(input.parts,last)).count==0u64){last-=1u64;}
    u64 part=1u64;
    while(part<=last){
        address block=vf_reduction_part(input.parts,part);
        if(host.instruction_span(block).count!=0u64){
            bool final_part=part==last;
            VfValues working=final_part ? vf_take_values(state) : vf_fork_values(state);
            address active=address_of(working);
            vf_walk_values(block,active,table,book,input.registers,host,final_part);
            vf_merge_aliases(merged,vf_registers(active));
            vf_release_values(active);
        }
        part+=1u64;
    }
    vf_release_values(state);
    vf_release_expressions(table);
    if(pending.facts.count!=0u64){
        vf_order_origins(book,host.origin_stride);
        part=0u64;
        while(part<4u64 && pending.facts.count!=0u64){
            Span code=host.instruction_span(vf_reduction_part(input.parts,part));
            vf_retain_origin_block(RewriteSpan(code.data,code.count,code.stride),book,host.values,host.rewrite,
                host.origin_stride,writer);
            part+=1u64;
        }
    }
    if(inputs!=address()){
        // The original input registers still identify the reads waiting for a real input.
        u64 role=0u64;
        while(role<3u64){
            RewriteSpan root=vf_reduction_root(input.roots,role==2u64 ? 0u64 : 3u64+role);
            vf_read_input_origins(book,root,true,u32(role),host.origin_stride,host.discard_origin,inputs);
            role+=1u64;
        }
    }
    value_release_origins(book,host.origin_stride,host.discard_origin);
    u64 root=0u64;
    while(root<6u64){
        vf_rebind_roots(merged,vf_reduction_root(input.roots,root));
        root+=1u64;
    }
    vf_release_registers(merged);
}

RewriteSpan vf_origin_span(address rows_ptr) on cpu {
    OriginRows rows=unsafe_position<OriginRows>(rows_ptr);
    return RewriteSpan(rows.data,rows.count,size_of<u64>());
}

extern "C" ReductionEnds impl_prepare_reduction(ReductionInput input,ReductionHost kernel,ReductionConsumer consumer,
    cfn<Span,address> ensures memory(read) registers,cfn<void,address,address> move_part,
    VfHost host,VfOriginWriter writer,address inputs) on cpu
    requires nonzero(move_part) requires nonzero(kernel.clone)
    requires nonzero(kernel.open_part)
    requires nonzero(kernel.hoist) requires nonzero(kernel.close_part) requires nonzero(registers)
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin) requires nonzero(host.discard_origin)
    requires nonzero(host.instruction_span) requires nonzero(host.truncate)
    requires nonzero(writer.attach) {
    reduction_kernel(input,kernel,host.values,host.rewrite);
    Span reg_span=registers(kernel.context);
    array<RewriteSpan,6> roots=array<RewriteSpan,6>(
        vf_origin_span(kernel.roots[0]), vf_origin_span(kernel.roots[1]), vf_origin_span(kernel.roots[2]),
        vf_origin_span(kernel.roots[3]), vf_origin_span(kernel.roots[4]), vf_origin_span(kernel.roots[5]));
    array<address,4> parts=array<address,4>(kernel.entry,kernel.parts[0],kernel.parts[1],kernel.parts[2]);
    value_reduction(VfReduction(address_of(parts),reg_span,address_of(roots)),host,writer,inputs);
    let invariant=host.instruction_span(kernel.entry).count;
    if(consumer==ReductionConsumer::Shader){
        return ReductionEnds(invariant,invariant,invariant);
    }
    move_part(kernel.entry,kernel.parts[0]);
    let initialized=host.instruction_span(kernel.entry).count;
    if(consumer==ReductionConsumer::CpuRange){
        let combine=host.instruction_span(kernel.parts[2]);
        let right=roots[4];
        let projected=roots[1];
        bind_reduction_arguments(RewriteSpan(combine.data,combine.count,combine.stride),roots[5],
            Span(right.data,right.count,right.stride),Span(projected.data,projected.count,projected.stride),
            reg_span.count,host.rewrite);
        return ReductionEnds(invariant,initialized,initialized);
    }
    move_part(kernel.entry,kernel.parts[1]);
    let project_end=host.instruction_span(kernel.entry).count;
    move_part(kernel.entry,kernel.parts[2]);
    return ReductionEnds(invariant,initialized,project_end);
}
