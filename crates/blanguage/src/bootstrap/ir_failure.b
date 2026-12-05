module bootstrap.ir_failure;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;
import bootstrap.ir_call_effects;

bool failure_token<const N:u32 in {20}>(DependencyText text,read array<u8,N> expected) on cpu {
 if(text.length!=usize(N)){return false;}
 u32 index=0;
 while(index<N){
  if(unsafe_position<u8>(unsafe_address(address_bits(text.data)+u64(index)))!=expected[index]){return false;}
  index+=1;
 }
 return true;
}
bool status_read(address reads,usize reg) on cpu {
    return (unsafe_position<u8>(unsafe_address(address_bits(reads)+reg/8u64))&u8(1u64<<(reg%8u64)))!=u8(0);
}
void record_status_read(address reads,usize reg) on cpu {
    let byte=unsafe_address(address_bits(reads)+reg/8u64);
    unsafe_position<u8>(byte)=unsafe_position<u8>(byte)|u8(1u64<<(reg%8u64));
}
void collect_status_reads(Span code,usize slot,address reads,Host ir) on cpu requires nonzero(ir.inspect) {
    usize index=0u64;
    while(index<code.count){
        let inst=ir.inspect(node_at(code,index,N_INSTRUCTION));
        if(inst.tag==OP_LOAD_LOCAL&&inst.b==slot){record_status_read(reads,inst.a);}
        if(effect_blocks(inst.tag)){
            collect_status_reads(inst.first,slot,reads,ir);
            collect_status_reads(inst.second,slot,reads,ir);
        }
        index+=1u64;
    }
}

bool consumed_status(View inst,address reads,LowerHost host) on cpu requires nonzero(host.effects.ir.inspect) {
    let call=host.effects.ir.inspect(inst.left);
    let target=host.effects.ir.inspect(call.left);
    if(target.tag!=0||compare_effect_name(effect_text(target.first),host.runtime)!=0||
        !failure_token(effect_text(target.second),"blink_error_consumed")||call.first.count==0u64){return false;}
    let argument=host.effects.ir.inspect(node_at(call.first,0u64,N_ARGUMENT));
    return argument.tag==0&&status_read(reads,word_at(argument.first,0u64));
}

void replace_status_reads(Span code,address reads,LowerHost host) on cpu
    requires nonzero(host.effects.ir.inspect) requires nonzero(host.replace) {
    usize index=0u64;
    while(index<code.count){
        let node=node_at(code,index,N_INSTRUCTION);
        let inst=host.effects.ir.inspect(node);
        if(inst.tag==OP_LOAD_LOCAL&&status_read(reads,inst.a)){
            host.replace(node.data,inst.a,0);
        }else if(inst.tag==OP_INVOKE&&consumed_status(inst,reads,host)){
            host.replace(node.data,word_at(inst.first,0u64),1);
        }else if(effect_blocks(inst.tag)){
            replace_status_reads(inst.first,reads,host);
            replace_status_reads(inst.second,reads,host);
        }
        index+=1u64;
    }
}

void fold_empty_status(FailureBlock block,LowerNode node,LowerHost host) on cpu
    requires nonzero(host.registers) requires nonzero(host.effects.ir.inspect) requires nonzero(host.replace) {
    let registers=host.registers(block.owner);
    let reads=HeapAlloc(GetProcessHeap(),8,(registers+7u64)/8u64);
    if(reads==address()){abort();}
    collect_status_reads(node.body,node.slot,reads,host.effects.ir);
    replace_status_reads(node.body,reads,host);
    HeapFree(GetProcessHeap(),0,reads);
}

extern "C" void cleanup_success_facts(Span code,usize slot,address facts,CleanupFactsHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.error) requires nonzero(host.zero) {
 usize index=0u64;
 while(index<code.count){
  View inst=host.ir.inspect(node_at(code,index,N_INSTRUCTION));
  if(inst.tag==OP_LOAD_LOCAL && inst.b==slot){
   host.zero(facts,inst.a);
  }else if(inst.tag==OP_INVOKE){
   CleanupError error=host.error(inst.left.data);
   if(error.present!=0 && error.slot==slot){host.zero(facts,error.reg);}
  }else if(inst.tag==OP_SCOPE || inst.tag==OP_CLEANUP){
   cleanup_success_facts(inst.first,slot,facts,host);
  }else if(inst.tag==OP_BRANCH || inst.tag==OP_LOOP_VALUE){
   cleanup_success_facts(inst.first,slot,facts,host);
   cleanup_success_facts(inst.second,slot,facts,host);
  }
  index+=1u64;
 }
}

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

