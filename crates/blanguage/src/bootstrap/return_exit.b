module bootstrap.return_exit;
import blink.windows.native_rows;

extern "C" Statement statement_form(u32 context,u32 expected,u32 expression) on cpu {
    if(context==0){return Statement::NoContext;}
    if(expected==0){return expression==0 ? Statement::Finish : Statement::VoidValue;}
    if(expected==1){return expression==0 ? Statement::BadNever : Statement::Never;}
    if(expression==0){return Statement::EmptyValue;}
    return expected==2 ? Statement::Value : Statement::Dataset;
}

extern "C" Evaluation statement_evaluation(Statement form,u32 continuing,u32 present,u32 kind) on cpu {
    if(continuing==0){return Evaluation::Complete;}
    if(form==Statement::Never){return Evaluation::BadNever;}
    if(present==0 || (form==Statement::Dataset && kind!=2)){
        return form==Statement::Dataset ? Evaluation::MissingDataset : Evaluation::MissingValue;
    }
    return Evaluation::Check;
}

extern "C" OutputSelection classify_output(ParameterFacts facts) on cpu {
    if(facts.dataset!=0){
        if(facts.writable!=0 && facts.binding==1){
            return OutputSelection(facts.declared!=0 ? OutputKind::GuardedDataset : OutputKind::Dataset,facts.declared);
        }
        if(facts.write!=0 && facts.binding==2){return OutputSelection(OutputKind::Element,1);}
    }else if(facts.writable!=0 && facts.tile==0){
        return OutputSelection(facts.declared!=0 ? OutputKind::GuardedValue : OutputKind::Value,facts.declared);
    }
    return OutputSelection(OutputKind::End,0);
}

extern "C" u32 check_element_guards(address context,usize count,
    cfn<u32,address> advance,cfn<u32,address> initialized,cfn<u32,address> defer) on cpu
    requires nonzero(advance) requires nonzero(initialized) requires nonzero(defer) {
    usize at=0u64;
    while(at<count){
        if(advance(context)!=0 && initialized(context)==0 && defer(context)==0){return 0;}
        at+=1u64;
    }
    return 1;
}

extern "C" u32 output_selected(CheckPass phase,ReturnedKind kind) on cpu {
    if(phase==CheckPass::Own){return kind==ReturnedKind::Dataset || kind==ReturnedKind::Owned ? 1 : 0;}
    return kind==ReturnedKind::Value || kind==ReturnedKind::Owned ? 1 : 0;
}

extern "C" u32 project_initialization(u32 dataset,u32 write,u32 application) on cpu {
    return dataset!=0 && write!=0 && application!=0 ? 1 : 0;
}

extern "C" u32 keep_temporary(u32 temporary,u32 owner,u32 may_own) on cpu {
    return temporary==0 || (owner!=0 && may_own!=0) ? 1 : 0;
}

extern "C" u32 hold_return(u32 kind) on cpu {return kind==2 || kind==3 ? 1 : 0;}

extern "C" void write_function_exit(NativeEmitter code,Span slots,Span registers) on cpu requires nonzero(code.emit) {
    let count=min(slots.count,registers.count);
    usize at=0u64;
    while(at<count){
        write_local(code.output,OP_STORE_LOCAL,word_at(slots,at),word_at(registers,at));
        code.emit(code.context,code.output);
        at+=1u64;
    }
    write_exit(code.output);
    code.emit(code.context,code.output);
}

address exit_address(ExitRows rows,usize index,usize stride) on cpu {
    return unsafe_address(address_bits(rows.data)+(rows.first+index)*stride);
}

extern "C" void exit_push(inout ExitRows rows,address source,usize stride) on cpu requires nonzero(stride) {
    if(rows.first+rows.count==rows.capacity){
        if(rows.first!=0u64){
            if(rows.count!=0u64){
                copy_bytes(rows.data,exit_address(rows,0u64,stride),rows.count*stride);
            }
            rows.first=0u64;
        }else{
            let limit=9223372036854775807u64/stride;
            if(rows.capacity==limit){abort_memory();}
            let capacity=min(limit,max(4u64,rows.capacity*2u64));
            rows.data=realloc_bytes(rows.data,capacity*stride);
            rows.capacity=capacity;
        }
    }
    copy_bytes(exit_address(rows,rows.count,stride),source,stride);
    rows.count+=1u64;
}

extern "C" void exit_select(inout ExitRows rows,usize first,usize yes_end,u32 truth,usize stride,cfn<void,address> drop_row) on cpu
    requires nonzero(drop_row) {
    let end=truth!=0 ? rows.count : yes_end;
    usize index=truth!=0 ? yes_end : first;
    while(index<end){drop_row(exit_address(rows,index,stride));index+=1u64;}
    if(truth!=0){rows.count=yes_end;}
    else{
        let tail=rows.count-yes_end;
        if(tail!=0u64 && first!=yes_end){
            copy_bytes(exit_address(rows,first,stride),exit_address(rows,yes_end,stride),tail*stride);
        }
        rows.count-=yes_end-first;
    }
}

extern "C" u32 exit_take(inout ExitRows rows,address target,usize stride) on cpu {
    if(rows.count==0u64){return 0;}
    copy_bytes(target,exit_address(rows,0u64,stride),stride);
    rows.first+=1u64;
    rows.count-=1u64;
    return 1;
}

