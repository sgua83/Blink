module bootstrap.dead_values;
import bootstrap.private_slots;
import bootstrap.private_liveness;
import bootstrap.ir_dataflow;
import bootstrap.ordered_tree;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 size) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

struct DceStack { address rows; u64 count; u64 capacity; };

void push_dce<T>(inout DceStack stack,T value) on cpu {
    if(stack.count==stack.capacity){
        let heap=GetProcessHeap();
        u64 capacity=stack.capacity==0u64 ? 8u64 : stack.capacity*2u64;
        u64 size=capacity*size_of<T>();
        stack.rows=stack.capacity==0u64 ? HeapAlloc(heap,4,size) : HeapReAlloc(heap,4,stack.rows,size);
        stack.capacity=capacity;
    }
    address row=unsafe_address(address_bits(stack.rows)+stack.count*size_of<T>());
    unsafe_position<T>(row)=value;
    stack.count+=1u64;
}

T pop_dce<T>(inout DceStack stack) on cpu {
    stack.count-=1u64;
    address row=unsafe_address(address_bits(stack.rows)+stack.count*size_of<T>());
    return unsafe_position<T>(row);
}

void free_dce(DceStack stack) on cpu {
    if(stack.rows!=address()){HeapFree(GetProcessHeap(),0,stack.rows);}
}

extern "C" void RtlMoveMemory(address output,address input,usize bytes) on cpu from "KERNEL32.dll";

