module bootstrap.private_liveness;
import bootstrap.ir_dataflow;
import bootstrap.private_slots;
import codec.ir_dataflow;
import bootstrap.ordered_tree;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address bytes,usize size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

void private_kill(View value,address live,Host ir) on cpu
    requires nonzero(ir.inspect) {
    Results values=view_results(value,ir);
    Word reg=next_result(values);
    while(reg.present!=0){
        live_remove(live,TilePrivateKey(TilePrivateSpace::Register,reg.value));
        reg=next_result(values);
    }
}

void private_reads(View value,address live,Host ir) on cpu
    requires nonzero(ir.inspect) {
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
        View value=ir.inspect(node_at(block.code,index,N_INSTRUCTION));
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
