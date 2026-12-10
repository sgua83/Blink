module bootstrap.dead_values;
import bootstrap.private_slots;
import bootstrap.ir_rewrite;
import bootstrap.private_liveness;
import bootstrap.ir_dataflow;
import bootstrap.stage_fusion_state;
import bootstrap.ordered_tree;

struct DceStack { ReadStorage storage; u64 count; };

void push_dce<T>(inout DceStack stack,T value) on cpu {
    reserve_reads(stack.storage,stack.count+1u64,size_of<T>(),0);
    unsafe_position<T>(read_row(stack.storage,stack.count,size_of<T>()))=value;
    stack.count+=1u64;
}

T pop_dce<T>(inout DceStack stack) on cpu {
    stack.count-=1u64;
    return unsafe_position<T>(read_row(stack.storage,stack.count,size_of<T>()));
}

void free_dce(DceStack stack) on cpu {
    release_reads(stack.storage);
}

void retain_collective(address output,address needed,DceHost host) on cpu
    requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    let value=host.collective_rows(output);
    usize input=0u64;
    usize kept=0u64;
    while(input<value.rows.count){
        let row=span_item_at(value.rows,input);
        let reg=unsafe_position<usize>(unsafe_address(address_bits(row)+value.register_offset));
        if(live_has(needed,TilePrivateSpace::Register,reg)){
            if(kept!=input){move_ir_row(value.rows,kept,input);}
            kept+=1u64;
        }
        input+=1u64;
    }
    host.resize_collective(output,kept);
}

bool dce_any_local(address needed,u64 first,u64 length) on cpu {
    u64 index=0u64;
    while(index<length){
        if(live_has(needed,TilePrivateSpace::Local,first+index)){return true;}
        index+=1u64;
    }
    return false;
}
DceResults dce_results(View instruction,address needed,DceHost host) on cpu requires nonzero(host.ir.inspect) {
    DceResults output=DceResults(0,0);
    Results values=view_results(instruction,host.ir);
    while(true){
        Word value=next_result(values);if(value.present==0){break;}
        output.present=1;
        if(live_has(needed,TilePrivateSpace::Register,value.value)){output.needed=1;break;}
    }
    return output;
}
address span_item_at(Span code,u64 index) on cpu {
    return unsafe_address(address_bits(code.data)+index*u64(code.stride));
}

struct DceDecision { View value; bool retained; };

DceDecision retain_division(address instruction,View value,address needed,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage)
    requires nonzero(host.record) requires nonzero(host.prune_origin) {
    View output=host.ir.inspect(value.right);
    u64 quotient=output.a;
    u64 remainder=output.tag==2 ? output.b : output.a;
    u32 original=output.tag==2 ? 3 : output.tag+1;
    u32 retained=0;
    if((original&1)!=0&&live_has(needed,TilePrivateSpace::Register,quotient)){retained|=1;}
    if((original&2)!=0&&live_has(needed,TilePrivateSpace::Register,remainder)){retained|=2;}
    if(retained==0){
        host.record(context,instruction,DceRemoval(DceRemovalKind::Division,0u64,0u64,0u64,0u64));
        return DceDecision(value,false);
    }
    if(retained==original){return DceDecision(value,true);}
    write_division_result(host.storage(instruction).payload,retained,quotient,remainder);
    host.prune_origin(instruction,original,retained);
    return DceDecision(host.ir.inspect(Node(instruction,N_INSTRUCTION)),true);
}

DceDecision retain_instruction(address instruction,address needed,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.record)
    requires nonzero(host.prune_origin) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    View value=host.ir.inspect(Node(instruction,N_INSTRUCTION));u32 kind=value.tag;
    if(kind==OP_INTEGER_DIVIDE){return retain_division(instruction,value,needed,context,host);}
    // Copy actual scalar fields before requesting an exclusive physical owner.
    u64 first=value.a;u64 second=value.b;u64 index=value.c;u64 stored=value.d;u64 byte_offset=0u64;
    if(kind==OP_STORE_LOCAL_INDEXED){byte_offset=u64(unsafe_position<u32>(value.first.data));}
    if(kind==OP_TILE_COLLECTIVE){
        InstructionStorage storage=host.storage(instruction);retain_collective(storage.payload,needed,host);
        value=host.ir.inspect(Node(instruction,N_INSTRUCTION));
    }
    bool exempt=kind==OP_ATOMIC||kind==OP_APPEND||kind==OP_PRINT||kind==OP_INVOKE;
    if(!exempt){
        DceResults live=dce_results(value,needed,host);
        if(live.present!=0&&live.needed==0){
            host.record(context,instruction,DceRemoval(DceRemovalKind::Values,0u64,0u64,0u64,0u64));
            return DceDecision(value,false);
        }
    }
    if(kind==OP_STORE_LOCAL&&!live_has(needed,TilePrivateSpace::Local,first)){
        host.record(context,instruction,DceRemoval(DceRemovalKind::DirectWrite,second,0u64,0u64,0u64));return DceDecision(value,false);
    }
    if(kind==OP_STORE_LOCAL_INDEXED&&!dce_any_local(needed,first,second)){
        host.record(context,instruction,DceRemoval(DceRemovalKind::IndexedWrite,stored,index,second,byte_offset));return DceDecision(value,false);
    }
    return DceDecision(value,true);
}

