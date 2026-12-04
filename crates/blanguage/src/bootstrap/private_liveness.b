module bootstrap.private_liveness;
import bootstrap.ir_dataflow;
import bootstrap.ir_tiles;
import codec.ir_dataflow;
import bootstrap.ordered_tree;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address bytes,usize size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

address private_item_at(Span span,usize index) on cpu {
    return unsafe_address(address_bits(span.data)+u64(index)*u64(span.stride));
}

const usize LIVE_STRIDE = size_of<OrderedNode>() + size_of<TilePrivateKey>();

extern "C" i32 private_slot_order(address left,address right) on cpu {
    let a = unsafe_position<TilePrivateKey>(left);
    let b = unsafe_position<TilePrivateKey>(right);
    if (a.space != b.space) { return u64(a.space) < u64(b.space) ? -i32(1) : i32(1); }
    if (a.index == b.index) { return i32(0); }
    return a.index < b.index ? -i32(1) : i32(1);
}

OrderedPlace live_place(address slots,TilePrivateKey key) on cpu {
    return ordered_tree_seek(slots,LIVE_STRIDE,address_of(key),c_function(private_slot_order));
}

extern "C" void private_slots_insert(address slots,TilePrivateKey key) on cpu {
    let place = live_place(slots,key);
    if (place.entry == address()) {
        let slot = ordered_tree_insert_slot(slots,LIVE_STRIDE,place.parent,place.order);
        unsafe_position<TilePrivateKey>(slot) = key;
    }
}

extern "C" u32 live_register(address slots,usize index) on cpu {
    private_slots_insert(slots,TilePrivateKey(TilePrivateSpace::Register,index));
    return 1;
}

void live_remove(address slots,TilePrivateKey key) on cpu {
    let slot = live_place(slots,key).entry;
    if (slot != address()) { ordered_tree_erase_slot(slots,LIVE_STRIDE,slot); }
}

FactCursor live_cursor(address slots) on cpu { return ordered_tree_cursor(slots,LIVE_STRIDE); }
address live_next(address slots,address cursor) on cpu { return ordered_tree_step(slots,LIVE_STRIDE,cursor,0); }

void live_merge(address slots,address source) on cpu {
    FactCursor cursor = live_cursor(source);
    address key = live_next(source,address_of(cursor));
    while (key != address()) {
        private_slots_insert(slots,unsafe_position<TilePrivateKey>(key));
        key = live_next(source,address_of(cursor));
    }
}

extern "C" void private_slots_clear(address slots) on cpu { fact_tree_clear(slots); }

void live_assign(address slots,address source) on cpu {
    OrderedTree copy=OrderedTree(address(),0u64,0u64,0u64);
    ordered_tree_copy(source,address_of(copy),LIVE_STRIDE);
    private_slots_clear(slots);
    unsafe_position<OrderedTree>(slots)=copy;
}

void live_drain(address slots,address source) on cpu {
    live_merge(slots,source);
    private_slots_clear(source);
}

void live_swap(address slots,address source) on cpu {
    OrderedTree previous = unsafe_position<OrderedTree>(slots);
    unsafe_position<OrderedTree>(slots) = unsafe_position<OrderedTree>(source);
    unsafe_position<OrderedTree>(source) = previous;
}

address live_clone(address slots) on cpu {
    let copy = HeapAlloc(GetProcessHeap(),4,size_of<OrderedTree>());
    unsafe_position<OrderedTree>(copy) = OrderedTree(address(),0u64,0u64,0u64);
    ordered_tree_copy(slots,copy,LIVE_STRIDE);
    return copy;
}

void live_drop(address slots) on cpu {
    private_slots_clear(slots);
    HeapFree(GetProcessHeap(),0,slots);
}

extern "C" void private_slots_write(address slots,address output) on cpu {
    FactCursor cursor = live_cursor(slots);
    address key = live_next(slots,address_of(cursor));
    usize index = 0u64;
    while (key != address()) {
        let slot = unsafe_address(address_bits(output) + index * size_of<TilePrivateKey>());
        unsafe_position<TilePrivateKey>(slot) = unsafe_position<TilePrivateKey>(key);
        index += 1u64;
        key = live_next(slots,address_of(cursor));
    }
}

void private_kill(View value,address live,Host ir) on cpu
    requires nonzero(ir.inspect)  {
    Results values=view_results(value,ir);
    Word reg=next_result(values);
    while(reg.present!=0){
        live_remove(live,TilePrivateKey(TilePrivateSpace::Register,reg.value));
        reg=next_result(values);
    }
}

