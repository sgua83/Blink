module bootstrap.ownership_payload;
import blink.windows.native_rows;

u64 index_at_value(Indices items, u64 at) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(items.values) + at * size_of<u64>()));
}

PayloadState read_state(address value, Host host) on cpu requires nonzero(host.state) {
    if (address_bits(host.state_context) == 0u64) { return unsafe_position<PayloadState>(value); }
    return host.state(host.state_context, value);
}

extern "C" Item returned_item(address value) on cpu {
    if(address_bits(value)==0u64){return Item(address(),0);}
    u32 tag=unsafe_position<u32>(value);
    if(tag==0){return Item(address(),1);}
    // Dataset operations borrow the original Box slot. Other payloads borrow the pointee.
    let slot=address_of(unsafe_position<ContractReturned>(value).payload);
    if(tag==2){return Item(slot,3);}
    return Item(unsafe_position<address>(slot),tag+1);
}

extern "C" void visit_values(Item item,address context,cfn<void,address,address> visit,Host host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.value) requires nonzero(host.child)
 requires nonzero(host.data_length) requires nonzero(visit) {
 if(item.kind==2){visit(item.node,context);}
 else if(item.kind==3){visit(host.data_length(item.node),context);}
 else if(item.kind==4){
  visit(host.value(item.node),context);
  u64 count=host.inspect(item.node).count;u64 at=0u64;
  while(at<count){visit_values(returned_item(host.child(item.node,at)),context,visit,host);at+=1u64;}
 }
}
// Info flags: variants=1, own-presence=2. Item tags: absent=0, Unit=1,
// ordinary Value=2, Dataset=3, OwnedValuePayload=4. All storage is original.
struct JoinStack { address data; u64 count; u64 capacity; };

void push_join_pair(inout JoinStack stack, PayloadPair pair) on cpu {
    if (stack.count >= stack.capacity) {
        u64 next = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = realloc_bytes(stack.data, next * size_of<PayloadPair>());
        stack.capacity = next;
    }
    unsafe_position<PayloadPair>(unsafe_address(address_bits(stack.data) + stack.count * size_of<PayloadPair>())) = pair;
    stack.count += 1u64;
}