enum FailureStep:u32 { Next=0; FirstChild=1; LastChild=2; Scope=3; };
struct FailureFrame {
    address parent;
    FailureBlock block;
    address second;
    Word test;
    u32 flags;
    FailureStep step;
};

address failure_frame(address parent,address input,FailureWalkHost host) on cpu
    requires nonzero(host.open) {
    let prefix=size_of<FailureFrame>();
    let frame=HeapAlloc(GetProcessHeap(),0,prefix+host.bytes+host.alignment-1u64);
    if(frame==address()){abort();}
    let slot=unsafe_address((address_bits(frame)+prefix+host.alignment-1u64)&~(host.alignment-1u64));
    let block=host.open(slot,host.state,input);
    unsafe_position<FailureFrame>(frame)=FailureFrame(parent,block,address(),Word(0,0u64),0,FailureStep::Next);
    return frame;
}

extern "C" address start_failure_walk(address input,FailureWalkHost host) on cpu
    requires nonzero(host.open) {
    return failure_frame(address(),input,host);
}

void finish_failure(FailureBlock block,Word test,LowerHost host) on cpu
    requires nonzero(host.reg) requires nonzero(host.constant) requires nonzero(host.compare) requires nonzero(host.finish_if) {
    usize condition=test.value;
    if(test.present==0){
        let zero=host.reg(block.owner,0);
        condition=host.reg(block.owner,1);
        host.constant(block.owner,block.output,zero,0u64);
        host.compare(block.owner,block.output,condition,test.value,zero);
    }
    host.finish_if(block.owner,block.output,condition,block.yes,block.no);
}

void merge_failure(FailureBlock block,usize slot,usize error,LowerHost host) on cpu
    requires nonzero(host.reg) requires nonzero(host.load) requires nonzero(host.constant) requires nonzero(host.compare)
    requires nonzero(host.join) requires nonzero(host.store) requires nonzero(host.finish_if) {
    let previous=host.reg(block.owner,0);
    let joined=host.reg(block.owner,0);
    let zero=host.reg(block.owner,0);
    let present=host.reg(block.owner,1);
    host.load(block.owner,block.yes,previous,slot);
    host.constant(block.owner,block.yes,zero,0u64);
    host.compare(block.owner,block.yes,present,previous,zero);
    host.join(block.owner,block.joined,joined,previous,error);
    host.store(block.owner,block.joined,slot,joined);
    host.store(block.owner,block.unjoined,slot,error);
    host.finish_if(block.owner,block.yes,present,block.joined,block.unjoined);
}

struct PreparedCleanup { u64 error; u64 test; };

PreparedCleanup prepare_cleanup(FailureBlock block,LowerNode node,LowerHost host) on cpu
    requires nonzero(host.capture) requires nonzero(host.reg) requires nonzero(host.constant)
    requires nonzero(host.store) requires nonzero(host.cleanup_body) requires nonzero(host.load) requires nonzero(host.compare) {
    host.capture(block.owner,node.source,node.payload,1);
    let zero=host.reg(block.owner,0);
    let error=host.reg(block.owner,0);
    let failed=host.reg(block.owner,1);
    host.constant(block.owner,block.output,zero,0u64);
    host.store(block.owner,block.output,node.slot,zero);
    host.cleanup_body(block.owner,block.output,node.first);
    host.load(block.owner,block.output,error,node.slot);
    host.compare(block.owner,block.output,failed,error,zero);
    return PreparedCleanup(error,failed);
}

