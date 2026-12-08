module bootstrap.return_exit;

extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address allocation,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address allocation) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address destination,address source,usize bytes) on cpu from "KERNEL32.dll";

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

extern "C" OutputSelection select_output(address context,usize index,usize count,cfn<ParameterFacts,address,usize> describe) on cpu
    requires nonzero(describe) {
    usize at=index;
    while(at<count){
        let facts=describe(context,at);
        if(facts.dataset!=0){
            if(facts.writable!=0 && facts.binding==1){
                return OutputSelection(at,facts.declared!=0 ? OutputKind::GuardedDataset : OutputKind::Dataset,facts.declared);
            }
            if(facts.write!=0 && facts.binding==2){return OutputSelection(at,OutputKind::Element,1);}
        }else if(facts.writable!=0 && facts.tile==0){
            return OutputSelection(at,facts.declared!=0 ? OutputKind::GuardedValue : OutputKind::Value,facts.declared);
        }
        at+=1u64;
    }
    return OutputSelection(at,OutputKind::End,0);
}

extern "C" u32 check_element_guards(address context,usize count,GuardHost host) on cpu
    requires nonzero(host.advance) requires nonzero(host.initialized) requires nonzero(host.defer) {
    usize at=0u64;
    while(at<count){
        if(host.advance(context)!=0 && host.initialized(context)==0 && host.defer(context)==0){return 0;}
        at+=1u64;
    }
    return 1;
}

extern "C" u32 check_outputs(address context,CheckPass phase,cfn<ReturnedKind,address> next,cfn<u32,address,ReturnedKind> visit) on cpu
    requires nonzero(next) requires nonzero(visit) {
    ReturnedKind kind=next(context);
    while(kind!=ReturnedKind::End){
        let selected=phase==CheckPass::Own
            ? kind==ReturnedKind::Dataset || kind==ReturnedKind::Owned
            : kind==ReturnedKind::Value || kind==ReturnedKind::Owned;
        if(selected && visit(context,kind)==0){return 0;}
        kind=next(context);
    }
    return 1;
}

extern "C" u32 project_initialization(u32 dataset,u32 write,u32 application) on cpu {
    return dataset!=0 && write!=0 && application!=0 ? 1 : 0;
}

extern "C" u32 keep_temporary(u32 temporary,u32 owner,u32 may_own) on cpu {
    return temporary==0 || (owner!=0 && may_own!=0) ? 1 : 0;
}

extern "C" u32 hold_return(u32 kind) on cpu {return kind==2 || kind==3 ? 1 : 0;}

extern "C" void write_function_exit(address context,address scratch,Span slots,usize registers,address value,
    cfn<void,address,address> emit,cfn<usize,address,usize> reg) on cpu requires nonzero(emit) requires nonzero(reg) {
    let count=min(slots.count,registers);
    usize at=0u64;
    while(at<count){
        write_local(scratch,OP_STORE_LOCAL,word_at(slots,at),reg(value,at));
        emit(context,scratch);
        at+=1u64;
    }
    write_exit(scratch);
    emit(context,scratch);
}

address exit_address(ExitRows rows,usize index,usize stride) on cpu {
    return unsafe_address(address_bits(rows.data)+(rows.first+index)*stride);
}

extern "C" void exit_push(inout ExitRows rows,address source,usize stride) on cpu requires nonzero(stride) {
    if(rows.first+rows.count==rows.capacity){
        if(rows.first!=0u64){
            if(rows.count!=0u64){
                RtlMoveMemory(rows.data,exit_address(rows,0u64,stride),rows.count*stride);
            }
            rows.first=0u64;
        }else{
            let limit=9223372036854775807u64/stride;
            if(rows.capacity==limit){abort();return;}
            let capacity=min(limit,max(4u64,rows.capacity*2u64));
            let heap=GetProcessHeap();
            let data=rows.data==address() ? HeapAlloc(heap,0,capacity*stride)
                : HeapReAlloc(heap,0,rows.data,capacity*stride);
            if(data==address()){abort();return;}
            rows.data=data;
            rows.capacity=capacity;
        }
    }
    RtlMoveMemory(exit_address(rows,rows.count,stride),source,stride);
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
            RtlMoveMemory(exit_address(rows,first,stride),exit_address(rows,yes_end,stride),tail*stride);
        }
        rows.count-=yes_end-first;
    }
}

extern "C" u32 exit_take(inout ExitRows rows,address target,usize stride) on cpu {
    if(rows.count==0u64){return 0;}
    RtlMoveMemory(target,exit_address(rows,0u64,stride),stride);
    rows.first+=1u64;
    rows.count-=1u64;
    return 1;
}

extern "C" void exit_release(inout ExitRows rows,usize stride,cfn<void,address> drop_row) on cpu
    requires nonzero(drop_row) {
    usize index=0u64;
    while(index<rows.count){drop_row(exit_address(rows,index,stride));index+=1u64;}
    if(rows.data!=address()){HeapFree(GetProcessHeap(),0,rows.data);}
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

extern "C" void publish_body_code(BodyCode body,u32 scoped) on cpu
    requires nonzero(body.ir.inspect) requires nonzero(body.code.emit)
    requires nonzero(body.take) requires nonzero(body.append) {
    if(scoped==0){
        body.append(body.code.context,body.storage,0);
        return;
    }
    if(body.body.count!=0u64){
        let last=body.body.count-1u64;
        let tail=body.ir.inspect(node_at(body.body,last,N_INSTRUCTION));
        if(tail.tag==OP_EXIT_VALUE && !owns_exit(Span(body.body.data,last,body.body.stride),body.ir)){
            body.append(body.code.context,body.storage,1);
            return;
        }
    }
    write_scope(body.code.output,body.storage,body.take);
    body.code.emit(body.code.context,body.code.output);
}

extern "C" usize load_exit_slot(NativeEmitter code,u8 scalar,usize slot) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let reg=code.reg(code.context,scalar);
    write_local(code.output,OP_LOAD_LOCAL,reg,slot);
    code.emit(code.context,code.output);
    return reg;
}