void join_value(address left,address right,JoinStorage stored,address choice,Host host) on cpu
    requires nonzero(host.proof_join_stored) requires nonzero(host.proof_join_common)
    requires nonzero(host.uniform) requires nonzero(host.set_uniform)
    requires nonzero(host.constant_equal) requires nonzero(host.clear_constant) {
    if(stored!=JoinStorage::Current){host.proof_join_stored(left,right,choice);}else{host.proof_join_common(left,right,choice);}
    host.set_uniform(left,host.uniform(left)&host.uniform(right));
    if(host.constant_equal(left,right)==0){host.clear_constant(left);}
}
void dataset_presence(address left,address right,address presence,u32 take_right,address choice,
    DataPresenceHost host,bootstrap.ownership_presence::Host presence_host) on cpu
    requires nonzero(host.ownership_slot)
    requires nonzero(host.ownership_either)
    requires nonzero(host.initialization) requires nonzero(host.residency) {
    address left_own=host.ownership_slot(left);
    address right_own=host.ownership_slot(right);
    u32 first=unsafe_position<u32>(left_own)==0 ? 1 : 0;
    u32 second=0;
    if(first==0){second=unsafe_position<u32>(right_own)==0 ? 1 : 0;}
    host.ownership_either(take_right!=0 ? right_own : left_own,left_own,right_own,presence,1,presence_host);
    if(first!=0){
        host.initialization(left,right,DataInitial::Right,presence,take_right);
        host.residency(left,right,DataJoin::Right,address(),take_right);
    }else if(second!=0){
        host.initialization(left,right,DataInitial::Left,presence,take_right);
        host.residency(left,right,DataJoin::Left,address(),take_right);
    }else{
        host.initialization(left,right,DataInitial::Selected,presence,take_right);
        if(address_bits(choice)!=0u64){host.residency(left,right,DataJoin::Selected,choice,take_right);}
    }
}
extern "C" void join_returned(Item left,Item right,JoinStorage stored,address choice,address presence,
    u32 merge_metadata,ReturnedHost host,bootstrap.ownership_presence::Host presence_host) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.values.value)
    requires nonzero(host.values.ownership) requires nonzero(host.values.child)
    requires nonzero(host.values.proof_join_stored) requires nonzero(host.values.proof_join_common)
    requires nonzero(host.values.uniform) requires nonzero(host.values.set_uniform)
    requires nonzero(host.values.constant_equal) requires nonzero(host.values.clear_constant)
    requires nonzero(host.values.move_child)
    requires nonzero(host.values.data_root) requires nonzero(host.values.data_length) requires nonzero(host.values.data_ownership)
    requires nonzero(host.data.ownership_slot)
    requires nonzero(host.data.ownership_either)
    requires nonzero(host.data.initialization) requires nonzero(host.data.residency)
    requires nonzero(host.save) requires nonzero(host.restore) requires nonzero(host.maximum)
    requires nonzero(host.elements) requires nonzero(host.prefixes)
    requires nonzero(presence_host.drop_payload) requires nonzero(presence_host.clone_input) {
    JoinStack stack = JoinStack(address(), 0u64, 0u64);
    Item cur_left = left;
    Item cur_right = right;
    while (true) {
        if (cur_left.kind == 4) {
            if(merge_metadata!=0){
                address a=host.values.ownership(cur_left.node);address b=host.values.ownership(cur_right.node);
                if(address_bits(presence)!=0u64){host.data.ownership_either(a,a,b,presence,1,presence_host);}
                else if(same_ownership(a,b,presence_host.layout)==0){
                    write_ownership_constant(a,0,presence_host.layout,presence_host.drop_payload);
                }
            }
            join_value(host.values.value(cur_left.node),host.values.value(cur_right.node),stored,choice,host.values);
            u64 count=host.values.inspect(cur_left.node).count;u64 other=host.values.inspect(cur_right.node).count;
            if(other<count){count=other;}
            u64 rem=count;
            while(rem>0u64){
                rem-=1u64;
                Item source=returned_item(host.values.child(cur_right.node,rem));
                if(source.kind!=0){
                    Item target=returned_item(host.values.child(cur_left.node,rem));
                    if(target.kind==0){host.values.move_child(cur_left.node,cur_right.node,rem);}
                    else{push_join_pair(stack,PayloadPair(target,source));}
                }
            }
        } else if (cur_left.kind == 2) {
            address value=cur_right.node;
            if(cur_right.kind==3){value=host.values.data_length(cur_right.node);}
            join_value(cur_left.node,value,stored,choice,host.values);
        } else if (cur_left.kind != 1) {
            if(address_bits(choice)!=0u64){host.save(host.context,cur_left.node,cur_right.node);}
            if(merge_metadata!=0){
                if(address_bits(presence)!=0u64){dataset_presence(cur_left.node,cur_right.node,presence,0,choice,host.data,presence_host);}
                else{
                    address first=host.values.data_ownership(cur_left.node);address second=host.values.data_ownership(cur_right.node);
                    if(same_ownership(first,second,presence_host.layout)==0){
                        write_ownership_constant(first,0,presence_host.layout,presence_host.drop_payload);
                    }
                    host.data.residency(cur_left.node,cur_right.node,address_bits(choice)!=0u64?DataJoin::Selected:DataJoin::Common,choice,0);
                }
            }
            address first=host.values.data_root(cur_left.node);address second=host.values.data_root(cur_right.node);
            if(stored!=JoinStorage::Current){host.values.proof_join_stored(first,second,address());}
            else{host.values.proof_join_common(first,second,address());}
            if(address_bits(choice)!=0u64){host.restore(host.context,cur_left.node,choice);}
            DataJoin elements=DataJoin::Common;
            if(host.maximum(cur_left.node)==0){elements=DataJoin::Right;}
            else if(host.maximum(cur_right.node)==0){elements=DataJoin::Left;}
            else if(address_bits(choice)!=0u64){elements=DataJoin::Selected;}
            host.elements(cur_left.node,cur_right.node,elements,choice,presence,stored);
            host.prefixes(cur_left.node,cur_right.node,choice);
            join_value(host.values.data_length(cur_left.node),host.values.data_length(cur_right.node),stored,choice,host.values);
        }
        if (stack.count == 0u64) { break; }
        stack.count -= 1u64;
        PayloadPair next = unsafe_position<PayloadPair>(unsafe_address(address_bits(stack.data) + stack.count * size_of<PayloadPair>()));
        cur_left = next.left;
        cur_right = next.right;
    }
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
}