u32 scope_observation(View value,address after,DceHost host) on cpu requires nonzero(host.ir.inspect) {
    u32 kind=value.tag;
    if(kind==OP_STORE_LOCAL){return u32(live_has(after,TilePrivateSpace::Local,value.a));}
    if(kind==OP_STORE_LOCAL_INDEXED){return u32(dce_any_local(after,value.a,value.b));}
    if(kind==OP_LOOP_VALUE||kind==OP_STORE_INDEXED||kind==OP_STORE
        ||kind==OP_ATOMIC||kind==OP_APPEND||kind==OP_PRINT||kind==OP_INVOKE
        ||kind==OP_TILE_PUBLISH||kind==OP_TILE_COLLECTIVE||kind==OP_TILE_BARRIER
        ||kind==OP_TEXTURE_STORE){return 1;}
    return dce_results(value,after,host).needed;
}

bool scope_observable(Span source,address after,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block) {
    DceStack pending=DceStack(ReadStorage(address(),0u64),0u64);
    push_dce(pending,source);
    while(pending.count!=0u64){
        Span code=pop_dce<Span>(pending);
        u64 index=0u64;
        while(index<code.count){
            address instruction=span_item_at(code,index);
            index+=1u64;
            View value=host.ir.inspect(Node(instruction,N_INSTRUCTION));
            if(value.tag==OP_SCOPE||value.tag==OP_BRANCH){
                InstructionStorage storage=host.storage(instruction);
                Span tail=Span(span_item_at(code,index),code.count-index,code.stride);
                push_dce(pending,tail);
                if(value.tag==OP_BRANCH){push_dce(pending,host.read_block(storage.second_code));}
                push_dce(pending,host.read_block(storage.first_code));
                break;
            }
            if(scope_observation(value,after,host)!=0){
                free_dce(pending);
                return true;
            }
        }
    }
    free_dce(pending);
    return false;
}

struct DceLive { address needed; address breaks; address continues; address exits; };
struct DceBlock { address source; DceLive live; };
struct DceCursor { DceBlock block; Span code; u64 read; u64 write; };
struct DceScope { DceCursor parent; address body; address after; };
struct DceBranch { DceCursor parent; address first; address second; address yes; u64 test; };
struct DceLoop { DceCursor parent; address condition; address body; address header; u64 test; };
enum DceWork:u32 {
    Begin(DceBlock)=0; Resume(DceCursor)=1; Scope(DceScope)=2; Branch(DceBranch)=3;
    LoopCondition(DceLoop)=4; LoopFinish(DceLoop)=5;
};

void retain_dce_slot(inout DceCursor cursor) on cpu {
    cursor.write-=1u64;
    if(cursor.write!=cursor.read){
        swap_ir_rows(cursor.code,cursor.read,cursor.write);
    }
}

void schedule_elimination(inout DceStack pending,DceCursor cursor,address instruction,View value,address empty,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) {
    DceLive live=cursor.block.live;
    InstructionStorage storage=host.storage(instruction);
    if(value.tag==OP_SCOPE){
        address after=live_clone(live.needed);
        push_dce(pending,DceWork::Scope(DceScope(cursor,storage.first_code,after)));
        push_dce(pending,DceWork::Begin(DceBlock(storage.first_code,DceLive(live.needed,live.breaks,live.continues,after))));
    }else if(value.tag==OP_BRANCH){
        address yes=live_clone(live.needed);
        push_dce(pending,DceWork::Branch(DceBranch(cursor,storage.first_code,storage.second_code,yes,value.a)));
        push_dce(pending,DceWork::Begin(DceBlock(storage.second_code,live)));
        push_dce(pending,DceWork::Begin(DceBlock(storage.first_code,DceLive(yes,live.breaks,live.continues,live.exits))));
    }else{
        address header=private_loop(value.first,value.a,value.second,live.needed,live.breaks,live.continues,live.exits,empty,host.ir);
        address body=live_clone(header);
        push_dce(pending,DceWork::LoopCondition(DceLoop(cursor,storage.first_code,body,header,value.a)));
        push_dce(pending,DceWork::Begin(DceBlock(storage.second_code,DceLive(body,live.needed,header,live.exits))));
    }
}