void private_reads(View value,address live,Host ir) on cpu
    requires nonzero(ir.inspect)   {
    visit_instruction(value,ir,live,c_function(live_register));
    Locals reads=view_locals(value,0,ir);
    Word slot=next_local(reads,ir);
    while(slot.present!=0){
        private_slots_insert(live,TilePrivateKey(TilePrivateSpace::Local,slot.value));
        slot=next_local(reads,ir);
    }
}

struct PrivateBlock { Span code; address live; address breaks; address continues; address exits; };
struct PrivateMerge { address live; address other; u64 test; };
struct PrivateReplace { address live; address other; };
struct PrivateBackedge { address live; address after; u64 test; };
enum PrivateWork:u32 {
    Block(PrivateBlock)=0; Merge(PrivateMerge)=1; Drop(address)=2;
    Backedge(PrivateBackedge)=3; Replace(PrivateReplace)=4;
};
struct PrivateWalk { address items; usize count; usize capacity; };

void push_private(inout PrivateWalk walk,PrivateWork action) on cpu {
    if(walk.count==walk.capacity){
        let heap=GetProcessHeap();
        usize next=walk.capacity==0u64 ? 8u64 : walk.capacity*2u64;
        usize size=next*size_of<PrivateWork>();
        walk.items=walk.capacity==0u64 ? HeapAlloc(heap,4,size) : HeapReAlloc(heap,4,walk.items,size);
        walk.capacity=next;
    }
    let slot=unsafe_address(address_bits(walk.items)+walk.count*size_of<PrivateWork>());
    unsafe_position<PrivateWork>(slot)=action;
    walk.count+=1u64;
}

PrivateWork pop_private(inout PrivateWalk walk) on cpu {
    walk.count-=1u64;
    let slot=unsafe_address(address_bits(walk.items)+walk.count*size_of<PrivateWork>());
    return unsafe_position<PrivateWork>(slot);
}

void private_plain(View value,PrivateBlock block,Host ir) on cpu requires nonzero(ir.inspect) {
    address live=block.live;
    if(value.tag==OP_EXIT_VALUE){live_assign(live,block.exits);}
    else if(value.tag==OP_BREAK_VALUE){live_assign(live,block.breaks);}
    else if(value.tag==OP_CONTINUE_VALUE){live_assign(live,block.continues);}
    else if(value.tag==OP_LOAD_LOCAL){
        live_remove(live,TilePrivateKey(TilePrivateSpace::Register,value.a));
        private_slots_insert(live,TilePrivateKey(TilePrivateSpace::Local,value.b));
    }else if(value.tag==OP_STORE_LOCAL){
        live_remove(live,TilePrivateKey(TilePrivateSpace::Local,value.a));
        live_register(live,value.b);
    }else{
        private_kill(value,live,ir);
        private_reads(value,live,ir);
    }
}

void schedule_private_loop(inout PrivateWalk walk,PrivateBlock parent,Span condition,u64 test,Span body,address need,address empty) on cpu {
    // Pointwise gen/kill transfers close the backedge from an empty header.
    push_private(walk,PrivateWork::Block(PrivateBlock(condition,need,parent.breaks,parent.continues,parent.exits)));
    push_private(walk,PrivateWork::Backedge(PrivateBackedge(need,parent.live,test)));
    push_private(walk,PrivateWork::Block(PrivateBlock(body,need,parent.live,empty,parent.exits)));
}

bool private_compound(u32 tag) on cpu {
    return tag==OP_BRANCH||tag==OP_LOOP_VALUE||tag==OP_SCOPE;
}

void schedule_private(inout PrivateWalk walk,PrivateBlock block,View value,address empty) on cpu {
    if(value.tag==OP_BRANCH){
        address first=live_clone(block.live);
        push_private(walk,PrivateWork::Merge(PrivateMerge(block.live,first,value.a)));
        push_private(walk,PrivateWork::Block(PrivateBlock(value.second,block.live,block.breaks,block.continues,block.exits)));
        push_private(walk,PrivateWork::Block(PrivateBlock(value.first,first,block.breaks,block.continues,block.exits)));
    }else if(value.tag==OP_LOOP_VALUE){
        address need=live_clone(empty);
        push_private(walk,PrivateWork::Replace(PrivateReplace(block.live,need)));
        schedule_private_loop(walk,block,value.first,value.a,value.second,need,empty);
    }else{
        address after=live_clone(block.live);
        push_private(walk,PrivateWork::Drop(after));
        push_private(walk,PrivateWork::Block(PrivateBlock(value.first,block.live,block.breaks,block.continues,after)));
    }
}