bool usable(PayloadState state) on cpu {
    return state==PayloadState::Owned || state==PayloadState::Borrowed;
}

u32 available_children(address value,Info shape,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.field)
    requires nonzero(host.state)
    requires nonzero(host.data_ownership) {
    u64 i=0u64;
    while(i<shape.count){
        if((shape.flags&1)==0&&host.field(value,i).owns==0){i+=1u64;continue;}
        Item item=returned_item(host.child(value,i));
        if(item.kind==0){if((shape.flags&1)==0){return 0;}}
        else if(item.kind==3){if(!usable(read_state(host.data_ownership(item.node),host))){return 0;}}
        else if(item.kind==4){if(available(item.node,host)==0){return 0;}}
        i+=1u64;
    }
    return 1;
}
extern "C" u32 available(address value,Host host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.ownership) requires nonzero(host.child)
    requires nonzero(host.field) requires nonzero(host.state) requires nonzero(host.data_ownership) {
    if(!usable(read_state(host.ownership(value),host))){return 0;}
    return available_children(value,host.inspect(value),host);
}
extern "C" u32 all_available(address value,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.field)
    requires nonzero(host.state)
    requires nonzero(host.data_ownership) {
    if(read_state(host.ownership(value),host)!=PayloadState::Owned){return 0;}
    return available_children(value,host.inspect(value),host);
}
void borrow_value(address value,Host host,address layout,cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.view_empty)
    requires nonzero(host.install_source)
    requires nonzero(host.data_root)
    requires nonzero(host.data_ownership)
    requires nonzero(host.data_read)
    requires nonzero(drop_payload) {
    write_ownership_constant(host.ownership(value),2,layout,drop_payload);
    Info shape=host.inspect(value);u64 i=0u64;
    while(i<shape.count){
        Item item=returned_item(host.child(value,i));
        if(item.kind==3){
            write_ownership_constant(host.data_ownership(item.node),2,layout,drop_payload);
            host.data_read(item.node);
            address root=host.data_root(item.node);if(host.view_empty(root)!=0){host.install_source(root);}
        }else if(item.kind==4){borrow_value(item.node,host,layout,drop_payload);}
        i+=1u64;
    }
}
extern "C" void borrow(address value,Host host,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.view_empty)
    requires nonzero(host.install_source)
    requires nonzero(host.data_root)
    requires nonzero(host.data_ownership)
    requires nonzero(host.data_read)
    requires nonzero(presence.drop_payload) {
    borrow_value(value,host,presence.layout,presence.drop_payload);
}
extern "C" u32 incomplete(address value,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.child)
    requires nonzero(host.field)
    requires nonzero(host.state)
    requires nonzero(host.data_ownership) {
    Info shape=host.inspect(value);u64 i=0u64;
    while(i<shape.count){
        if((shape.flags&1)==0&&host.field(value,i).owns==0){i+=1u64;continue;}
        Item item=returned_item(host.child(value,i));
        if(item.kind==0){return 1;}
        if(item.kind==4&&incomplete(item.node,host)!=0){return 1;}
        if(item.kind==3&&read_state(host.data_ownership(item.node),host)==PayloadState::Moved){return 1;}
        i+=1u64;
    }
    return 0;
}
extern "C" InitialWrite initial_write(Item item,u32 shape,Host host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.ownership) requires nonzero(host.child)
    requires nonzero(host.field) requires nonzero(host.state) requires nonzero(host.data_ownership) {
    if(item.kind==3){
        return usable(read_state(host.data_ownership(item.node),host))
            ? InitialWrite::Ready : InitialWrite::Unavailable;
    }
    if(item.kind==4){
        if(!usable(read_state(host.ownership(item.node),host))){return InitialWrite::Unavailable;}
        Info layout=host.inspect(item.node);
        if((layout.flags&1)!=0){
            if(shape!=0&&incomplete(item.node,host)!=0){return InitialWrite::IncompleteShape;}
        }else if(available_children(item.node,layout,host)==0){return InitialWrite::Unavailable;}
    }
    return InitialWrite::Ready;
}
extern "C" u32 initial_root_incomplete(Item item,Host host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.ownership) requires nonzero(host.child)
    requires nonzero(host.field) requires nonzero(host.state) requires nonzero(host.data_ownership) {
    if(item.kind==3){return read_state(host.data_ownership(item.node),host)==PayloadState::Moved ? 1 : 0;}
    if(item.kind==4){
        return (read_state(host.ownership(item.node),host)==PayloadState::Moved || incomplete(item.node,host)!=0) ? 1 : 0;
    }
    return 0;
}
u32 loop_child_kind(Item before,Item after) on cpu {
    return before.kind==after.kind&&(before.kind==3||before.kind==4) ? before.kind : 0;
}
LoopNeed loop_next(address state,LoopCursor original,Host host) on cpu
    requires nonzero(host.child) {
    LoopCursor cursor=original;
    while(cursor.index<cursor.count){
        Item a=returned_item(host.child(cursor.before,cursor.index));Item b=returned_item(host.child(cursor.after,cursor.index));
        cursor.index+=1u64;
        u32 kind=loop_child_kind(a,b);
        if(kind!=0){
            unsafe_position<LoopCursor>(state)=cursor;
            return LoopNeed(kind,0,a.node,b.node);
        }
        if(a.kind==0&&b.kind!=0){return LoopNeed(0,0,unsafe_address(0u64),unsafe_address(0u64));}
    }
    return LoopNeed(0,1,unsafe_address(0u64),unsafe_address(0u64));
}
enum LoopPresence:u32 { Mismatch=0; Inactive=1; Active=2; };
LoopPresence loop_presence(address before,address after,address inputs,address context,address path,
    LoopOwnerHost owner,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(owner.compatible) requires nonzero(owner.active_path) {
    if(owner.compatible(before,after,inputs,path,presence)==0){return LoopPresence::Mismatch;}
    return owner.active_path(after,context,path)==0 ? LoopPresence::Inactive : LoopPresence::Active;
}
extern "C" LoopNeed loop_start(address state,address before,address after,address inputs,address context,
    address path,Host host,LoopOwnerHost owner,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(owner.compatible)
    requires nonzero(owner.active_path) {
    LoopPresence state_presence=loop_presence(host.ownership(before),host.ownership(after),inputs,context,path,owner,presence);
    if(state_presence!=LoopPresence::Active){
        return LoopNeed(0,u32(state_presence==LoopPresence::Inactive),unsafe_address(0u64),unsafe_address(0u64));
    }
    u64 count=host.inspect(before).count;u64 other=host.inspect(after).count;
    if(other<count){count=other;}
    return loop_next(state,LoopCursor(before,after,count,0u64),host);
}
extern "C" LoopNeed loop_step(address state,u32 compatible,Host host) on cpu
    requires nonzero(host.child) {
    if(compatible==0){return LoopNeed(0,0,unsafe_address(0u64),unsafe_address(0u64));}
    return loop_next(state,unsafe_position<LoopCursor>(state),host);
}
extern "C" LoopDatasetNeed loop_dataset_start(address before,address after,address inputs,address context,
    address path,u32 before_modeled,u32 after_modeled,LoopOwnerHost owner,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(owner.compatible) requires nonzero(owner.active_path) {
    LoopPresence state_presence=loop_presence(before,after,inputs,context,path,owner,presence);
    if(state_presence==LoopPresence::Mismatch){return LoopDatasetNeed::Mismatch;}
    if(state_presence==LoopPresence::Inactive){return LoopDatasetNeed::Inactive;}
    return (before_modeled|after_modeled)!=0 ? LoopDatasetNeed::Elements : LoopDatasetNeed::Residency;
}
extern "C" LoopNeed loop_dataset_child(Item before,Item after) on cpu {
    u32 kind=loop_child_kind(before,after);
    return LoopNeed(kind,u32(kind==0),before.node,after.node);
}
void clear_value(address value,u32 keep_view,Host host) on cpu
    requires nonzero(host.set_uniform)
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear) {
    host.clear_constant(value);host.set_uniform(value,0);
    if(keep_view!=0){host.proof_borrow(value);}else{host.proof_clear(value);}
}
void reset_data(address data,Host host) on cpu
    requires nonzero(host.set_uniform)
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear)
    requires nonzero(host.length_constant)
    requires nonzero(host.data_root)
    requires nonzero(host.data_length)
    requires nonzero(host.data_count) {
    host.proof_borrow(host.data_root(data));address length=host.data_length(data);Count count=host.data_count(data);
    if(count.known!=0){host.length_constant(length,count.value);}else{host.proof_clear(length);}
    host.clear_constant(length);host.set_uniform(length,0);
}
extern "C" void invalidate(address value,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.value)
    requires nonzero(host.child)
    requires nonzero(host.set_uniform)
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear)
    requires nonzero(host.length_constant)
    requires nonzero(host.data_root)
    requires nonzero(host.data_length)
    requires nonzero(host.data_count) {
    clear_value(host.value(value),1,host);u64 count=host.inspect(value).count;u64 i=0u64;
    while(i<count){
        Item item=returned_item(host.child(value,i));
        if(item.kind==3){reset_data(item.node,host);}
        else if(item.kind==4){invalidate(item.node,host);}
        else if(item.kind==2){clear_value(item.node,0,host);}
        i+=1u64;
    }
}
bool selected(Indices components,u64 at) on cpu {
    u64 i=0u64;while(i<components.count){if(index_at_value(components,i)==at){return true;}i+=1u64;}return false;
}
bool overlaps(address parent,Field field,Indices components,Host host) on cpu
    requires nonzero(host.component_count)
    requires nonzero(host.component_word)
    requires nonzero(host.component_index) {
    u64 count=host.component_count(field.ty);u64 i=0u64;
    while(i<count){u64 at=host.component_index(parent,field.offset+host.component_word(field.ty,i));if(selected(components,at)){return true;}i+=1u64;}
    return false;
}
Indices projection(address parent,Field field,Indices components,Host host) on cpu
    requires nonzero(host.component_count)
    requires nonzero(host.component_word)
    requires nonzero(host.component_index) {
    u64 count=host.component_count(field.ty);
    address values=address();
    u64 length=0u64;
    u64 i=0u64;
    while(i<count){
        u64 at=host.component_index(parent,field.offset+host.component_word(field.ty,i));
        if(selected(components,at)){
            if(address_bits(values)==0u64){values=alloc_bytes(count*size_of<u64>());}
            unsafe_position<u64>(unsafe_address(address_bits(values)+length*size_of<u64>()))=i;
            length+=1u64;
        }
        i+=1u64;
    }
    return Indices(values,length);
}
extern "C" void invalidate_components(address value,Indices components,address borrowed,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.value)
    requires nonzero(host.child)
    requires nonzero(host.field)
    requires nonzero(host.aggregate_count)
    requires nonzero(host.component_count)
    requires nonzero(host.component_word)
    requires nonzero(host.component_index)
    requires nonzero(host.set_uniform)
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear)
    requires nonzero(host.proof_assign)
    requires nonzero(host.length_constant)
    requires nonzero(host.data_root)
    requires nonzero(host.data_length)
    requires nonzero(host.data_count)
    requires nonzero(host.data_identity) {
    Info shape=host.inspect(value);if((shape.flags&1)!=0){invalidate(value,host);return;}
    address scalar=host.value(value);host.proof_assign(scalar,components);host.clear_constant(scalar);host.set_uniform(scalar,0);
    u64 count=host.aggregate_count(value);u64 i=0u64;
    while(i<count){
        Field field=host.field(value,i);if(field.owns==0){i+=1u64;continue;}
        if(!overlaps(scalar,field,components,host)){i+=1u64;continue;}
        Item item=returned_item(host.child(value,i));if(item.kind==0){i+=1u64;continue;}
        if(item.kind==3){
            if(address_bits(borrowed)==0u64||host.data_identity(item.node,borrowed)==0){reset_data(item.node,host);}
        }else if(item.kind==4){
            if((host.inspect(item.node).flags&1)!=0){invalidate(item.node,host);}
            else{
                Indices into=projection(scalar,field,components,host);
                if(address_bits(into.values)!=0u64){
                    invalidate_components(item.node,into,borrowed,host);
                    free_bytes(into.values);
                }
            }
        }
        i+=1u64;
    }
}
void mark_moved_value(address value,Host host,address layout,cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.data_ownership)
    requires nonzero(host.data_clear_residency)
    requires nonzero(drop_payload) {
    if((host.inspect(value).flags&2)!=0){
        write_ownership_constant(host.ownership(value),0,layout,drop_payload);
        return;
    }
    write_ownership_constant(host.ownership(value),1,layout,drop_payload);
    u64 count=host.inspect(value).count;u64 i=0u64;
    while(i<count){
        Item item=returned_item(host.child(value,i));
        if(item.kind==3){
            write_ownership_constant(host.data_ownership(item.node),0,layout,drop_payload);
            host.data_clear_residency(item.node);
        }else if(item.kind==4){mark_moved_value(item.node,host,layout,drop_payload);}
        i+=1u64;
    }
}
extern "C" void mark_moved(address value,Host host,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.data_ownership)
    requires nonzero(host.data_clear_residency)
    requires nonzero(presence.drop_payload) {
    mark_moved_value(value,host,presence.layout,presence.drop_payload);
}
u32 item_moved(Item item, cfn<address,address> own, cfn<address,address> data_own) on cpu
    requires nonzero(own) requires nonzero(data_own) {
    address slot = item.kind == 3 ? data_own(item.node) : own(item.node);
    return unsafe_position<u32>(slot) == 0 ? 1 : 0;
}

