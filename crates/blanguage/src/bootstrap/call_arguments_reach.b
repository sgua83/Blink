module bootstrap.call_arguments_reach;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.proof_origins;
import blink.windows.native_rows;

struct BorrowTrees {
    OrderedTree sources;
    OrderedTree inputs;
    OrderedTree calls;
    OrderedTree reads;
};
struct BorrowEdgeLayout {
    usize stride;
    usize condition;
};
struct BorrowTreesLayout {
    BorrowEdgeLayout sources;
    BorrowEdgeLayout inputs;
    BorrowEdgeLayout calls;
    BorrowEdgeLayout reads;
};
enum BorrowReachWorkKind:u32 { Group=0; Children=1; LeavePath=2; };
struct BorrowReachWork {
    BorrowReachWorkKind kind;
    BorrowInquiry inquiry;
    BorrowEdgeGroup group;
    FactCursor cursor;
    usize index;
    usize limit;
    u32 sources;
};
struct BorrowReachPath { address when; address value; };
struct BorrowReachWalk {
    Rows work;
    Rows paths;
    address root;
    u32 root_ready;
    u32 owned_root;
    address initial;
    u32 default_root;
    usize resolved;
};
struct BorrowReachOps {
    BorrowTreesLayout layout;
    address context;
    cfn<u32,address> query;
    cfn<BorrowReachSource,address> describe;
    cfn<u32,address,address,BorrowReachLeaf> leaf;
};
BorrowTreesLayout borrow_trees_layout(BorrowOutputShape shape) on cpu {
    return BorrowTreesLayout(
        BorrowEdgeLayout(shape.sources.stride, shape.sources.condition),
        BorrowEdgeLayout(shape.inputs.stride, shape.inputs.condition),
        BorrowEdgeLayout(shape.calls.stride, shape.calls.condition),
        BorrowEdgeLayout(shape.reads.stride, shape.reads.condition));
}
BorrowEdgeGroup borrow_tree_group(address borrow, usize slot, BorrowEdgeLayout layout) on cpu {
    return BorrowEdgeGroup(
        unsafe_address(address_bits(borrow) + slot * size_of<OrderedTree>()),
        layout.stride, layout.condition);
}
address borrow_reach_slot(Rows buffer,usize index,usize stride) on cpu {
    return unsafe_address(address_bits(buffer.data)+index*stride);
}
address append_borrow_reach_slot(inout Rows buffer,usize stride) on cpu requires nonzero(stride) {
    if(!reserve_one(buffer,stride)){abort_memory();}
    let slot=borrow_reach_slot(buffer,buffer.count,stride);
    buffer.count+=1u64;
    return slot;
}
void push_borrow_reach_work(inout BorrowReachWalk walk,BorrowReachWork value) on cpu {
    let slot=append_borrow_reach_slot(walk.work,size_of<BorrowReachWork>());
    unsafe_position<BorrowReachWork>(slot)=value;
}
BorrowReachWork plain_borrow_reach_work(BorrowReachWorkKind kind,BorrowInquiry inquiry) on cpu {
    return BorrowReachWork(kind,inquiry,BorrowEdgeGroup(address(),0u64,0u64),FactCursor(0u64,0u64),0u64,0u64,0);
}
void push_borrow_reach_path(inout BorrowReachWalk walk,address when) on cpu {
    let slot=append_borrow_reach_slot(walk.paths,size_of<BorrowReachPath>());
    unsafe_position<BorrowReachPath>(slot)=BorrowReachPath(when,address());
}
void pop_borrow_reach_path(inout BorrowReachWalk walk) on cpu {
    walk.paths.count-=1u64;
    if(walk.resolved>walk.paths.count){
        walk.resolved=walk.paths.count;
        let slot=borrow_reach_slot(walk.paths,walk.paths.count,size_of<BorrowReachPath>());
        clause_release(unsafe_position<BorrowReachPath>(slot).value);
    }
}
address resolve_borrow_reach_path(inout BorrowReachWalk walk,cfn<u32,address> query) on cpu
    requires nonzero(query) {
    if(walk.root_ready==0){
        if(walk.initial!=address()){
            walk.root=unsafe_position<address>(walk.initial);
        }else if(walk.default_root!=0){
            OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
            walk.root=clause_facts(address_of(empty));
            walk.owned_root=1;
        }
        walk.root_ready=1;
    }
    address value=walk.root;
    if(walk.resolved!=0u64){
        let previous=borrow_reach_slot(walk.paths,walk.resolved-1u64,size_of<BorrowReachPath>());
        value=unsafe_position<BorrowReachPath>(previous).value;
    }
    while(walk.resolved<walk.paths.count){
        let slot=borrow_reach_slot(walk.paths,walk.resolved,size_of<BorrowReachPath>());
        if(value!=address()){
            value=combine_clause_both(value,unsafe_position<BorrowReachPath>(slot).when);
            if(clause_possible(address_of(value),query)==0){clause_release(value);value=address();}
        }
        unsafe_position<BorrowReachPath>(slot).value=value;
        walk.resolved+=1u64;
    }
    return value;
}
void queue_borrow_reach_group(inout BorrowReachWalk walk,BorrowEdgeGroup group,BorrowInquiry inquiry,u32 sources) on cpu {
    if(unsafe_position<OrderedTree>(group.tree).count==0u64){return;}
    let cursor=ordered_tree_cursor(group.tree,group.stride);
    push_borrow_reach_work(walk,BorrowReachWork(BorrowReachWorkKind::Group,inquiry,group,cursor,0u64,0u64,sources));
}
bool queue_borrow_reach_groups(inout BorrowReachWalk walk,address borrow,BorrowTreesLayout layout,BorrowInquiry inquiry) on cpu {
    let step=size_of<OrderedTree>();
    if(inquiry==BorrowInquiry::Pending){
        if(unsafe_position<OrderedTree>(unsafe_address(address_bits(borrow)+step)).count!=0u64||
            unsafe_position<OrderedTree>(unsafe_address(address_bits(borrow)+step*2u64)).count!=0u64||
            unsafe_position<OrderedTree>(unsafe_address(address_bits(borrow)+step*3u64)).count!=0u64){return true;}
    }
    queue_borrow_reach_group(walk,BorrowEdgeGroup(borrow,layout.sources.stride,layout.sources.condition),inquiry,1);
    if(inquiry==BorrowInquiry::PendingInPath){
        queue_borrow_reach_group(walk,borrow_tree_group(borrow,3u64,layout.reads),inquiry,0);
        queue_borrow_reach_group(walk,borrow_tree_group(borrow,2u64,layout.calls),inquiry,0);
        queue_borrow_reach_group(walk,borrow_tree_group(borrow,1u64,layout.inputs),inquiry,0);
    }
    return false;
}
bool inspect_borrow_reach_source(
    inout BorrowReachWalk walk,address source,BorrowInquiry inquiry,BorrowReachOps ops
) on cpu
    requires nonzero(ops.query) requires nonzero(ops.describe) requires nonzero(ops.leaf) {
    let shape=ops.describe(source);
    address next_borrow=address();
    bool check_path=false;
    if(inquiry==BorrowInquiry::RelationReference){
        if(shape.kind==BorrowReachSourceKind::Relation){
            return ops.leaf(ops.context,source,BorrowReachLeaf::RelationReference)!=0;
        }
        if(shape.kind==BorrowReachSourceKind::Child||
            ((shape.kind==BorrowReachSourceKind::Position||shape.kind==BorrowReachSourceKind::Contents)&&
             shape.root!=BorrowReachRoot::Other)){
            next_borrow=shape.child;
        }
    }else if(shape.kind==BorrowReachSourceKind::Unresolved){
        check_path=inquiry==BorrowInquiry::Unresolved;
    }else if(shape.kind==BorrowReachSourceKind::Relation){
        if(inquiry==BorrowInquiry::Pending){return ops.leaf(ops.context,source,BorrowReachLeaf::RelationPending)!=0;}
        if(inquiry==BorrowInquiry::Content){return ops.leaf(ops.context,source,BorrowReachLeaf::RelationContent)!=0;}
        let leaf=inquiry==BorrowInquiry::Local?BorrowReachLeaf::RelationLocal:BorrowReachLeaf::RelationUnresolved;
        check_path=ops.leaf(ops.context,source,leaf)!=0;
    }else if(shape.kind==BorrowReachSourceKind::Contents){
        if(inquiry==BorrowInquiry::Pending){return ops.leaf(ops.context,source,BorrowReachLeaf::OriginPending)!=0;}
        if(inquiry==BorrowInquiry::Content){return true;}
        if(inquiry==BorrowInquiry::Unresolved){
            check_path=ops.leaf(ops.context,source,BorrowReachLeaf::OriginLocal)!=0||
                ops.leaf(ops.context,source,BorrowReachLeaf::OriginUnresolved)!=0;
        }
    }else if(shape.kind==BorrowReachSourceKind::Position){
        if(inquiry==BorrowInquiry::Pending){return ops.leaf(ops.context,source,BorrowReachLeaf::OriginPending)!=0;}
        if(inquiry==BorrowInquiry::Content){return ops.leaf(ops.context,source,BorrowReachLeaf::OriginContent)!=0;}
        if(shape.root==BorrowReachRoot::Dataset||shape.root==BorrowReachRoot::Derived||
            (inquiry==BorrowInquiry::Unresolved&&shape.root==BorrowReachRoot::Resource)){
            next_borrow=shape.child;
        }else if(inquiry==BorrowInquiry::Local){
            check_path=ops.leaf(ops.context,source,BorrowReachLeaf::OriginLocal)!=0;
        }
    }else if(shape.kind==BorrowReachSourceKind::Task){
        if(shape.outputs!=0u64){
            BorrowReachWork children=plain_borrow_reach_work(BorrowReachWorkKind::Children,inquiry);
            children.group.tree=shape.output_items;
            children.limit=shape.outputs;
            push_borrow_reach_work(walk,children);
        }
        if(queue_borrow_reach_groups(walk,shape.initialized,ops.layout,inquiry)){return true;}
        next_borrow=shape.child;
    }else if(shape.kind==BorrowReachSourceKind::TaskOutput){
        if(inquiry==BorrowInquiry::Pending&&shape.returned==0){return true;}
        next_borrow=shape.child;
    }else if(shape.kind==BorrowReachSourceKind::Child){
        next_borrow=shape.child;
    }
    if(next_borrow!=address()){
        return queue_borrow_reach_groups(walk,next_borrow,ops.layout,inquiry);
    }
    if(check_path){
        return resolve_borrow_reach_path(walk,ops.query)!=address();
    }
    return false;
}
bool run_borrow_reach_walk(inout BorrowReachWalk walk,BorrowReachOps ops) on cpu
    requires nonzero(ops.query) requires nonzero(ops.describe) requires nonzero(ops.leaf) {
    while(walk.work.count!=0u64){
        walk.work.count-=1u64;
        let slot=borrow_reach_slot(walk.work,walk.work.count,size_of<BorrowReachWork>());
        BorrowReachWork pending=unsafe_position<BorrowReachWork>(slot);
        if(pending.kind==BorrowReachWorkKind::LeavePath){
            pop_borrow_reach_path(walk);
            continue;
        }
        if(pending.kind==BorrowReachWorkKind::Children){
            let target=unsafe_address(address_bits(pending.group.tree)+pending.index*size_of<BorrowTrees>());
            pending.index+=1u64;
            if(pending.index<pending.limit){push_borrow_reach_work(walk,pending);}
            if(queue_borrow_reach_groups(walk,target,ops.layout,pending.inquiry)){return true;}
            continue;
        }

        let edge=ordered_tree_step(pending.group.tree,pending.group.stride,address_of(pending.cursor),0);
        if(edge==address()){continue;}
        push_borrow_reach_work(walk,pending);
        BorrowInquiry next_inquiry=pending.inquiry;
        if(pending.inquiry!=BorrowInquiry::Pending&&pending.inquiry!=BorrowInquiry::Content&&
            pending.inquiry!=BorrowInquiry::RelationReference){
            let when=unsafe_position<address>(borrow_edge_condition(pending.group,edge));
            push_borrow_reach_path(walk,when);
            if(pending.inquiry==BorrowInquiry::PendingInPath){
                let found=resolve_borrow_reach_path(walk,ops.query)!=address();
                pop_borrow_reach_path(walk);
                if(!found){continue;}
                if(pending.sources==0){return true;}
                next_inquiry=BorrowInquiry::Pending;
            }else{
                push_borrow_reach_work(walk,plain_borrow_reach_work(BorrowReachWorkKind::LeavePath,pending.inquiry));
            }
        }
        if(inspect_borrow_reach_source(walk,edge,next_inquiry,ops)){return true;}
    }
    return false;
}
bool active_borrow_reach_group(BorrowEdgeGroup group,cfn<u32,address> query) on cpu requires nonzero(query) {
    FactCursor cursor=ordered_tree_cursor(group.tree,group.stride);
    while(true){
        let edge=ordered_tree_step(group.tree,group.stride,address_of(cursor),0);
        if(edge==address()){return false;}
        if(clause_possible(borrow_edge_condition(group,edge),query)!=0){return true;}
    }
}
void release_borrow_reach_walk(inout BorrowReachWalk walk) on cpu {
    while(walk.paths.count!=0u64){pop_borrow_reach_path(walk);}
    if(walk.owned_root!=0&&walk.root!=address()){clause_release(walk.root);}
    free_bytes(walk.paths.data);
    free_bytes(walk.work.data);
}
bool run_reach_query(
    address borrow, address source, BorrowInquiry inquiry,
    address initial, u32 default_root, BorrowReachOps ops
) on cpu
    requires nonzero(ops.query) requires nonzero(ops.describe) requires nonzero(ops.leaf) {
    BorrowReachWalk walk=BorrowReachWalk(empty_rows(),empty_rows(),address(),0,0,initial,default_root,0u64);
    let hit=source!=address()
        ? inspect_borrow_reach_source(walk,source,inquiry,ops)
        : queue_borrow_reach_groups(walk,borrow,ops.layout,inquiry);
    let found=hit||run_borrow_reach_walk(walk,ops);
    release_borrow_reach_walk(walk);
    return found;
}
u32 impl_query_borrow_reach(
    BorrowOutputShape shape, address source, BorrowInquiry inquiry,
    address initial, u32 default_root, address context,
    cfn<u32,address> query,
    cfn<BorrowReachSource,address> describe,
    cfn<u32,address,address,BorrowReachLeaf> leaf) on cpu
    requires nonzero(query) requires nonzero(describe) requires nonzero(leaf) {
    if(source==address()&&inquiry==BorrowInquiry::Active){
        return active_borrow_reach_group(shape.sources,query)||
            active_borrow_reach_group(shape.inputs,query)||
            active_borrow_reach_group(shape.calls,query)||
            active_borrow_reach_group(shape.reads,query)?1:0;
    }
    let ops=BorrowReachOps(borrow_trees_layout(shape),context,query,describe,leaf);
    if(source!=address()&&inquiry==BorrowInquiry::RelationReference){
        u32 pass=0;
        while(pass<2){
            let sub=pass==0?BorrowInquiry::RelationReference:BorrowInquiry::Local;
            if(run_reach_query(address(),source,sub,address(),1,ops)){
                return pass==0?u32(BorrowVisibility::Carried):u32(BorrowVisibility::Local);
            }
            pass+=1;
        }
        return u32(BorrowVisibility::Public);
    }
    return run_reach_query(shape.sources.tree,source,inquiry,initial,default_root,ops)?1:0;
}