extern "C" FailureAction run_failure_walk(inout address cursor,FailureWalkHost host) on cpu
    requires nonzero(host.open) requires nonzero(host.close) requires nonzero(host.lower.next)
    requires nonzero(host.lower.reg) requires nonzero(host.lower.capture) requires nonzero(host.lower.set_error)
    requires nonzero(host.lower.original) requires nonzero(host.lower.cleanup_body) requires nonzero(host.lower.cleanup_scope)
    requires nonzero(host.lower.registers) requires nonzero(host.lower.replace) requires nonzero(host.lower.constant) requires nonzero(host.lower.load)
    requires nonzero(host.lower.store) requires nonzero(host.lower.compare) requires nonzero(host.lower.raise)
    requires nonzero(host.lower.join) requires nonzero(host.lower.finish_if) requires nonzero(host.lower.effects.ir.inspect)
    requires nonzero(host.lower.effects.contains) {
    while(true){
        let frame=cursor;
        let block=unsafe_position<FailureFrame>(frame).block;
        let step=unsafe_position<FailureFrame>(frame).step;
        if(step==FailureStep::Scope){
            finish_failure(block,unsafe_position<FailureFrame>(frame).test,host.lower);
            unsafe_position<FailureFrame>(frame).step=FailureStep::Next;
            continue;
        }
        if(step==FailureStep::FirstChild){
            unsafe_position<FailureFrame>(frame).step=FailureStep::LastChild;
            cursor=failure_frame(frame,unsafe_position<FailureFrame>(frame).second,host);
            continue;
        }
        if(step==FailureStep::LastChild){
            host.lower.original(block.owner,block.output);
            unsafe_position<FailureFrame>(frame).step=FailureStep::Next;
            continue;
        }
        let node=host.lower.next(block.owner);
        if(node.present==0){
            let flags=unsafe_position<FailureFrame>(frame).flags;
            cursor=unsafe_position<FailureFrame>(frame).parent;
            host.close(block.owner,1);
            HeapFree(GetProcessHeap(),0,frame);
            if(cursor==address()){return FailureAction(address(),address(),flags,0,0u64,0u64);}
            unsafe_position<FailureFrame>(cursor).flags|=flags;
            continue;
        }
        if(node.kind==3||node.kind==4||node.kind==5){
            unsafe_position<FailureFrame>(frame).second=node.second;
            unsafe_position<FailureFrame>(frame).step=node.kind==3 ? FailureStep::LastChild : FailureStep::FirstChild;
            cursor=failure_frame(frame,node.first,host);
            continue;
        }

        usize error=0u64;
        Word test=Word(0,0u64);
        u32 branch=0;
        u32 existing=0;
        if(node.kind==1){
            if(!effect_body(node.body,host.lower.effects,1)){
                fold_empty_status(block,node,host.lower);
                host.lower.cleanup_scope(block.owner,block.output,node.first);
                unsafe_position<FailureFrame>(frame).flags|=1;
                continue;
            }
            let prepared=prepare_cleanup(block,node,host.lower);
            test=Word(1,prepared.test);
            error=prepared.error;
            branch=node.continuation==2 ? 2 : 1;
            existing=1;
        }else if(node.kind==2&&node.continuation!=0){
            let instruction=host.lower.effects.ir.inspect(Node(node.source,N_INSTRUCTION));
            if(effect_call(instruction.left,host.lower.effects,1)){
                error=node.error.value;
                if(node.error.present==0){
                    error=host.lower.reg(block.owner,0);
                    host.lower.set_error(node.error_slot,error);
                }
                host.lower.capture(block.owner,node.source,node.payload,0);
                host.lower.original(block.owner,block.output);
                test=Word(0,error);
                branch=node.continuation;
            }
        }
        if(branch==0){
            host.lower.original(block.owner,block.output);
            continue;
        }
        unsafe_position<FailureFrame>(frame).flags|=1;
        if(branch==2){
            unsafe_position<FailureFrame>(frame).flags|=2;
            unsafe_position<FailureFrame>(frame).step=FailureStep::Scope;
            unsafe_position<FailureFrame>(frame).test=test;
            return FailureAction(block.owner,block.yes,0,existing,error,node.slot);
        }
        if(branch==1){host.lower.raise(block.owner,block.yes,error);}
        else{merge_failure(block,node.slot,error,host.lower);}
        finish_failure(block,test,host.lower);
    }
}

extern "C" void release_failure_walk(address current,FailureWalkHost host) on cpu
    requires nonzero(host.close) {
    address frame=current;
    while(frame!=address()){
        let owner=unsafe_position<FailureFrame>(frame);
        host.close(owner.block.owner,0);
        HeapFree(GetProcessHeap(),0,frame);
        frame=owner.parent;
    }
}