extern "C" address data_at(address value, Indices path, u32 live, DataPathHost host) on cpu
    requires nonzero(host.child)
    requires nonzero(host.ownership)
    requires nonzero(host.data_ownership) {
    address absent = unsafe_address(0u64);
    Item item = Item(value, 4);
    u64 at = 0u64;
    while (at < path.count) {
        if (item.kind != 4 || (live != 0 && item_moved(item, host.ownership, host.data_ownership) != 0)) {
            return absent;
        }
        item = returned_item(host.child(item.node, index_at_value(path, at)));
        at += 1u64;
    }
    if (item.kind != 3 || (live != 0 && item_moved(item, host.ownership, host.data_ownership) != 0)) {
        return absent;
    }
    return item.node;
}

u32 walk(address value,u32 retain_moved,address context,cfn<u32,address,address> visit,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.state)
    requires nonzero(visit) {
    if(retain_moved==0&&read_state(host.ownership(value),host)==PayloadState::Moved){return 0;}
    u64 count=host.inspect(value).count;
    u64 i=0u64;
    while(i<count){
        Item item=returned_item(host.child(value,i));
        u32 stop=0;
        if(item.kind==3){stop=visit(item.node,context);}
        else if(item.kind==4){stop=walk(item.node,retain_moved,context,visit,host);}
        if(stop!=0){return stop;}
        i+=1u64;
    }
    return 0;
}
extern "C" void handles(address value,address context,cfn<u32,address,address> visit,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.state)
    requires nonzero(visit) { walk(value,1,context,visit,host);}