void walk_private_block(inout PrivateWalk walk,PrivateBlock block,address empty,Host ir) on cpu requires nonzero(ir.inspect) {
    u64 index=block.code.count;
    while(index!=0u64){
        index-=1u64;
        View value=ir.inspect(Node(private_item_at(block.code,index),N_INSTRUCTION));
        if(private_compound(value.tag)){
            if(index!=0u64){
                Span tail=Span(block.code.data,index,block.code.stride);
                push_private(walk,PrivateWork::Block(PrivateBlock(tail,block.live,block.breaks,block.continues,block.exits)));
            }
            schedule_private(walk,block,value,empty);
            return;
        }
        private_plain(value,block,ir);
    }
}

void walk_private(inout PrivateWalk walk,address empty,Host ir) on cpu requires nonzero(ir.inspect) {
    while(walk.count!=0u64){
        PrivateWork action=pop_private(walk);
        match(action){
            PrivateWork::Block(block){walk_private_block(walk,block,empty,ir);}
            PrivateWork::Merge(join){
                live_merge(join.live,join.other);
                live_drop(join.other);
                live_register(join.live,join.test);
            }
            PrivateWork::Drop(data){live_drop(data);}
            PrivateWork::Backedge(edge){
                live_merge(edge.live,edge.after);
                live_register(edge.live,edge.test);
            }
            PrivateWork::Replace(join){
                live_swap(join.live,join.other);
                live_drop(join.other);
            }
        }
    }
    if(walk.items!=address()){HeapFree(GetProcessHeap(),0,walk.items);}
}

void private_instruction(View value,address live,address breaks,address continues,address exits,address empty,Host ir) on cpu
    requires nonzero(ir.inspect) {
    PrivateBlock block=PrivateBlock(Span(address(),0u64,0u64),live,breaks,continues,exits);
    if(!private_compound(value.tag)){private_plain(value,block,ir);return;}
    PrivateWalk walk=PrivateWalk(address(),0u64,0u64);
    schedule_private(walk,block,value,empty);
    walk_private(walk,empty,ir);
}

void private_before(Span code,address live,address breaks,address continues,address exits,address empty,Host ir) on cpu
    requires nonzero(ir.inspect) {
    PrivateWalk walk=PrivateWalk(address(),0u64,0u64);
    push_private(walk,PrivateWork::Block(PrivateBlock(code,live,breaks,continues,exits)));
    walk_private(walk,empty,ir);
}

extern "C" address private_loop(Span condition,u64 test,Span body,address after,address break_live,address continue_live,address exit_live,
    address empty,Host ir) on cpu requires nonzero(ir.inspect) {
    PrivateBlock parent=PrivateBlock(condition,after,break_live,continue_live,exit_live);
    address need=live_clone(empty);
    PrivateWalk walk=PrivateWalk(address(),0u64,0u64);
    schedule_private_loop(walk,parent,condition,test,body,need,empty);
    walk_private(walk,empty,ir);
    return need;
}

extern "C" void private_range_live(Span code,address live,Host ir) on cpu
    requires nonzero(ir.inspect) 
       {
    OrderedTree zero=OrderedTree(address(),0u64,0u64,0u64);
    let empty=address_of(zero);
    address header = live_clone(live);
    private_before(code,header,live,live,empty,empty,ir);
    live_merge(live,header);
    live_drop(header);
}

extern "C" void private_tile_phases(Span code,Host ir,
    address context, cfn<void,address,u64,u64,address> emit, cfn<void,address,address> save) on cpu
    requires nonzero(ir.inspect) 
      
    requires nonzero(emit) requires nonzero(save) {
    OrderedTree zero=OrderedTree(address(),0u64,0u64,0u64);
    OrderedTree set=zero;
    let live=address_of(set);
    let empty=address_of(zero);
    u64 index = code.count;
    u64 end = code.count;
    while (index != 0u64) {
        index -= 1u64;
        View value = ir.inspect(Node(private_item_at(code,index),N_INSTRUCTION));
        if (tile_phase_step(value.tag)) {
            u64 begin = index + 1u64;
            if (end == code.count) {
                Span tail = Span(private_item_at(code,begin), code.count - begin, code.stride);
                private_before(tail,live,empty,empty,empty,empty,ir);
            }
            emit(context,begin,end,live);
            // The step produces its own results after saving the other live slots.
            private_kill(value,live,ir);
            save(context,live);
            private_reads(value,live,ir);
            end = index;
        } else if (end != code.count) {
            private_instruction(value,live,empty,empty,empty,empty,ir);
        }
    }
    if (end != code.count) {
        emit(context,0u64,end,live);
    }
    private_slots_clear(live);
}

bool live_has(address slots,TilePrivateSpace space,usize index) on cpu {
    return live_place(slots,TilePrivateKey(space,index)).entry != address();
}
