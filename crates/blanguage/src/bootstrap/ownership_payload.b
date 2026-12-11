module bootstrap.ownership_payload;
import blink.windows.native_rows;

u64 index_at_value(Indices items, u64 at) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(items.values) + at * size_of<u64>()));
}

PayloadState read_state(address value, PayloadHost host) on cpu requires nonzero(host.state) {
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

address owner_value(address owner, PayloadOffsets offsets) on cpu {
    return unsafe_address(address_bits(owner) + offsets.value);
}
address owner_ty(address owner, PayloadOffsets offsets) on cpu {
    return unsafe_address(address_bits(owner) + offsets.value + offsets.value_ty);
}
address owner_ownership(address owner, PayloadOffsets offsets) on cpu {
    return unsafe_address(address_bits(owner) + offsets.ownership);
}
address data_root_at(address data, PayloadOffsets offsets) on cpu {
    return unsafe_address(address_bits(unsafe_position<address>(data)) + offsets.data_root);
}
address data_length_at(address data, PayloadOffsets offsets) on cpu {
    return unsafe_address(address_bits(unsafe_position<address>(data)) + offsets.data_length);
}
address data_ownership_at(address data, PayloadOffsets offsets) on cpu {
    return unsafe_address(address_bits(unsafe_position<address>(data)) + offsets.data_ownership);
}
address data_known_element(address data, PayloadOffsets offsets) on cpu {
    let elem = unsafe_address(address_bits(unsafe_position<address>(data)) + offsets.data_elements);
    if (unsafe_position<u32>(elem) != 1) { return address(); }
    return unsafe_position<ContractReturned>(elem).payload;
}
bool element_modeled(address elem) on cpu {
    let tag = unsafe_position<u32>(elem);
    return tag == 1 || tag == 3 || tag == 4;
}
u32 read_uniform(address value, PayloadOffsets offsets) on cpu {
    return u32(unsafe_position<u8>(unsafe_address(address_bits(value) + offsets.value_uniform)));
}
void write_uniform(address value, u32 uniform, PayloadOffsets offsets) on cpu {
    unsafe_position<u8>(unsafe_address(address_bits(value) + offsets.value_uniform)) = u8(uniform != 0 ? 1 : 0);
}
void set_data_read(address data, PayloadOffsets offsets) on cpu {
    unsafe_position<u32>(unsafe_address(address_bits(unsafe_position<address>(data)) + offsets.data_access)) = 1;
}
u32 component_word_at(PackedValueLayout layout, usize index) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(layout.fields) + index * layout.stride + layout.offset_offset));
}
PackedValueLayout type_components(address ty, TypeHost types) on cpu requires nonzero(types.inspect) {
    return types.inspect(ty).components;
}
bool type_has_variants(address ty, TypeHost types) on cpu requires nonzero(types.inspect) {
    return types.inspect(ty).variants != 0u64;
}
bool type_has_cleanup(address ty, TypeHost types) on cpu requires nonzero(types.inspect) {
    return types.inspect(ty).cleanup != 0;
}
bool type_has_owned_presence(address ty, TypeHost types) on cpu requires nonzero(types.inspect) {
    TypeNode node = types.inspect(ty);
    return node.variants != 0u64 || node.cleanup != 0 || node.task != 0;
}
u64 type_aggregate_count(address ty, TypeHost types) on cpu requires nonzero(types.inspect) {
    TypeNode node = types.inspect(ty);
    return node.array != 0 ? u64(node.count) : node.fields;
}
u64 find_component_index(PackedValueLayout components, u32 word) on cpu {
    u64 at = 0u64;
    while (component_word_at(components, at) != word) { at += 1u64; }
    return at;
}

extern "C" void visit_values(Item item,address context,cfn<void,address,address> visit,PayloadHost host) on cpu
    requires nonzero(host.count) requires nonzero(host.child) requires nonzero(visit) {
    if(item.kind==2){visit(item.node,context);}
    else if(item.kind==3){visit(data_length_at(item.node,host.offsets),context);}
    else if(item.kind==4){
        visit(owner_value(item.node,host.offsets),context);
        u64 count=host.count(item.node);u64 at=0u64;
        while(at<count){visit_values(returned_item(host.child(item.node,at)),context,visit,host);at+=1u64;}
    }
}
// Item tags: absent=0, Unit=1, ordinary Value=2, Dataset=3, OwnedValuePayload=4. All storage is original.
struct PayloadPair { Item left; Item right; };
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