extern "C" u32 resources(Item item,address context,cfn<u32,address,address> visit,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.state)
    requires nonzero(visit) {
    if(item.kind==3){return visit(item.node,context);}
    if(item.kind==4){return walk(item.node,0,context,visit,host);}
    return 0;
}

struct PathStack { address data; u64 count; u64 capacity; };

void push_path_index(inout PathStack stack, u64 index) on cpu {
    if (stack.count >= stack.capacity) {
        u64 next = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = realloc_bytes(stack.data, next * size_of<u64>());
        stack.capacity = next;
    }
    unsafe_position<u64>(unsafe_address(address_bits(stack.data) + stack.count * size_of<u64>())) = index;
    stack.count += 1u64;
}

u32 walk_resource_paths(Item item, u32 live, u32 independent, address context, inout PathStack stack, LivePathHost host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.child)
    requires nonzero(host.ownership)
    requires nonzero(host.data_ownership)
    requires nonzero(host.visit) {
    if(item.kind==3||item.kind==4){
        if(live!=0&&item_moved(item,host.ownership,host.data_ownership)!=0){return 0;}
    }
    if(item.kind==3){
        address path_ptr=stack.count==0u64 ? address_of(stack) : stack.data;
        return host.visit(context,item.node,independent,Indices(path_ptr,stack.count));
    }
    if(item.kind!=4){return 0;}
    Info info=host.inspect(item.node);
    u32 separate=independent!=0&&(info.flags&1)==0 ? 1 : 0;
    u64 index=0u64;
    while(index<info.count){
        Item child=returned_item(host.child(item.node,index));
        if(child.kind==3||child.kind==4){
            push_path_index(stack,index);
            u32 stop=walk_resource_paths(child,live,separate,context,stack,host);
            stack.count-=1u64;
            if(stop!=0){return stop;}
        }
        index+=1u64;
    }
    return 0;
}

