module bootstrap.condition_required;
import blink.windows.native_rows;
import bootstrap.condition_required_facts;
import bootstrap.condition_index;
import bootstrap.numeric_bounds;
import bootstrap.output_bindings;

struct RequiredQuery {
    RequiredWork work;
    RequiredRecords records;
    EqualityMemberBuffer members;
    PreparedConflicts closure_conflicts;
    u32 members_valid;
    u32 relations_dirty;
    u32 conflicts_valid;
};

RequiredWork required_work(address query) on cpu {
    return unsafe_position<RequiredQuery>(query).work;
}

void required_begin_closure(address query) on cpu {
    unsafe_position<RequiredQuery>(query).members_valid=0;
    unsafe_position<RequiredQuery>(query).relations_dirty=1;
    unsafe_position<RequiredQuery>(query).conflicts_valid=0;
}

EqualityMembers required_sync_members(address query,address roots) on cpu {
    if(unsafe_position<RequiredQuery>(query).members_valid!=0){
        let buf=unsafe_position<RequiredQuery>(query).members;
        return EqualityMembers(buf.records,buf.count);
    }
    let members=fill_equality_members(roots,address_of(unsafe_position<RequiredQuery>(query).members));
    unsafe_position<RequiredQuery>(query).members_valid=1;
    return members;
}

address required_closure_conflicts(address query) on cpu {
    return address_of(unsafe_position<RequiredQuery>(query).closure_conflicts);
}

u32 required_relations_dirty(address query) on cpu {
    return unsafe_position<RequiredQuery>(query).relations_dirty;
}

u32 required_conflicts_valid(address query) on cpu {
    return unsafe_position<RequiredQuery>(query).conflicts_valid;
}

void required_apply_closure_state(address query,u32 roots_changed,u32 relations_dirty,u32 conflicts_valid) on cpu {
    if(roots_changed!=0){unsafe_position<RequiredQuery>(query).members_valid=0;}
    unsafe_position<RequiredQuery>(query).relations_dirty=relations_dirty;
    unsafe_position<RequiredQuery>(query).conflicts_valid=conflicts_valid;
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
    address query=alloc_zeroed(size_of<RequiredQuery>()+slots_size+records_size+pending_size);
    address slots=unsafe_address(address_bits(query)+size_of<RequiredQuery>());
    address first=unsafe_address(address_bits(slots)+slots_size);
    address pending=unsafe_address(address_bits(first)+records_size);
    address records=address_of(unsafe_position<RequiredQuery>(query).records);
    unsafe_position<RequiredRecords>(records).first=first;
    unsafe_position<RequiredRecords>(records).next=first;
    unsafe_position<RequiredQuery>(query).work=RequiredWork(nodes,slots,pending,0u64,0u64,records);
    return query;
}

extern "C" void required_drop(address query) on cpu {
    clear_required_records(address_of(unsafe_position<RequiredQuery>(query).records));
    release_prepared_conflicts(address_of(unsafe_position<RequiredQuery>(query).closure_conflicts));
    release_equality_members(unsafe_position<RequiredQuery>(query).members.records);
    free_bytes(query);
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