void join_value(address left,address right,JoinStorage stored,address choice,PayloadHost host) on cpu
    requires nonzero(host.proof_join_stored) requires nonzero(host.proof_join_common)
    requires nonzero(host.constant_equal) requires nonzero(host.clear_constant) {
    if(stored!=JoinStorage::Current){host.proof_join_stored(left,right,choice);}else{host.proof_join_common(left,right,choice);}
    write_uniform(left,read_uniform(left,host.offsets)&read_uniform(right,host.offsets),host.offsets);
    if(host.constant_equal(left,right)==0){host.clear_constant(left);}
}
void dataset_presence(address left,address right,address presence,u32 take_right,address choice,
    PayloadOffsets offsets,
    cfn<void,address,address,DataInitial,address,u32> initialization,
    cfn<void,address,address,DataJoin,address,u32> residency,
    bootstrap.ownership_presence::Host presence_host) on cpu
    requires nonzero(initialization) requires nonzero(residency)
    requires nonzero(presence_host.drop_payload) {
    address left_own=data_ownership_at(left,offsets);
    address right_own=data_ownership_at(right,offsets);
    u32 first=unsafe_position<u32>(left_own)==0 ? 1 : 0;
    u32 second=0;
    if(first==0){second=unsafe_position<u32>(right_own)==0 ? 1 : 0;}
    ownership_either(take_right!=0 ? right_own : left_own,left_own,right_own,presence,1,presence_host);
    if(first!=0){
        initialization(left,right,DataInitial::Right,presence,take_right);
        residency(left,right,DataJoin::Right,address(),take_right);
    }else if(second!=0){
        initialization(left,right,DataInitial::Left,presence,take_right);
        residency(left,right,DataJoin::Left,address(),take_right);
    }else{
        initialization(left,right,DataInitial::Selected,presence,take_right);
        if(address_bits(choice)!=0u64){residency(left,right,DataJoin::Selected,choice,take_right);}
    }
}
extern "C" void join_returned(Item left,Item right,JoinStorage stored,address choice,address presence,
    u32 merge_metadata,address context,PayloadHost values,
    cfn<void,address,address,DataInitial,address,u32> initialization,
    cfn<void,address,address,DataJoin,address,u32> residency,
    cfn<void,address,address,address> save,
    cfn<void,address,address,address> restore,
    cfn<u32,address> maximum,
    cfn<void,address,address,DataJoin,address,address,JoinStorage> elements,
    cfn<void,address,address,address> prefixes,
    bootstrap.ownership_presence::Host presence_host) on cpu
    requires nonzero(values.count) requires nonzero(values.child)
    requires nonzero(values.proof_join_stored) requires nonzero(values.proof_join_common)
    requires nonzero(values.constant_equal) requires nonzero(values.clear_constant)
    requires nonzero(values.move_child)
    requires nonzero(initialization) requires nonzero(residency)
    requires nonzero(save) requires nonzero(restore) requires nonzero(maximum)
    requires nonzero(elements) requires nonzero(prefixes)
    requires nonzero(presence_host.drop_payload) {
    JoinStack stack = JoinStack(address(), 0u64, 0u64);
    Item cur_left = left;
    Item cur_right = right;
    while (true) {
        if (cur_left.kind == 4) {
            if(merge_metadata!=0){
                address a=owner_ownership(cur_left.node,values.offsets);address b=owner_ownership(cur_right.node,values.offsets);
                if(address_bits(presence)!=0u64){ownership_either(a,a,b,presence,1,presence_host);}
                else if(same_ownership(a,b,presence_host.layout)==0){
                    write_ownership_constant(a,0,presence_host.layout,presence_host.drop_payload);
                }
            }
            join_value(owner_value(cur_left.node,values.offsets),owner_value(cur_right.node,values.offsets),stored,choice,values);
            u64 count=values.count(cur_left.node);u64 other=values.count(cur_right.node);
            if(other<count){count=other;}
            u64 rem=count;
            while(rem>0u64){
                rem-=1u64;
                Item source=returned_item(values.child(cur_right.node,rem));
                if(source.kind!=0){
                    Item target=returned_item(values.child(cur_left.node,rem));
                    if(target.kind==0){values.move_child(cur_left.node,cur_right.node,rem);}
                    else{push_join_pair(stack,PayloadPair(target,source));}
                }
            }
        } else if (cur_left.kind == 2) {
            address value=cur_right.node;
            if(cur_right.kind==3){value=data_length_at(cur_right.node,values.offsets);}
            join_value(cur_left.node,value,stored,choice,values);
        } else if (cur_left.kind != 1) {
            if(address_bits(choice)!=0u64){save(context,cur_left.node,cur_right.node);}
            if(merge_metadata!=0){
                if(address_bits(presence)!=0u64){dataset_presence(cur_left.node,cur_right.node,presence,0,choice,values.offsets,initialization,residency,presence_host);}
                else{
                    address first=data_ownership_at(cur_left.node,values.offsets);address second=data_ownership_at(cur_right.node,values.offsets);
                    if(same_ownership(first,second,presence_host.layout)==0){
                        write_ownership_constant(first,0,presence_host.layout,presence_host.drop_payload);
                    }
                    residency(cur_left.node,cur_right.node,address_bits(choice)!=0u64?DataJoin::Selected:DataJoin::Common,choice,0);
                }
            }
            address first=data_root_at(cur_left.node,values.offsets);address second=data_root_at(cur_right.node,values.offsets);
            if(stored!=JoinStorage::Current){values.proof_join_stored(first,second,address());}
            else{values.proof_join_common(first,second,address());}
            if(address_bits(choice)!=0u64){restore(context,cur_left.node,choice);}
            DataJoin elem_mode=DataJoin::Common;
            if(maximum(cur_left.node)==0){elem_mode=DataJoin::Right;}
            else if(maximum(cur_right.node)==0){elem_mode=DataJoin::Left;}
            else if(address_bits(choice)!=0u64){elem_mode=DataJoin::Selected;}
            elements(cur_left.node,cur_right.node,elem_mode,choice,presence,stored);
            prefixes(cur_left.node,cur_right.node,choice);
            join_value(data_length_at(cur_left.node,values.offsets),data_length_at(cur_right.node,values.offsets),stored,choice,values);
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

u32 available_children(address value,bool variant,PayloadHost host,FieldHost fields) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(host.state)
    requires nonzero(fields.types.inspect)
    requires nonzero(fields.types.child)
    requires nonzero(fields.part) {
    address ty=owner_ty(value,host.offsets);
    u64 count=host.count(value);
    u64 i=0u64;
    while(i<count){
        if(!variant&&contains(fields.part(ty,i).value,Property::Resources,fields.types)==0){i+=1u64;continue;}
        Item item=returned_item(host.child(value,i));
        if(item.kind==0){if(!variant){return 0;}}
        else if(item.kind==3){if(!usable(read_state(data_ownership_at(item.node,host.offsets),host))){return 0;}}
        else if(item.kind==4){if(available(item.node,host,fields)==0){return 0;}}
        i+=1u64;
    }
    return 1;
}
extern "C" u32 available(address value,PayloadHost host,FieldHost fields) on cpu
    requires nonzero(host.count) requires nonzero(host.child) requires nonzero(host.state)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    if(!usable(read_state(owner_ownership(value,host.offsets),host))){return 0;}
    return available_children(value,fields.types.inspect(owner_ty(value,host.offsets)).variants!=0u64,host,fields);
}
extern "C" u32 all_available(address value,PayloadHost host,FieldHost fields) on cpu
    requires nonzero(host.count) requires nonzero(host.child) requires nonzero(host.state)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    if(read_state(owner_ownership(value,host.offsets),host)!=PayloadState::Owned){return 0;}
    return available_children(value,fields.types.inspect(owner_ty(value,host.offsets)).variants!=0u64,host,fields);
}
void borrow_value(address value,PayloadHost host,address layout,cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(host.view_empty)
    requires nonzero(host.install_source)
    requires nonzero(drop_payload) {
    write_ownership_constant(owner_ownership(value,host.offsets),2,layout,drop_payload);
    u64 count=host.count(value);u64 i=0u64;
    while(i<count){
        Item item=returned_item(host.child(value,i));
        if(item.kind==3){
            write_ownership_constant(data_ownership_at(item.node,host.offsets),2,layout,drop_payload);
            set_data_read(item.node,host.offsets);
            address root=data_root_at(item.node,host.offsets);if(host.view_empty(root)!=0){host.install_source(root);}
        }else if(item.kind==4){borrow_value(item.node,host,layout,drop_payload);}
        i+=1u64;
    }
}
extern "C" void borrow(address value,PayloadHost host,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(host.view_empty)
    requires nonzero(host.install_source)
    requires nonzero(presence.drop_payload) {
    borrow_value(value,host,presence.layout,presence.drop_payload);
}
u32 incomplete(address value,PayloadHost host,FieldHost fields) on cpu
    requires nonzero(host.count) requires nonzero(host.child) requires nonzero(host.state)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    address ty=owner_ty(value,host.offsets);
    bool variant=fields.types.inspect(ty).variants!=0u64;
    u64 count=host.count(value);u64 i=0u64;
    while(i<count){
        if(!variant&&contains(fields.part(ty,i).value,Property::Resources,fields.types)==0){i+=1u64;continue;}
        Item item=returned_item(host.child(value,i));
        if(item.kind==0){return 1;}
        if(item.kind==4&&incomplete(item.node,host,fields)!=0){return 1;}
        if(item.kind==3&&read_state(data_ownership_at(item.node,host.offsets),host)==PayloadState::Moved){return 1;}
        i+=1u64;
    }
    return 0;
}
extern "C" InitialWrite initial_write(Item item,u32 shape,PayloadHost host,FieldHost fields) on cpu
    requires nonzero(host.count) requires nonzero(host.child) requires nonzero(host.state)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    if(item.kind==3){
        return usable(read_state(data_ownership_at(item.node,host.offsets),host))
            ? InitialWrite::Ready : InitialWrite::Unavailable;
    }
    if(item.kind==4){
        if(!usable(read_state(owner_ownership(item.node,host.offsets),host))){return InitialWrite::Unavailable;}
        bool variant=fields.types.inspect(owner_ty(item.node,host.offsets)).variants!=0u64;
        if(variant){
            if(shape!=0&&incomplete(item.node,host,fields)!=0){return InitialWrite::IncompleteShape;}
        }else if(available_children(item.node,false,host,fields)==0){return InitialWrite::Unavailable;}
    }
    return InitialWrite::Ready;
}
extern "C" u32 initial_root_incomplete(Item item,PayloadHost host,FieldHost fields) on cpu
    requires nonzero(host.count) requires nonzero(host.child) requires nonzero(host.state)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    if(item.kind==3){return read_state(data_ownership_at(item.node,host.offsets),host)==PayloadState::Moved ? 1 : 0;}
    if(item.kind==4){
        return (read_state(owner_ownership(item.node,host.offsets),host)==PayloadState::Moved || incomplete(item.node,host,fields)!=0) ? 1 : 0;
    }
    return 0;
}
u32 loop_child_kind(Item before,Item after) on cpu {
    return before.kind==after.kind&&(before.kind==3||before.kind==4) ? before.kind : 0;
}
LoopNeed loop_next(address state,LoopCursor original,PayloadHost host) on cpu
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
    cfn<u32,address,address,address> active_path,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(active_path)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query) {
    if(ownership_compatible(before,after,inputs,path,presence)==0){return LoopPresence::Mismatch;}
    return active_path(after,context,path)==0 ? LoopPresence::Inactive : LoopPresence::Active;
}
extern "C" LoopNeed loop_start(address state,address before,address after,address inputs,address context,
    address path,PayloadHost host,
    cfn<u32,address,address,address> active_path,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(active_path)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query) {
    LoopPresence state_presence=loop_presence(owner_ownership(before,host.offsets),owner_ownership(after,host.offsets),inputs,context,path,active_path,presence);
    if(state_presence!=LoopPresence::Active){
        return LoopNeed(0,u32(state_presence==LoopPresence::Inactive),unsafe_address(0u64),unsafe_address(0u64));
    }
    u64 count=host.count(before);u64 other=host.count(after);
    if(other<count){count=other;}
    return loop_next(state,LoopCursor(before,after,count,0u64),host);
}
extern "C" LoopNeed loop_step(address state,u32 compatible,PayloadHost host) on cpu
    requires nonzero(host.child) {
    if(compatible==0){return LoopNeed(0,0,unsafe_address(0u64),unsafe_address(0u64));}
    return loop_next(state,unsafe_position<LoopCursor>(state),host);
}
extern "C" LoopDatasetNeed loop_dataset_start(address before,address after,address inputs,address context,
    address path,address before_elements,address after_elements,
    cfn<u32,address,address,address> active_path,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(active_path)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query) {
    LoopPresence state_presence=loop_presence(before,after,inputs,context,path,active_path,presence);
    if(state_presence==LoopPresence::Mismatch){return LoopDatasetNeed::Mismatch;}
    if(state_presence==LoopPresence::Inactive){return LoopDatasetNeed::Inactive;}
    return (element_modeled(before_elements) || element_modeled(after_elements)) ? LoopDatasetNeed::Elements : LoopDatasetNeed::Residency;
}
extern "C" LoopNeed loop_dataset_child(Item before,Item after) on cpu {
    u32 kind=loop_child_kind(before,after);
    return LoopNeed(kind,u32(kind==0),before.node,after.node);
}
void clear_value(address value,u32 keep_view,PayloadHost host) on cpu
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear) {
    host.clear_constant(value);write_uniform(value,0,host.offsets);
    if(keep_view!=0){host.proof_borrow(value);}else{host.proof_clear(value);}
}
void reset_data(address data,PayloadHost host) on cpu
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear)
    requires nonzero(host.length_constant)
    requires nonzero(host.data_count) {
    host.proof_borrow(data_root_at(data,host.offsets));address length=data_length_at(data,host.offsets);Count count=host.data_count(data);
    if(count.known!=0){host.length_constant(length,count.value);}else{host.proof_clear(length);}
    host.clear_constant(length);write_uniform(length,0,host.offsets);
}
void invalidate(address value,PayloadHost host) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear)
    requires nonzero(host.length_constant)
    requires nonzero(host.data_count) {
    clear_value(owner_value(value,host.offsets),1,host);u64 count=host.count(value);u64 i=0u64;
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
bool overlaps(PackedValueLayout parent,PackedValueLayout field,u32 offset,Indices components) on cpu {
    u64 count=field.count;u64 i=0u64;
    while(i<count){
        u64 at=find_component_index(parent,offset+component_word_at(field,i));
        if(selected(components,at)){return true;}
        i+=1u64;
    }
    return false;
}
Indices projection(PackedValueLayout parent,PackedValueLayout field,u32 offset,Indices components) on cpu {
    u64 count=field.count;
    address values=address();
    u64 length=0u64;
    u64 i=0u64;
    while(i<count){
        u64 at=find_component_index(parent,offset+component_word_at(field,i));
        if(selected(components,at)){
            if(address_bits(values)==0u64){values=alloc_bytes(count*size_of<u64>());}
            unsafe_position<u64>(unsafe_address(address_bits(values)+length*size_of<u64>()))=i;
            length+=1u64;
        }
        i+=1u64;
    }
    return Indices(values,length);
}
extern "C" void invalidate_components(address value,Indices components,address borrowed,
    PayloadHost host,FieldHost fields) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear)
    requires nonzero(host.proof_assign)
    requires nonzero(host.length_constant)
    requires nonzero(host.data_count)
    requires nonzero(host.data_identity)
    requires nonzero(fields.types.inspect)
    requires nonzero(fields.types.child)
    requires nonzero(fields.part) {
    address ty=owner_ty(value,host.offsets);
    if(type_has_variants(ty,fields.types)){invalidate(value,host);return;}
    address scalar=owner_value(value,host.offsets);host.proof_assign(scalar,components);host.clear_constant(scalar);write_uniform(scalar,0,host.offsets);
    PackedValueLayout parent_components=type_components(ty,fields.types);
    u64 count=type_aggregate_count(ty,fields.types);u64 i=0u64;
    while(i<count){
        TypePart part=fields.part(ty,i);if(contains(part.value,Property::Resources,fields.types)==0){i+=1u64;continue;}
        PackedValueLayout field_components=type_components(part.value,fields.types);
        if(!overlaps(parent_components,field_components,part.offset,components)){i+=1u64;continue;}
        Item item=returned_item(host.child(value,i));if(item.kind==0){i+=1u64;continue;}
        if(item.kind==3){
            if(address_bits(borrowed)==0u64||host.data_identity(item.node,borrowed)==0){reset_data(item.node,host);}
        }else if(item.kind==4){
            if(type_has_variants(owner_ty(item.node,host.offsets),fields.types)){invalidate(item.node,host);}
            else{
                Indices into=projection(parent_components,field_components,part.offset,components);
                if(address_bits(into.values)!=0u64){
                    invalidate_components(item.node,into,borrowed,host,fields);
                    free_bytes(into.values);
                }
            }
        }
        i+=1u64;
    }
}
void mark_moved_value(address value,PayloadHost host,TypeHost types,address layout,cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(host.data_clear_residency)
    requires nonzero(types.inspect)
    requires nonzero(drop_payload) {
    if(type_has_owned_presence(owner_ty(value,host.offsets),types)){
        write_ownership_constant(owner_ownership(value,host.offsets),0,layout,drop_payload);
        return;
    }
    write_ownership_constant(owner_ownership(value,host.offsets),1,layout,drop_payload);
    u64 count=host.count(value);u64 i=0u64;
    while(i<count){
        Item item=returned_item(host.child(value,i));
        if(item.kind==3){
            write_ownership_constant(data_ownership_at(item.node,host.offsets),0,layout,drop_payload);
            host.data_clear_residency(item.node);
        }else if(item.kind==4){mark_moved_value(item.node,host,types,layout,drop_payload);}
        i+=1u64;
    }
}
extern "C" void mark_moved(address value,PayloadHost host,TypeHost types,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(host.data_clear_residency)
    requires nonzero(types.inspect)
    requires nonzero(presence.drop_payload) {
    mark_moved_value(value,host,types,presence.layout,presence.drop_payload);
}
u32 item_moved(Item item, PayloadOffsets offsets) on cpu {
    address slot = item.kind == 3 ? data_ownership_at(item.node, offsets) : owner_ownership(item.node, offsets);
    return unsafe_position<u32>(slot) == 0 ? 1 : 0;
}

extern "C" address data_at(address value, Indices path, u32 live, cfn<address,address,u64> child, PayloadOffsets offsets) on cpu
    requires nonzero(child) {
    address absent = unsafe_address(0u64);
    Item item = Item(value, 4);
    u64 at = 0u64;
    while (at < path.count) {
        if (item.kind != 4 || (live != 0 && item_moved(item, offsets) != 0)) {
            return absent;
        }
        item = returned_item(child(item.node, index_at_value(path, at)));
        at += 1u64;
    }
    if (item.kind != 3 || (live != 0 && item_moved(item, offsets) != 0)) {
        return absent;
    }
    return item.node;
}

u32 walk(address value,u32 retain_moved,address context,cfn<u32,address,address> visit,PayloadHost host) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(host.state)
    requires nonzero(visit) {
    if(retain_moved==0&&read_state(owner_ownership(value,host.offsets),host)==PayloadState::Moved){return 0;}
    u64 count=host.count(value);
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
extern "C" u32 resources(Item item,u32 retain_moved,address context,cfn<u32,address,address> visit,PayloadHost host) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(host.state)
    requires nonzero(visit) {
    if(item.kind==3){return visit(item.node,context);}
    if(item.kind==4){return walk(item.node,retain_moved,context,visit,host);}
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

u32 walk_resource_paths(Item item, u32 live, u32 independent, address context, inout PathStack stack,
    cfn<u32,address,address,u32,Indices> visit, PayloadHost host, TypeHost types) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(visit)
    requires nonzero(types.inspect) {
    if(item.kind==3||item.kind==4){
        if(live!=0&&item_moved(item,host.offsets)!=0){return 0;}
    }
    if(item.kind==3){
        address path_ptr=stack.count==0u64 ? address_of(stack) : stack.data;
        return visit(context,item.node,independent,Indices(path_ptr,stack.count));
    }
    if(item.kind!=4){return 0;}
    u32 separate=independent!=0&&!type_has_variants(owner_ty(item.node,host.offsets),types) ? 1 : 0;
    u64 count=host.count(item.node);
    u64 index=0u64;
    while(index<count){
        Item child=returned_item(host.child(item.node,index));
        if(child.kind==3||child.kind==4){
            push_path_index(stack,index);
            u32 stop=walk_resource_paths(child,live,separate,context,stack,visit,host,types);
            stack.count-=1u64;
            if(stop!=0){return stop;}
        }
        index+=1u64;
    }
    return 0;
}

extern "C" u32 resource_paths(Item item, u32 live, u32 independent, address context,
    cfn<u32,address,address,u32,Indices> visit, PayloadHost host, TypeHost types) on cpu
    requires nonzero(host.count)
    requires nonzero(host.child)
    requires nonzero(visit)
    requires nonzero(types.inspect) {
    PathStack stack = PathStack(address(), 0u64, 0u64);
    u32 stop = walk_resource_paths(item, live, independent, context, stack, visit, host, types);
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
    return stop;
}

struct SelectFrame { Item target; u64 first; u64 count; };
struct SelectPool { Rows frames; Rows sources; Rows alts; };

SelectSource select_source_at(address data, u64 at) on cpu {
    return unsafe_position<SelectSource>(unsafe_address(address_bits(data) + at * size_of<SelectSource>()));
}

void push_select_source(inout Rows rows, SelectSource src) on cpu {
    if (!reserve_one(rows, size_of<SelectSource>())) { abort_memory(); }
    unsafe_position<SelectSource>(unsafe_address(address_bits(rows.data) + rows.count * size_of<SelectSource>())) = src;
    rows.count += 1u64;
}

void push_select_frame(inout Rows rows, SelectFrame frame) on cpu {
    if (!reserve_one(rows, size_of<SelectFrame>())) { abort_memory(); }
    unsafe_position<SelectFrame>(unsafe_address(address_bits(rows.data) + rows.count * size_of<SelectFrame>())) = frame;
    rows.count += 1u64;
}

void push_select_alt(inout Rows rows, OwnershipAlternative alt) on cpu {
    if (!reserve_one(rows, size_of<OwnershipAlternative>())) { abort_memory(); }
    unsafe_position<OwnershipAlternative>(unsafe_address(address_bits(rows.data) + rows.count * size_of<OwnershipAlternative>())) = alt;
    rows.count += 1u64;
}

extern "C" void select_presence(Item target,address builder,address proofs,address sources,u64 count,
    cfn<address,address,u64> read_child,
    cfn<address,address,address,address> resolve_owner,
    cfn<void,Item> reset_residency,cfn<void,Item,address,SelectSource> join_residency,
    cfn<void,address,address,SelectSource> push_proof,cfn<void,Item,address> finish_proofs,
    PayloadHost values,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(read_child)
    requires nonzero(resolve_owner)
    requires nonzero(reset_residency)
    requires nonzero(join_residency)
    requires nonzero(push_proof)
    requires nonzero(finish_proofs)
    requires nonzero(values.count)
    requires nonzero(values.child)
    requires nonzero(presence.drop_payload) {
    if (target.kind != 3 && target.kind != 4) { return; }
    SelectPool pool = SelectPool(empty_rows(), empty_rows(), empty_rows());
    u64 at = 0u64;
    while (at < count) {
        push_select_source(pool.sources, select_source_at(sources, at));
        at += 1u64;
    }
    push_select_frame(pool.frames, SelectFrame(target, 0u64, count));
    while (pool.frames.count > 0u64) {
        pool.frames.count -= 1u64;
        SelectFrame cur = unsafe_position<SelectFrame>(unsafe_address(address_bits(pool.frames.data) + pool.frames.count * size_of<SelectFrame>()));
        pool.alts.count = 0u64;
        at = 0u64;
        while (at < cur.count) {
            address src_addr = unsafe_address(address_bits(pool.sources.data) + (cur.first + at) * size_of<SelectSource>());
            SelectSource src = unsafe_position<SelectSource>(src_addr);
            if (src.item.kind == cur.target.kind) {
                address raw_owner = cur.target.kind == 3
                    ? data_ownership_at(src.item.node, values.offsets)
                    : owner_ownership(src.item.node, values.offsets);
                address eff_owner = address_bits(builder) != 0u64
                    ? resolve_owner(builder, raw_owner, src.condition)
                    : raw_owner;
                push_select_alt(pool.alts, OwnershipAlternative(eff_owner, src_addr, src.when));
            }
            at += 1u64;
        }
        address dest = cur.target.kind == 3
            ? data_ownership_at(cur.target.node, values.offsets)
            : owner_ownership(cur.target.node, values.offsets);
        ownership_select(dest, pool.alts.data, pool.alts.count, presence);
        if (cur.target.kind == 3) { reset_residency(cur.target); }
        at = 0u64;
        while (at < pool.alts.count) {
            OwnershipAlternative alt = unsafe_position<OwnershipAlternative>(unsafe_address(address_bits(pool.alts.data) + at * size_of<OwnershipAlternative>()));
            SelectSource src = unsafe_position<SelectSource>(alt.choice);
            push_proof(proofs, alt.owner, src);
            if (cur.target.kind == 3 && unsafe_position<u32>(alt.owner) != 0) {
                join_residency(cur.target, builder, src);
            }
            at += 1u64;
        }
        finish_proofs(cur.target, proofs);
        if (cur.target.kind == 4) {
            u64 fields = values.count(cur.target.node);
            u64 rem = fields;
            while (rem > 0u64) {
                rem -= 1u64;
                Item child_target = returned_item(values.child(cur.target.node, rem));
                if (child_target.kind == 3 || child_target.kind == 4) {
                    u64 child_first = pool.sources.count;
                    at = 0u64;
                    while (at < cur.count) {
                        SelectSource src = select_source_at(pool.sources.data, cur.first + at);
                        if (src.item.kind == 4) {
                            Item projected = returned_item(read_child(src.item.node, rem));
                            push_select_source(pool.sources, SelectSource(projected, src.when, src.condition));
                        }
                        at += 1u64;
                    }
                    push_select_frame(pool.frames, SelectFrame(child_target, child_first, pool.sources.count - child_first));
                }
            }
        }
    }
    if (address_bits(pool.alts.data) != 0u64) { free_bytes(pool.alts.data); }
    if (address_bits(pool.sources.data) != 0u64) { free_bytes(pool.sources.data); }
    if (address_bits(pool.frames.data) != 0u64) { free_bytes(pool.frames.data); }
}

extern "C" PayloadLeaf payload_leaf(address root,address ty,Indices path,address context,
    cfn<address,address,u64> child,cfn<u32,address,address,address,u32,usize> enter,FieldHost fields) on cpu
    requires nonzero(child) requires nonzero(enter)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    PayloadLeaf leaf=PayloadLeaf(ty,address(),0u64,0,1);
    Item item=Item(root,4);
    while(leaf.depth<path.count&&item.kind==4){
        if(type_has_cleanup(leaf.ty,fields.types)
            && enter(context,item.node,leaf.ty,leaf.offset,leaf.depth)==0){
            leaf.available=0;
            return leaf;
        }
        let index=index_at_value(path,leaf.depth);
        let part=fields.part(leaf.ty,index);
        leaf.depth+=1u64;
        leaf.ty=part.value;
        leaf.offset+=part.offset;
        if(contains(part.value,Property::Resources,fields.types)==0){leaf.payload=address();return leaf;}
        leaf.payload=child(item.node,index);
        item=returned_item(leaf.payload);
    }
    return leaf;
}

u32 collect_owned_place_node(address context,LookupNode node,u32 stop_on_first,address stack_ptr,
    cfn<u32,address,address> matches_place,
    cfn<void,address,LookupNode,Indices> capture,
    cfn<u32,address,LookupNode,u64,address,u32,u32,address,cfn<u32,address,address>,cfn<void,address,LookupNode,Indices>> visit_child,
    FieldHost fields) on cpu
    requires nonzero(matches_place) requires nonzero(capture) requires nonzero(visit_child)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    bool task=stop_on_first!=0;
    if(task&&node.item.kind!=4){return 0;}
    if(address_bits(node.place)!=0u64&&matches_place(context,node.place)!=0){
        if(!task){
            let stack=unsafe_position<PathStack>(stack_ptr);
            address path_ptr=stack.count==0u64 ? stack_ptr : stack.data;
            capture(context,node,Indices(path_ptr,stack.count));
        } else {
            capture(context,node,Indices(address(),0u64));
        }
        return u32(task);
    }
    if(node.item.kind!=4){return 0;}
    if(type_has_variants(node.ty,fields.types)){return 0;}
    if(task&&type_has_owned_presence(node.ty,fields.types)){return 0;}
    u64 count=type_aggregate_count(node.ty,fields.types);
    u64 i=0u64;
    while(i<count){
        TypePart part=fields.part(node.ty,i);
        if(contains(part.value,Property::Resources,fields.types)!=0){
            if(!task){push_path_index(unsafe_position<PathStack>(stack_ptr),i);}
            u32 stop=visit_child(context,node,i,part.value,part.offset,node.offset+part.offset,stack_ptr,matches_place,capture);
            if(!task){unsafe_position<PathStack>(stack_ptr).count-=1u64;}
            if(stop!=0){return 1;}
        }
        i+=1u64;
    }
    return 0;
}

extern "C" u32 collect_owned_places(address context,address nodes,usize count,u32 stop_on_first,address stack_ptr,
    cfn<u32,address,address> matches_place,
    cfn<void,address,LookupNode,Indices> capture,
    cfn<u32,address,LookupNode,u64,address,u32,u32,address,cfn<u32,address,address>,cfn<void,address,LookupNode,Indices>> visit_child,
    FieldHost fields) on cpu
    requires nonzero(matches_place) requires nonzero(capture) requires nonzero(visit_child)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    PathStack local_stack=PathStack(address(),0u64,0u64);
    bool own_stack=stop_on_first==0&&address_bits(stack_ptr)==0u64;
    address active_stack=own_stack ? address_of(local_stack) : stack_ptr;
    usize index=0u64;
    u32 stopped=0;
    while(index<count){
        LookupNode node=unsafe_position<LookupNode>(unsafe_address(address_bits(nodes)+index*size_of<LookupNode>()));
        if(collect_owned_place_node(context,node,stop_on_first,active_stack,matches_place,capture,visit_child,fields)!=0){
            stopped=1;
            break;
        }
        index+=1u64;
    }
    if(own_stack&&address_bits(local_stack.data)!=0u64){free_bytes(local_stack.data);}
    return stopped;
}

extern "C" void retain_presence(Item left,Item right,address presence,u32 take_right,
    PayloadHost values,
    cfn<void,address,address,DataInitial,address,u32> initialization,
    cfn<void,address,address,DataJoin,address,u32> residency,
    bootstrap.ownership_presence::Host presence_host) on cpu
    requires nonzero(values.count)
    requires nonzero(values.child)
    requires nonzero(initialization) requires nonzero(residency)
    requires nonzero(presence_host.drop_payload) {
    JoinStack stack = JoinStack(address(), 0u64, 0u64);
    Item cur_left = left;
    Item cur_right = right;
    while (true) {
        if(cur_left.kind==cur_right.kind){
            if(cur_left.kind==3){
                dataset_presence(cur_left.node,cur_right.node,presence,take_right,address(),values.offsets,initialization,residency,presence_host);
                Item elem_left=returned_item(data_known_element(cur_left.node,values.offsets));
                Item elem_right=returned_item(data_known_element(cur_right.node,values.offsets));
                if(elem_left.kind==elem_right.kind&&(elem_left.kind==3||elem_left.kind==4)){
                    push_join_pair(stack,PayloadPair(elem_left,elem_right));
                }
            }else if(cur_left.kind==4){
                address left_own=owner_ownership(cur_left.node,values.offsets);
                address right_own=owner_ownership(cur_right.node,values.offsets);
                ownership_either(take_right!=0 ? right_own : left_own,left_own,right_own,presence,1,presence_host);
                address retained=take_right!=0 ? cur_right.node : cur_left.node;
                u64 count=values.count(retained);
                u64 rem=count;
                while(rem>0u64){
                    rem-=1u64;
                    Item child_left=returned_item(values.child(cur_left.node,rem));
                    Item child_right=returned_item(values.child(cur_right.node,rem));
                    if(child_left.kind==child_right.kind&&(child_left.kind==3||child_left.kind==4)){
                        push_join_pair(stack,PayloadPair(child_left,child_right));
                    }
                }
            }
        }
        if (stack.count == 0u64) { break; }
        stack.count -= 1u64;
        PayloadPair next = unsafe_position<PayloadPair>(unsafe_address(address_bits(stack.data) + stack.count * size_of<PayloadPair>()));
        cur_left = next.left;
        cur_right = next.right;
    }
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
}

extern "C" void join_place_candidates(address context,u64 count,
    cfn<u32,address,u64> condition,cfn<void,address,u64,u32> merge) on cpu
    requires nonzero(condition)
    requires nonzero(merge) {
    u32 have=0;
    u64 at=0u64;
    while(at<count){
        if(condition(context,at)!=0){
            merge(context,at,have);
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