extern "C" u32 resource_paths(Item item, u32 live, u32 independent, address context, LivePathHost host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.child)
    requires nonzero(host.ownership)
    requires nonzero(host.data_ownership)
    requires nonzero(host.visit) {
    PathStack stack = PathStack(address(), 0u64, 0u64);
    u32 stop = walk_resource_paths(item, live, independent, context, stack, host);
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
    return stop;
}

address alloc_presence_scratch(address layout) on cpu {
    let width = unsafe_position<PresenceView>(layout).width;
    let slot = alloc_bytes(width);
    unsafe_position<PresenceTag>(slot) = PresenceTag::None;
    return slot;
}

void free_presence_scratch(address slot, address layout, cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    write_truth(slot, 0, layout, drop_payload);
    free_bytes(slot);
}

extern "C" void select_presence(Item target,address inputs,u64 count,SelectionHost host,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.alternative)
    requires nonzero(host.ownership)
    requires nonzero(host.data_ownership)
    requires nonzero(host.ownership_presence)
    requires nonzero(host.ownership_from_presence)
    requires nonzero(host.clone_presence)
    requires nonzero(host.combine)
    requires nonzero(host.reset_residency)
    requires nonzero(host.join_residency)
    requires nonzero(host.push_proof)
    requires nonzero(host.finish_proofs)
    requires nonzero(host.inspect)
    requires nonzero(host.mutable_child)
    requires nonzero(host.select_child)
    requires nonzero(presence.drop_payload) {
    address first=host.alternative(inputs,0u64).owner;
    u32 same=1;
    u32 borrowed=unsafe_position<u32>(first)==2 ? 1 : 0;
    u64 at=1u64;
    while(at<count){
        address owner=host.alternative(inputs,at).owner;
        if(same!=0){same=same_ownership(first,owner,presence.layout);}
        if(unsafe_position<u32>(owner)==2){borrowed=1;}
        at+=1u64;
    }
    address dest=target.kind==3 ? host.data_ownership(target.node) : host.ownership(target.node);
    if(same!=0){
        clone_ownership(dest,first,presence.layout,presence.drop_payload);
    }else if(borrowed!=0){
        write_ownership_constant(dest,0,presence.layout,presence.drop_payload);
    }else{
        let combined=alloc_presence_scratch(presence.layout);
        let term=alloc_presence_scratch(presence.layout);
        let own_p=alloc_presence_scratch(presence.layout);
        at=0u64;
        while(at<count){
            Alternative cand=host.alternative(inputs,at);
            host.ownership_presence(own_p,cand.owner,presence);
            host.clone_presence(term,cand.when,presence);
            host.combine(term,own_p,0,presence);
            host.combine(combined,term,1,presence);
            at+=1u64;
        }
        host.ownership_from_presence(dest,combined,presence);
        free_presence_scratch(own_p,presence.layout,presence.drop_payload);
        free_presence_scratch(term,presence.layout,presence.drop_payload);
        free_presence_scratch(combined,presence.layout,presence.drop_payload);
    }

    if(target.kind==3){host.reset_residency(target);}
    at=0u64;
    while(at<count){
        Alternative candidate=host.alternative(inputs,at);
        host.push_proof(inputs,candidate);
        if(target.kind==3&&unsafe_position<u32>(candidate.owner)!=0){
            host.join_residency(target,candidate);
        }
        at+=1u64;
    }
    host.finish_proofs(target,inputs);
    if(target.kind==4){
        u64 fields=host.inspect(target.node).count;
        at=0u64;
        while(at<fields){
            Item child=returned_item(host.mutable_child(target.node,at));
            if(child.kind==3||child.kind==4){host.select_child(child,inputs,at);}
            at+=1u64;
        }
    }
}