void scan_elimination(inout DceStack pending,DceCursor start,address empty,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
    requires nonzero(host.discard_prefix) requires nonzero(host.record)
    requires nonzero(host.prune_origin) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    DceCursor cursor=start;
    DceLive live=cursor.block.live;
    while(cursor.read!=0u64){
        cursor.read-=1u64;
        address instruction=span_item_at(cursor.code,cursor.read);
        DceDecision decision=retain_instruction(instruction,live.needed,context,host);
        if(!decision.retained){continue;}
        View value=decision.value;
        if(value.tag==OP_SCOPE||value.tag==OP_BRANCH||value.tag==OP_LOOP_VALUE){
            schedule_elimination(pending,cursor,instruction,value,empty,host);
            return;
        }
        private_instruction(value,live.needed,live.breaks,live.continues,live.exits,empty,host.ir);
        retain_dce_slot(cursor);
    }
    if(cursor.write!=0u64){host.discard_prefix(cursor.block.source,cursor.write);}
}

void resume_elimination(inout DceStack pending,DceCursor start,bool retained) on cpu {
    DceCursor cursor=start;
    if(retained){retain_dce_slot(cursor);}
    push_dce(pending,DceWork::Resume(cursor));
}

void finish_scope(inout DceStack pending,DceScope scope,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block) {
    bool observable=scope_observable(host.read_block(scope.body),scope.after,host);
    if(!observable){live_assign(scope.parent.block.live.needed,scope.after);}
    live_drop(scope.after);
    resume_elimination(pending,scope.parent,observable);
}

void finish_branch(inout DceStack pending,DceBranch branch,DceHost host) on cpu
    requires nonzero(host.read_block) {
    u64 yes_count=host.read_block(branch.first).count;
    u64 no_count=host.read_block(branch.second).count;
    bool retained=yes_count!=0u64||no_count!=0u64;
    address needed=branch.parent.block.live.needed;
    if(retained){live_merge(needed,branch.yes);}
    live_drop(branch.yes);
    if(retained){live_register(needed,branch.test);}
    resume_elimination(pending,branch.parent,retained);
}

void schedule_loop_condition(inout DceStack pending,DceLoop loop) on cpu {
    DceLive live=loop.parent.block.live;
    live_merge(loop.body,live.needed);
    live_register(loop.body,loop.test);
    push_dce(pending,DceWork::LoopFinish(loop));
    push_dce(pending,DceWork::Begin(DceBlock(loop.condition,DceLive(loop.body,live.breaks,live.continues,live.exits))));
}

void finish_loop(inout DceStack pending,DceLoop loop) on cpu {
    live_swap(loop.parent.block.live.needed,loop.body);
    live_drop(loop.body);
    live_drop(loop.header);
    resume_elimination(pending,loop.parent,true);
}

void advance_elimination(inout DceStack pending,DceWork work,address empty,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
    requires nonzero(host.discard_prefix) requires nonzero(host.record)
    requires nonzero(host.prune_origin) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    match(work){
        DceWork::Begin(block){
            Span code=host.read_block(block.source);
            scan_elimination(pending,DceCursor(block,code,code.count,code.count),empty,context,host);
        }
        DceWork::Resume(cursor){scan_elimination(pending,cursor,empty,context,host);}
        DceWork::Scope(scope){finish_scope(pending,scope,host);}
        DceWork::Branch(branch){finish_branch(pending,branch,host);}
        DceWork::LoopCondition(loop){schedule_loop_condition(pending,loop);}
        DceWork::LoopFinish(loop){finish_loop(pending,loop);}
    }
}

void eliminate_code(address source,DceLive live,address empty,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
    requires nonzero(host.discard_prefix) requires nonzero(host.record)
    requires nonzero(host.prune_origin) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    DceStack pending=DceStack(ReadStorage(address(),0u64),0u64);
    push_dce(pending,DceWork::Begin(DceBlock(source,live)));
    while(pending.count!=0u64){
        DceWork work=pop_dce<DceWork>(pending);
        advance_elimination(pending,work,empty,context,host);
    }
    free_dce(pending);
}

extern "C" void eliminate_values(address block,Span roots,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
    requires nonzero(host.discard_prefix)
    requires nonzero(host.record)
    requires nonzero(host.prune_origin) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    OrderedTree needed=empty;
    let live=address_of(needed);
    let none=address_of(empty);
    usize index=0u64;
    while(index<roots.count){
        live_register(live,unsafe_position<usize>(span_item_at(roots,index)));
        index+=1u64;
    }
    eliminate_code(block,DceLive(live,none,none,none),none,context,host);
    private_slots_clear(live);
}