extern "C" void exit_release(inout ExitRows rows,usize stride,cfn<void,address> drop_row) on cpu
    requires nonzero(drop_row) {
    usize index=0u64;
    while(index<rows.count){drop_row(exit_address(rows,index,stride));index+=1u64;}
    free_bytes(rows.data);
}

bool owns_exit(Span code,Host ir) on cpu requires nonzero(ir.inspect) {
 usize at=0u64;
 while(at<code.count){
  let node=ir.inspect(node_at(code,at,N_INSTRUCTION));
  if(node.tag==OP_EXIT_VALUE){return true;}
  if((node.tag==OP_BRANCH||node.tag==OP_LOOP_VALUE)&&(owns_exit(node.first,ir)||owns_exit(node.second,ir))){return true;}
  at+=1u64;
 }
 return false;
}

extern "C" BodyCodeAction body_code_action(Span body,Host ir,u32 scoped) on cpu
    requires nonzero(ir.inspect) {
    if(scoped==0){return BodyCodeAction::Append;}
    if(body.count!=0u64){
        let last=body.count-1u64;
        let tail=ir.inspect(node_at(body,last,N_INSTRUCTION));
        if(tail.tag==OP_EXIT_VALUE && !owns_exit(Span(body.data,last,body.stride),ir)){
            return BodyCodeAction::AppendTrim;
        }
    }
    return BodyCodeAction::Scope;
}

extern "C" usize load_exit_slot(NativeEmitter code,u8 scalar,usize slot) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let reg=code.reg(code.context,scalar);
    write_local(code.output,OP_LOAD_LOCAL,reg,slot);
    code.emit(code.context,code.output);
    return reg;
}


void selection_stores(address context, NativeEmitter code,
    cfn<void,address,u32,address> append, Span slots, Span regs, u32 side) on cpu
    requires nonzero(append) {
    usize index = 0u64;
    while (index < min(slots.count, regs.count)) {
        write_local(code.output, OP_STORE_LOCAL, word_at(slots, index), word_at(regs, index));
        append(context, side, code.output);
        index += 1u64;
    }
}

extern "C" SelectionResultPlan selection_result_plan(u32 truth, u32 uniform,
    u32 yes, u32 no, u32 yes_uniform, u32 no_uniform) on cpu {
    if (truth != 0) {
        return SelectionResultPlan(truth == 2 ? SelectionOutcome::KnownYes : SelectionOutcome::KnownNo, 0);
    }
    if (yes == 0 && no == 0) { return SelectionResultPlan(SelectionOutcome::Empty, 0); }
    u32 out_uniform = uniform != 0 && (yes == 0 || yes_uniform != 0) && (no == 0 || no_uniform != 0) ? 1 : 0;
    SelectionOutcome outcome = yes != 0 && no != 0 ? SelectionOutcome::Both
        : (yes != 0 ? SelectionOutcome::OnlyYes : SelectionOutcome::OnlyNo);
    return SelectionResultPlan(outcome, out_uniform);
}

extern "C" void selection_emit_branch(usize condition, NativeEmitter code, NativeBlocks blocks,
    Span slots, Span yes_regs, Span no_regs, Span components, address results,
    address append_context, cfn<void,address,u32,address> append) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(blocks.take)
    requires nonzero(append) {
    selection_stores(append_context, code, append, slots, yes_regs, 0);
    selection_stores(append_context, code, append, slots, no_regs, 1);
    write_branch(code.output, condition, blocks);
    code.emit(code.context, code.output);
    usize count = min(slots.count, components.count);
    usize index = 0u64;
    while (index < count) {
        u8 scalar = unsafe_position<u8>(unsafe_address(address_bits(components.data) + index * components.stride));
        usize reg_val = load_exit_slot(code, scalar, word_at(slots, index));
        unsafe_position<usize>(unsafe_address(address_bits(results) + index * size_of<usize>())) = reg_val;
        index += 1u64;
    }
}

extern "C" usize task_origin_index(NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    return emit_constant(code, NATIVE_U32, 0u64);
}

usize emit_origin_identity(NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let register = code.reg(code.context, NATIVE_U32);
    write_constant(code.output, register, NATIVE_U32, register);
    code.emit(code.context, code.output);
    return register;
}

extern "C" usize task_return_origin(NativeEmitter code, usize register, usize active, u32 open,
    u32 all_params, address rows, usize count, address context,
    cfn<TaskOriginGuard,address,usize> guard_fn) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(guard_fn) {
    bool select = open == 0 && active > 1u64;
    bool direct = select && all_params != 0;
    usize exit = emit_origin_identity(code);
    usize result = exit;
    usize index = 0u64;
    while (index < count) {
        address slot = unsafe_address(address_bits(rows) + index * size_of<TaskOriginRow>());
        TaskOriginRow row = unsafe_position<TaskOriginRow>(slot);
        usize origin = exit;
        if (select && row.active != 0) {
            TaskOriginGuard guard = direct
                ? TaskOriginGuard(1, emit_comparison(code, u8(0), register, row.input))
                : guard_fn(context, index);
            if (guard.present != 0) {
                origin = emit_origin_identity(code);
                result = emit_select_word(code, guard.register, origin, result);
            }
        }
        unsafe_position<TaskOriginRow>(slot).origin = origin;
        index += 1u64;
    }
    return result;
}