extern "C" PayloadLeaf payload_leaf(address root,address ty,Indices path,address context,PayloadPathHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.field) requires nonzero(host.child)
    requires nonzero(host.enter) {
    PayloadLeaf leaf=PayloadLeaf(ty,address(),0u64,0,1);
    Item item=Item(root,4);
    while(leaf.depth<path.count&&item.kind==4){
        if((host.inspect(leaf.ty).flags&4)!=0
            && host.enter(context,item.node,leaf.ty,leaf.offset,leaf.depth)==0){
            leaf.available=0;
            return leaf;
        }
        let index=index_at_value(path,leaf.depth);
        let field=host.field(leaf.ty,index);
        leaf.depth+=1u64;
        leaf.ty=field.ty;
        leaf.offset+=field.offset;
        if(field.owns==0){leaf.payload=address();return leaf;}
        leaf.payload=host.child(item.node,index);
        item=returned_item(leaf.payload);
    }
    return leaf;
}

extern "C" u32 collect_owned_places(address context,LookupNode node,LookupMode mode,LookupHost host) on cpu
    requires nonzero(host.matches_place)
    requires nonzero(host.capture)
    requires nonzero(host.inspect)
    requires nonzero(host.field)
    requires nonzero(host.visit_child) {
    bool task=mode==LookupMode::TaskWrite;
    if(task&&node.item.kind!=4){return 0;}
    if(address_bits(node.place)!=0u64&&host.matches_place(context,node.place)!=0){
        host.capture(context,node);
        return u32(task);
    }
    if(node.item.kind!=4){return 0;}
    Info shape=host.inspect(node.ty);
    u32 boundaries=task ? 3 : 1;
    if((shape.flags&boundaries)!=0){return 0;}
    u64 i=0u64;
    while(i<shape.count){
        Field field=host.field(node.ty,i);
        if(field.owns!=0&&host.visit_child(context,node,i,field,node.offset+field.offset,mode)!=0){return 1;}
        i+=1u64;
    }
    return 0;
}