void retain_collective(address output,address needed,DceHost host) on cpu
    requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    let value=host.collective_rows(output);
    usize input=0u64;
    usize kept=0u64;
    while(input<value.rows.count){
        let row=span_item_at(value.rows,input);
        let reg=unsafe_position<usize>(unsafe_address(address_bits(row)+value.register_offset));
        if(live_has(needed,TilePrivateSpace::Register,reg)){
            if(kept!=input){RtlMoveMemory(span_item_at(value.rows,kept),row,value.rows.stride);}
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

DceDecision retain_instruction(address instruction,address needed,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.record)
    requires nonzero(host.prune_division) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    View value=host.ir.inspect(Node(instruction,N_INSTRUCTION));u32 kind=value.tag;
    // Copy actual scalar fields before requesting an exclusive physical owner.
    u64 first=value.a;u64 second=value.b;u64 index=value.c;u64 stored=value.d;u64 byte_offset=0u64;
    if(kind==OP_STORE_LOCAL_INDEXED){byte_offset=u64(unsafe_position<u32>(value.first.data));}
    if(kind==OP_TILE_COLLECTIVE){
        InstructionStorage storage=host.storage(instruction);retain_collective(storage.payload,needed,host);
        value=host.ir.inspect(Node(instruction,N_INSTRUCTION));
    }
    if(kind==OP_INTEGER_DIVIDE){
        View output=host.ir.inspect(value.right);
        u64 quotient=output.a;u64 remainder=output.tag==2?output.b:output.a;
        u32 original=output.tag==0?1:(output.tag==1?2:3);u32 retained=0;
        if((original&1)!=0&&live_has(needed,TilePrivateSpace::Register,quotient)){retained|=1;}
        if((original&2)!=0&&live_has(needed,TilePrivateSpace::Register,remainder)){retained|=2;}
        if(retained==0){
            host.record(context,instruction,DceRemoval(DceRemovalKind::Division,0u64,0u64,0u64,0u64));
            return DceDecision(value,false);
        }
        if(retained!=original){
            DceDivisionChoice choice;
            if(retained==1){choice=DceDivisionChoice::Quotient;}
            else if(retained==2){choice=DceDivisionChoice::Remainder;}
            else{choice=DceDivisionChoice::Both;}
            InstructionStorage storage=host.storage(instruction);
            host.prune_division(instruction,storage.payload,choice,quotient,remainder);
            value=host.ir.inspect(Node(instruction,N_INSTRUCTION));
        }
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
    DceStack pending=DceStack(address(),0u64,0u64);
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
struct DceBranch { DceCursor parent; InstructionStorage storage; address yes; u64 test; };
struct DceLoop { DceCursor parent; InstructionStorage storage; address body; address header; u64 test; };
enum DceWork:u32 {
    Begin(DceBlock)=0; Resume(DceCursor)=1; Scope(DceScope)=2; Branch(DceBranch)=3;
    LoopCondition(DceLoop)=4; LoopFinish(DceLoop)=5;
};

void retain_dce_slot(inout DceCursor cursor,DceHost host) on cpu requires nonzero(host.swap_instructions) {
    cursor.write-=1u64;
    if(cursor.write!=cursor.read){
        host.swap_instructions(span_item_at(cursor.code,cursor.read),span_item_at(cursor.code,cursor.write));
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
        push_dce(pending,DceWork::Branch(DceBranch(cursor,storage,yes,value.a)));
        push_dce(pending,DceWork::Begin(DceBlock(storage.second_code,live)));
        push_dce(pending,DceWork::Begin(DceBlock(storage.first_code,DceLive(yes,live.breaks,live.continues,live.exits))));
    }else{
        address header=private_loop(value.first,value.a,value.second,live.needed,live.breaks,live.continues,live.exits,empty,host.ir);
        address body=live_clone(header);
        push_dce(pending,DceWork::LoopCondition(DceLoop(cursor,storage,body,header,value.a)));
        push_dce(pending,DceWork::Begin(DceBlock(storage.second_code,DceLive(body,live.needed,header,live.exits))));
    }
}

void scan_elimination(inout DceStack pending,DceCursor start,address empty,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
    requires nonzero(host.swap_instructions) requires nonzero(host.discard_prefix) requires nonzero(host.record)
    requires nonzero(host.prune_division) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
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
        retain_dce_slot(cursor,host);
    }
    if(cursor.write!=0u64){host.discard_prefix(cursor.block.source,cursor.write);}
}

void resume_elimination(inout DceStack pending,DceCursor start,bool retained,DceHost host) on cpu
    requires nonzero(host.swap_instructions) {
    DceCursor cursor=start;
    if(retained){retain_dce_slot(cursor,host);}
    push_dce(pending,DceWork::Resume(cursor));
}

void finish_scope(inout DceStack pending,DceScope scope,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
    requires nonzero(host.swap_instructions) {
    bool observable=scope_observable(host.read_block(scope.body),scope.after,host);
    if(!observable){live_assign(scope.parent.block.live.needed,scope.after);}
    live_drop(scope.after);
    resume_elimination(pending,scope.parent,observable,host);
}

void finish_branch(inout DceStack pending,DceBranch branch,DceHost host) on cpu
    requires nonzero(host.read_block) requires nonzero(host.swap_instructions) {
    u64 yes_count=host.read_block(branch.storage.first_code).count;
    u64 no_count=host.read_block(branch.storage.second_code).count;
    bool retained=yes_count!=0u64||no_count!=0u64;
    address needed=branch.parent.block.live.needed;
    if(retained){live_merge(needed,branch.yes);}
    live_drop(branch.yes);
    if(retained){live_register(needed,branch.test);}
    resume_elimination(pending,branch.parent,retained,host);
}

void schedule_loop_condition(inout DceStack pending,DceLoop loop) on cpu {
    DceLive live=loop.parent.block.live;
    live_merge(loop.body,live.needed);
    live_register(loop.body,loop.test);
    push_dce(pending,DceWork::LoopFinish(loop));
    push_dce(pending,DceWork::Begin(DceBlock(loop.storage.first_code,DceLive(loop.body,live.breaks,live.continues,live.exits))));
}

void finish_loop(inout DceStack pending,DceLoop loop,DceHost host) on cpu requires nonzero(host.swap_instructions) {
    live_swap(loop.parent.block.live.needed,loop.body);
    live_drop(loop.body);
    live_drop(loop.header);
    resume_elimination(pending,loop.parent,true,host);
}

void advance_elimination(inout DceStack pending,DceWork work,address empty,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
    requires nonzero(host.swap_instructions) requires nonzero(host.discard_prefix) requires nonzero(host.record)
    requires nonzero(host.prune_division) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    match(work){
        DceWork::Begin(block){
            Span code=host.read_block(block.source);
            scan_elimination(pending,DceCursor(block,code,code.count,code.count),empty,context,host);
        }
        DceWork::Resume(cursor){scan_elimination(pending,cursor,empty,context,host);}
        DceWork::Scope(scope){finish_scope(pending,scope,host);}
        DceWork::Branch(branch){finish_branch(pending,branch,host);}
        DceWork::LoopCondition(loop){schedule_loop_condition(pending,loop);}
        DceWork::LoopFinish(loop){finish_loop(pending,loop,host);}
    }
}

void eliminate_code(address source,DceLive live,address empty,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
    requires nonzero(host.swap_instructions) requires nonzero(host.discard_prefix) requires nonzero(host.record)
    requires nonzero(host.prune_division) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
    handle heap=GetProcessHeap();
    address owner=HeapAlloc(heap,4,size_of<DceStack>());
    unsafe_position<DceStack>(owner)=DceStack(address(),0u64,0u64);
    push_dce(unsafe_position<DceStack>(owner),DceWork::Begin(DceBlock(source,live)));
    while(unsafe_position<DceStack>(owner).count!=0u64){
        DceWork work=pop_dce<DceWork>(unsafe_position<DceStack>(owner));
        advance_elimination(unsafe_position<DceStack>(owner),work,empty,context,host);
    }
    free_dce(unsafe_position<DceStack>(owner));
    HeapFree(heap,0,owner);
}

extern "C" void eliminate_values(address block,Span roots,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
   
    requires nonzero(host.swap_instructions) requires nonzero(host.discard_prefix)
    requires nonzero(host.record)
    requires nonzero(host.prune_division) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective) {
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
