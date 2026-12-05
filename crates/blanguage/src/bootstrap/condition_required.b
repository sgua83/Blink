module bootstrap.condition_required;
import bootstrap.condition_required_facts;
import bootstrap.condition_index;
import bootstrap.numeric_bounds;
import bootstrap.ordered_tree;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct RequiredQuery { RequiredWork work; RequiredRecords records; };

RequiredWork required_work(address query) on cpu {
    return unsafe_position<RequiredQuery>(query).work;
}

NodeFields required_node(ConditionNodes nodes,usize index) on compute {
    return unsafe_position<NodeFields>(unsafe_address(address_bits(nodes.fields)+index*size_of<NodeFields>()));
}

address required_slot(address slots,usize index) on compute {
    return unsafe_address(address_bits(slots)+index*size_of<RequiredSlot>());
}

address required_pending(address pending,usize index) on compute {
    return unsafe_address(address_bits(pending)+index*size_of<usize>());
}

extern "C" address required_create(ConditionNodes nodes) on cpu {
    usize slots_size=nodes.count*size_of<RequiredSlot>();
    usize records_size=(nodes.count+1u64)*size_of<RequiredRecord>();
    // The reachable prefix and the deepest pending continuation each fit once.
    usize pending_size=2u64*nodes.count*size_of<usize>();
    address query=HeapAlloc(GetProcessHeap(),8,size_of<RequiredQuery>()+slots_size+records_size+pending_size);
    if(query==address()){abort();}
    address slots=unsafe_address(address_bits(query)+size_of<RequiredQuery>());
    address first=unsafe_address(address_bits(slots)+slots_size);
    address pending=unsafe_address(address_bits(first)+records_size);
    address records=address_of(unsafe_position<RequiredQuery>(query).records);
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    unsafe_position<RequiredRecords>(records)=RequiredRecords(first,first,address(),RequiredValue(address(),address()),
        PreparedConflicts(empty,empty,empty));
    unsafe_position<RequiredQuery>(query).work=RequiredWork(nodes,slots,pending,0u64,0u64,records);
    return query;
}

extern "C" void required_drop(address query) on cpu {
    clear_required_records(address_of(unsafe_position<RequiredQuery>(query).records));
    HeapFree(GetProcessHeap(),0,query);
}

usize register_user(RequiredWork work,usize length,usize id) on cpu {
    address slot=required_slot(work.slots,id);
    usize users=unsafe_position<RequiredSlot>(slot).users;
    unsafe_position<RequiredSlot>(slot).users=users+1u64;
    if(users!=0u64){return length;}
    unsafe_position<usize>(required_pending(work.pending,length))=id;
    return length+1u64;
}

extern "C" void required_prepare(address query,usize root) on cpu {
    let work=required_work(query);
    usize index=0u64;
    while(index<work.prepared){
        let id=unsafe_position<usize>(required_pending(work.pending,index));
        unsafe_position<RequiredSlot>(required_slot(work.slots,id)).users=0u64;
        index+=1u64;
    }
    usize tail=register_user(work,0u64,root);
    index=0u64;
    while(index<tail){
        let id=unsafe_position<usize>(required_pending(work.pending,index));
        let node=required_node(work.nodes,id);
        if(node.kind==NodeKind::Both||node.kind==NodeKind::Either){
            tail=register_user(work,tail,node.first);
            tail=register_user(work,tail,node.second);
        }
        index+=1u64;
    }
    unsafe_position<RequiredQuery>(query).work.prepared=tail;
    unsafe_position<RequiredQuery>(query).work.root=root;
}

RequiredWork required_start(address query) on cpu {
    let work=required_work(query);
    usize index=0u64;
    while(index<work.prepared){
        let id=unsafe_position<usize>(required_pending(work.pending,index));
        let slot=required_slot(work.slots,id);
        unsafe_position<RequiredSlot>(slot).remaining=unsafe_position<RequiredSlot>(slot).users;
        unsafe_position<RequiredSlot>(slot).state=RequiredState::Pending;
        unsafe_position<RequiredSlot>(slot).additions=RequiredState::Pending;
        index+=1u64;
    }
    return work;
}