extern "C" void find_task_owned_place(address context,usize count,cfn<LookupNode,address,usize> owner,
    LookupHost host) on cpu
    requires nonzero(owner) requires nonzero(host.matches_place) requires nonzero(host.capture)
    requires nonzero(host.inspect) requires nonzero(host.field) requires nonzero(host.visit_child) {
    usize index=0u64;
    while(index<count) {
        if(collect_owned_places(context,owner(context,index),LookupMode::TaskWrite,host)!=0){return;}
        index+=1u64;
    }
}


extern "C" void retain_presence(PayloadPair pair,address presence,u32 take_right,RetainedHost host,
    bootstrap.ownership_presence::Host presence_host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.child)
    requires nonzero(host.ownership_slot)
    requires nonzero(host.dataset)
    requires nonzero(host.data.ownership_slot)
    requires nonzero(host.data.ownership_either)
    requires nonzero(host.data.initialization) requires nonzero(host.data.residency)
    requires nonzero(presence_host.drop_payload) requires nonzero(presence_host.clone_input) {
    if(pair.left.kind!=pair.right.kind){return;}
    if(pair.left.kind==3){
        dataset_presence(pair.left.node,pair.right.node,presence,take_right,address(),host.data,presence_host);
        PayloadPair child=host.dataset(pair);
        retain_presence(child,presence,take_right,host,presence_host);
    }else if(pair.left.kind==4){
        address left_own=host.ownership_slot(pair.left.node);
        address right_own=host.ownership_slot(pair.right.node);
        host.data.ownership_either(take_right!=0 ? right_own : left_own,left_own,right_own,presence,1,presence_host);
        address retained=take_right!=0 ? pair.right.node : pair.left.node;
        u64 count=host.inspect(retained).count;
        u64 i=0u64;
        while(i<count){
            PayloadPair child=PayloadPair(returned_item(host.child(pair.left.node,i)),returned_item(host.child(pair.right.node,i)));
            retain_presence(child,presence,take_right,host,presence_host);
            i+=1u64;
        }
    }
}

extern "C" void join_place_candidates(address context,u64 count,PlaceChoiceHost host) on cpu
    requires nonzero(host.condition)
    requires nonzero(host.merge) {
    u32 have=0;
    u64 at=0u64;
    while(at<count){
        if(host.condition(context,at)!=0){
            host.merge(context,at,have);
            have=1;
        }
        at+=1u64;
    }
}

extern "C" TaskCompletion next_task_completion(address inputs,usize count,usize first,u32 closed,
    cfn<bool,address,usize> task) on cpu requires nonzero(task) {
    if(closed!=0){
        usize index=first;
        while(index<count){
            if(task(inputs,index)){
                return TaskCompletion(index,count==1u64 ? TaskCompletionMode::Direct : TaskCompletionMode::Conditional);
            }
            index+=1u64;
        }
    }
    return TaskCompletion(count,TaskCompletionMode::Complete);
}
