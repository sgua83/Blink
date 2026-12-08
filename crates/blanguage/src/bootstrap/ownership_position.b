module bootstrap.ownership_position;
import bootstrap.fact_key;
// mode bit 0 applies application_complete; bit 1 applies application_word first.
// These are stack views of existing nodes, never a materialized projection tree.
struct Projection { address node; u32 mode; PositionIndex index; u32 word; };
struct PositionParameter { u64 owner; u64 word; };
struct PositionPairFields { SharedPositionSpan first; SharedPositionSpan second; };
struct PositionConditionalFields { address condition; PositionPairFields branches; };

u32 position_kind(address value) on cpu {
    return unsafe_position<u32>(value);
}

address position_payload(address value, PositionView view) on cpu {
    return unsafe_address(address_bits(value) + view.payload_offset);
}

extern "C" PositionIndex read_index(address value, PositionView view) on cpu {
    let kind = unsafe_position<u32>(value);
    let payload = address_bits(value) + view.index_payload_offset;
    if (kind == 1) {
        return PositionIndex(kind, unsafe_position<u32>(unsafe_address(payload)), address(), 0u64);
    }
    let reg = unsafe_position<u64>(unsafe_address(payload + view.index_register_offset));
    return PositionIndex(kind, 0, unsafe_address(payload), reg);
}

extern "C" void write_index(address output, PositionIndex value, PositionView view) on cpu {
    let payload = address_bits(output) + view.index_payload_offset;
    if (value.kind == 1) {
        unsafe_position<u32>(unsafe_address(payload)) = value.value;
    } else {
        RtlMoveMemory(unsafe_address(payload), value.identity, size_of<IdentityKey>());
        unsafe_position<u64>(unsafe_address(payload + view.index_register_offset)) = value.reg;
    }
    unsafe_position<u32>(output) = value.kind;
}

struct LoopPositionInput { u64 level; u64 index; };

extern "C" PositionNode inspect_position(address value, PositionView view) on cpu {
    let kind = position_kind(value);
    let payload = position_payload(value, view);
    PositionNode shape = PositionNode(kind, 0u64, 0u64, 0u64, absent_index(), address(), 0u64);
    if (kind == 7) {
        let parameter = unsafe_position<PositionParameter>(payload);
        shape.owner = parameter.owner;
        shape.word = parameter.word;
    } else if (kind == 8) {
        shape.owner = unsafe_position<u64>(payload);
        let selected = address_bits(payload) + size_of<u64>();
        shape.index = read_index(unsafe_address(selected), view);
        shape.word = u64(unsafe_position<u32>(unsafe_address(selected + view.index_width)));
    } else if (kind == 9) {
        let input = unsafe_position<LoopPositionInput>(payload);
        shape.owner = input.level;
        shape.member = input.index;
        let selected = address_bits(payload) + size_of<LoopPositionInput>();
        if (unsafe_position<u32>(unsafe_address(selected)) != 0) {
            shape.index = read_index(unsafe_address(selected + view.selection_payload_offset), view);
        }
        shape.word = u64(unsafe_position<u32>(unsafe_address(selected + view.selection_width)));
    } else if (kind == 10) {
        shape.count = unsafe_position<SharedPositionSpan>(payload).count;
        shape.index = read_index(unsafe_address(address_bits(payload) + size_of<SharedPositionSpan>()), view);
    } else if (kind == 11) {
        shape.condition = unsafe_position<PositionConditionalFields>(payload).condition;
        shape.count = 2u64;
    } else if (kind == 12) {
        shape.count = 2u64;
    }
    return shape;
}

extern "C" address position_child(address value, u64 at, PositionView view) on cpu {
    let kind = position_kind(value);
    let payload = position_payload(value, view);
    if (kind == 10) {
        let entries = unsafe_position<SharedPositionSpan>(payload);
        return unsafe_address(address_bits(entries.positions) + at * view.stride);
    }
    let pair = kind == 11 ? unsafe_position<PositionConditionalFields>(payload).branches
                          : unsafe_position<PositionPairFields>(payload);
    return at == 0u64 ? pair.first.positions : pair.second.positions;
}

PositionIndex absent_index() on cpu { return PositionIndex(0,0,unsafe_address(0u64),0u64);}
Projection original(address node) on cpu { return Projection(node,0,absent_index(),0);}
Projection child(Projection value,u64 at,Host host) on cpu { Projection result=value;result.node=position_child(value.node,at,host.positions);return result;}
extern "C" i32 compare_position_index(PositionIndex a, PositionIndex b) on cpu {
    if (a.kind != b.kind) { return a.kind < b.kind ? i32(-1) : i32(1); }
    if (a.kind == 0) { return i32(0); }
    if (a.kind == 1) { return i32(a.value > b.value) - i32(a.value < b.value); }
    return bootstrap.fact_key::order_identity(a.identity, b.identity);
}

PositionNode node(Projection value,Host host) on cpu { 
    PositionNode result=inspect_position(value.node,host.positions);
    if((value.mode&2)!=0){
        if(result.kind==7){result.kind=value.index.kind==0 ? 7 : 8;result.index=value.index;result.word=u64(value.word);}
        else if(result.kind==9){result.index=value.index;result.word=u64(value.word);}
    }
    if((value.mode&1)!=0){
        if(result.kind==8){result.kind=7;result.index=absent_index();}
        else if(result.kind==9){result.index=absent_index();}
    }
    return result;
}
// Only the selected root changes. Mode, index and word remain at their caller.
// Returning them recursively would carry unchanged pointer fields through the
// call contract without an independent consumer.
address normalized(Projection value,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal) { 
    if(value.mode==0){return value.node;}
    PositionNode shape=node(value,host);
    if(shape.kind==12||shape.kind==11){
        Projection a=child(value,0u64,host);a.node=normalized(a,host);
        Projection b=child(value,1u64,host);b.node=normalized(b,host);
        if(equal_ready(a,b,host)){return a.node;}
        if(shape.kind==12){
            if(node(a,host).kind==0){return b.node;}
            if(node(b,host).kind==0){return a.node;}
        }else{
            let when=unsafe_position<PresenceTag>(shape.condition);
            if(when==PresenceTag::All){return a.node;}if(when==PresenceTag::None){return b.node;}
        }
    }
    return value.node;
}
bool equal_ready(Projection left_view,Projection right_view,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal) { 
    PositionNode left=node(left_view,host);PositionNode right=node(right_view,host);
    if(left.kind!=right.kind){return false;}
    if(left.kind==0){return true;}
    if(left.kind==7){return left.owner==right.owner&&left.word==right.word;}
    if(left.kind==8){return left.owner==right.owner&&left.word==right.word&&compare_position_index(left.index, right.index) == 0;}
    if(left.kind==9){return left.owner==right.owner&&left.member==right.member&&left.word==right.word&&compare_position_index(left.index, right.index) == 0;}
    if(left.kind==10||left.kind==11||left.kind==12){
        if(left.count!=right.count){return false;}
        if(left.kind==10&&compare_position_index(left.index, right.index) != 0){return false;}
        if(left.kind==11&&host.presence_equal(left.condition,right.condition)==0){return false;}
        u64 i=0u64;while(i<left.count){if(!equivalent(child(left_view,i,host),child(right_view,i,host),host)){return false;}i+=1u64;}
        return true;
    }
    return host.equal(left_view.node,right_view.node)!=0;
}
bool equivalent(Projection a,Projection b,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal) { 
    Projection left_view=a;left_view.node=normalized(a,host);
    Projection right_view=b;right_view.node=normalized(b,host);
    return equal_ready(left_view,right_view,host);
}
bool completable(Projection value,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal) { 
    Projection actual=value;actual.node=normalized(value,host);PositionNode shape=node(actual,host);
    if(shape.kind==0||shape.kind==8||shape.kind==9){return true;}
    if(shape.kind==10||shape.kind==11||shape.kind==12){
        u64 i=0u64;while(i<shape.count){if(!completable(child(actual,i,host),host)){return false;}i+=1u64;}
        return true;
    }
    return false;
}
bool contained(Projection value,address initialized,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator) { 
    Projection actual=value;actual.node=normalized(value,host);
    if(actual.mode==0){return host.contains(initialized,actual.node)!=0;}
    PositionNode shape=node(actual,host);
    if(shape.kind==0){return host.contains(initialized,actual.node)!=0;}
    if(shape.kind==7){return host.contains_parameter(initialized,shape.owner,shape.word)!=0;}
    if(shape.kind==8){return host.contains_element(initialized,shape.owner,shape.index,u32(shape.word))!=0;}
    if(shape.kind==9){return host.contains_input(initialized,shape.owner,shape.member,shape.index,u32(shape.word))!=0;}
    address iterator=host.iterate(initialized,unsafe_address(0u64));bool found=false;
    while(true){PositionItem item=host.next(iterator);if(item.present==0){break;}if(equivalent(actual,original(item.node),host)){found=true;break;}}
    host.drop_iterator(iterator);return found;
}
LoopFieldState unconditional(address known) on cpu {
    address absent=unsafe_address(0u64);
    return LoopFieldState(known,absent,absent);
}
bool initialized(Projection value,LoopFieldState edge,Host host) on cpu
    requires nonzero(host.field_coverage)
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator) { 
    Projection actual=value;actual.node=normalized(value,host);
    if(contained(actual,edge.known,host)){return true;}
    if(completable(actual,host)){
        Projection whole=actual;whole.mode|=1;if(contained(whole,edge.known,host)){return true;}
    }
    PositionNode shape=node(actual,host);
    if(shape.kind==0||shape.kind==5||shape.kind==6){return true;}
    if(shape.kind==10||shape.kind==11||shape.kind==12){
        u64 i=0u64;while(i<shape.count){if(!initialized(child(actual,i,host),edge,host)){return false;}i+=1u64;}
        return true;
    }
    return address_bits(edge.path)!=0u64 && (shape.kind==7 || shape.kind==8 || shape.kind==9)
        && host.field_coverage(edge,shape)!=0;
}
SharedPositionSpan move_position_child(address value,Host host) on cpu
    requires nonzero(host.transfer) {
    address storage=allocate_shared_positions(host.positions.stride);
    host.transfer(PositionTransfer::MoveBox,value,storage);
    return SharedPositionSpan(storage,1u64);
}

address make_position(PositionNode value,address first,address second,address choices,Host host) on cpu
    requires nonzero(host.transfer) {
    address output=host.transfer(PositionTransfer::Allocate,address(),address());
    PositionView view=host.positions;
    address payload=position_payload(output,view);
    unsafe_position<u32>(output)=value.kind;
    if(value.kind==0){return output;}
    if(value.kind==7){
        unsafe_position<PositionParameter>(payload)=PositionParameter(value.owner,value.word);
    }else if(value.kind==8){
        unsafe_position<u64>(payload)=value.owner;
        usize selected=address_bits(payload)+size_of<u64>();
        write_index(unsafe_address(selected),value.index,view);
        unsafe_position<u32>(unsafe_address(selected+view.index_width))=u32(value.word);
    }else if(value.kind==9){
        unsafe_position<LoopPositionInput>(payload)=LoopPositionInput(value.owner,value.member);
        usize selected=address_bits(payload)+size_of<LoopPositionInput>();
        unsafe_position<u32>(unsafe_address(selected))=u32(value.index.kind!=0);
        if(value.index.kind!=0){
            write_index(unsafe_address(selected+view.selection_payload_offset),value.index,view);
        }
        unsafe_position<u32>(unsafe_address(selected+view.selection_width))=u32(value.word);
    }else if(value.kind==10){
        host.transfer(PositionTransfer::ShareVector,choices,payload);
        write_index(unsafe_address(address_bits(payload)+size_of<SharedPositionSpan>()),value.index,view);
    }else if(value.kind==11||value.kind==12){
        usize branches=address_bits(payload);
        if(value.kind==11){
            host.transfer(PositionTransfer::SharePresence,value.condition,payload);
            branches+=size_of<address>();
        }
        unsafe_position<PositionPairFields>(unsafe_address(branches))=
            PositionPairFields(move_position_child(first,host),move_position_child(second,host));
    }else{abort();}
    return output;
}

extern "C" void write_place_position(address output,PlacePosition value,PlacePositionLayout layout) on cpu {
    unsafe_position<u32>(output)=value.kind;
    address fields=position_payload(output,layout.position);
    usize payload=address_bits(fields);
    if(value.kind==5){
        RtlMoveMemory(fields,value.identities,layout.source_bytes);
        unsafe_position<usize>(unsafe_address(payload+layout.index_offset))=value.owner;
        RtlMoveMemory(unsafe_address(payload+layout.stride_offset),value.stride,layout.stride_bytes);
        unsafe_position<u32>(unsafe_address(payload+layout.word_offset))=value.word;
        return;
    }
    unsafe_position<u64>(fields)=value.owner;
    if(value.kind==4){
        unsafe_position<u32>(unsafe_address(payload+8u64))=value.word;
    }else if(value.kind==6){
        unsafe_position<u64>(unsafe_address(payload+8u64))=value.member;
        unsafe_position<u32>(unsafe_address(payload+16u64))=value.word;
    }else if(value.kind==7){
        unsafe_position<u64>(unsafe_address(payload+8u64))=u64(value.word);
    }
}

address materialize(Projection value,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.fresh_vector)
    requires nonzero(host.push_vector)
    requires nonzero(host.transfer)
    requires nonzero(host.clone_position) { 
    Projection actual=value;actual.node=normalized(value,host);PositionNode shape=node(actual,host);
    if(actual.mode==0){return host.clone_position(actual.node);}
    if(shape.kind==10){
        address choices=host.fresh_vector();
        u64 i=0u64;while(i<shape.count){host.push_vector(choices,materialize(child(actual,i,host),host));i+=1u64;}
        return make_position(shape,unsafe_address(0u64),unsafe_address(0u64),choices,host);
    }
    if(shape.kind==11||shape.kind==12){return make_position(shape,materialize(child(actual,0u64,host),host),materialize(child(actual,1u64,host),host),unsafe_address(0u64),host);}
    return make_position(shape,unsafe_address(0u64),unsafe_address(0u64),unsafe_address(0u64),host);
}
PositionIndex element_index(address value,Host host) on cpu
    { 
    PositionNode shape=inspect_position(value,host.positions);
    if(shape.kind==8||shape.kind==9){return shape.index;}
    if(shape.kind==10||shape.kind==11||shape.kind==12){
        u64 i=0u64;while(i<shape.count){PositionIndex index=element_index(position_child(value,i,host.positions),host);if(index.kind!=0){return index;}i+=1u64;}
    }
    return absent_index();
}
bool prefix(address value,u32 length,u32 word,address known,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.field_coverage)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator) { 
    Projection whole=Projection(value,2,absent_index(),word);if(initialized(whole,unconditional(known),host)){return true;}
    PositionNode shape=inspect_position(value,host.positions);
    if(shape.kind==10||shape.kind==11||shape.kind==12){
        bool all=true;u64 i=0u64;while(i<shape.count){if(!prefix(position_child(value,i,host.positions),length,word,known,host)){all=false;break;}i+=1u64;}
        if(all){return true;}
    }
    // For one index there is exactly one matching projected Position. The real
    // initialized BTreeSet already excludes duplicate positions; count directly.
    address iterator=host.iterate(known,unsafe_address(0u64));u64 count=0u64;
    while(true){
        PositionItem item=host.next(iterator);if(item.present==0){break;}
        PositionIndex index=element_index(item.node,host);
        if(index.kind==1&&index.value<length&&equivalent(Projection(value,2,index,word),original(item.node),host)){count+=1u64;}
    }
    host.drop_iterator(iterator);return count==u64(length);
}
bool scope(address value,u64 owner,Host host) on cpu
    { 
    PositionNode shape=inspect_position(value,host.positions);
    if(shape.kind==7||shape.kind==8){return shape.owner==owner;}
    if(shape.kind==10||shape.kind==11||shape.kind==12){u64 i=0u64;while(i<shape.count){if(scope(position_child(value,i,host.positions),owner,host)){return true;}i+=1u64;}}
    return false;
}
bool uses_index(address value,PositionIndex index,Host host) on cpu
    requires nonzero(host.presence_uses_index) { 
    if(index.kind==1){return false;}PositionNode shape=inspect_position(value,host.positions);
    if(shape.kind==8||shape.kind==9){return compare_position_index(shape.index, index) == 0;}
    if(shape.kind==10&&compare_position_index(shape.index, index) == 0){return true;}
    if(shape.kind==11&&host.presence_uses_index(shape.condition,index)!=0){return true;}
    if(shape.kind==10||shape.kind==11||shape.kind==12){u64 i=0u64;while(i<shape.count){if(uses_index(position_child(value,i,host.positions),index,host)){return true;}i+=1u64;}}
    return false;
}
extern "C" u32 select(address when,address a,address b,cfn<u32,address,address> equal) on cpu
    requires nonzero(equal) {
    if(equal(a,b)!=0){return 0;}
    let kind=unsafe_position<PresenceTag>(when);
    return kind==PresenceTag::All ? 0 : (kind==PresenceTag::None ? 1 : 2);
}
extern "C" u32 both(address a,address b,cfn<u32,address,address> equal) on cpu
    requires nonzero(equal) {
    if(equal(a,b)!=0){return 0;}
    if(position_kind(a)==0){return 1;}
    if(position_kind(b)==0){return 0;}
    return 2;
}
extern "C" address index(address values,PositionIndex selected,u64 width,Host host) on cpu
    requires nonzero(host.fresh_vector)
    requires nonzero(host.push_vector)
    requires nonzero(host.vector_count)
    requires nonzero(host.vector_at)
    requires nonzero(host.transfer)
    requires nonzero(host.clone_position) { 
    address result=host.fresh_vector();u64 count=host.vector_count(values);if(count==0u64){return result;}
    u64 component=0u64;while(component<width){
        if(selected.kind==1){host.push_vector(result,host.clone_position(host.vector_at(values,u64(selected.value)*width+component)));}
        else{
            address choices=host.fresh_vector();u64 i=0u64;while(i<count/width){host.push_vector(choices,host.clone_position(host.vector_at(values,i*width+component)));i+=1u64;}
            PositionNode shape=PositionNode(10,0u64,0u64,0u64,selected,unsafe_address(0u64),count/width);
            host.push_vector(result,make_position(shape,unsafe_address(0u64),unsafe_address(0u64),choices,host));
        }
    component+=1u64;}
    return result;
}
extern "C" address word(address value,PositionIndex selected,u32 field,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.fresh_vector)
    requires nonzero(host.push_vector)
    requires nonzero(host.transfer)
    requires nonzero(host.clone_position) { return materialize(Projection(value,2,selected,field),host);}

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output, address input, usize bytes) on cpu from "KERNEL32.dll";

extern "C" never abort() on cpu from "ucrtbase.dll";

const u32 POSITION_HEAP_EXCEPTIONS = 4;

struct DatasetFrame {
    address source;
    PositionNode shape;
    usize child;
    address partial;
};

address position_frame(address data, usize index, usize width) on cpu {
    return unsafe_address(address_bits(data) + index * width);
}

address reserve_position_frame(inout PositionFrames frames, usize depth, usize width) on cpu {
    if (depth == frames.capacity) {
        usize capacity = max(8u64, frames.capacity * 2u64);
        handle heap = GetProcessHeap();
        frames.data = frames.capacity == 0u64
            ? HeapAlloc(heap, POSITION_HEAP_EXCEPTIONS, capacity * width)
            : HeapReAlloc(heap, POSITION_HEAP_EXCEPTIONS, frames.data, capacity * width);
        frames.capacity = capacity;
    }
    return position_frame(frames.data, depth, width);
}

void release_position_frames(PositionFrames frames) on cpu {
    if (frames.capacity != 0u64) { HeapFree(GetProcessHeap(), 0, frames.data); }
}

void push_dataset_frame(inout PositionFrames frames, usize depth, DatasetFrame frame) on cpu {
    let slot = reserve_position_frame(frames, depth, size_of<DatasetFrame>());
    unsafe_position<DatasetFrame>(slot) = frame;
}

// The Windows process heap and this payload offset both preserve 16-byte alignment.
const usize SHARED_POSITION_HEADER = 16u64;

address shared_position_header(address positions) on cpu {
    return unsafe_address(address_bits(positions) - SHARED_POSITION_HEADER);
}

extern "C" address allocate_shared_positions(usize bytes) on cpu {
    let header = HeapAlloc(GetProcessHeap(), POSITION_HEAP_EXCEPTIONS, SHARED_POSITION_HEADER + bytes);
    unsafe_position<u64>(header) = 1u64;
    return unsafe_address(address_bits(header) + SHARED_POSITION_HEADER);
}

extern "C" void retain_shared_positions(address positions) on cpu {
    let header = shared_position_header(positions);
    let previous = atomic_add(unsafe_position<atomic<u64>>(header), 1u64, relaxed);
    if (previous > 9223372036854775807u64) { abort(); }
}

bool release_position_reference(address positions) on cpu {
    let header = shared_position_header(positions);
    return atomic_sub(unsafe_position<atomic<u64>>(header), 1u64, acq_rel) == 1u64;
}

extern "C" u32 take_unique_shared_position(address value, address output, usize width) on cpu {
    let header = shared_position_header(value);
    let previous = atomic_compare_exchange(unsafe_position<atomic<u64>>(header), 1u64, 0u64, acq_rel, acquire);
    if (previous != 1u64) { return 0; }
    RtlMoveMemory(output, value, width);
    HeapFree(GetProcessHeap(), 0, header);
    return 1;
}

struct SharedNode { SharedPositionSpan span; SharedNodeKind kind; };
struct SharedChildren { SharedNode first; SharedNode second; SharedNode third; };
struct SharedPositionRelease {
    SharedNode node;
    usize next;
    bool owns_payload;
};

SharedNode position_tree(SharedPositionSpan span) on cpu {
    return SharedNode(span, SharedNodeKind::Position);
}

SharedNode presence_tree(address value) on cpu {
    return SharedNode(SharedPositionSpan(value, 1u64), SharedNodeKind::Presence);
}

SharedChildren detach_shared_children(address value, SharedNodeKind kind, usize offset,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    let empty = position_tree(SharedPositionSpan(address(), 0u64));
    SharedChildren children = SharedChildren(empty, empty, empty);
    let payload = unsafe_address(address_bits(value) + offset);
    if (kind == SharedNodeKind::Presence) {
        let tag = unsafe_position<PresenceTag>(value);
        unsafe_position<PresenceTag>(value) = PresenceTag::None;
        if (tag == PresenceTag::Input) { drop_payload(payload, kind); }
        else if (tag == PresenceTag::Not) {
            children.first = presence_tree(unsafe_position<address>(payload));
        } else if (tag == PresenceTag::Both || tag == PresenceTag::Either) {
            let branches = unsafe_position<PresenceBranches>(payload);
            children.first = presence_tree(branches.first);
            children.second = presence_tree(branches.second);
        }
    } else {
        let tag = position_kind(value);
        if (tag == 10) {
            children.first = position_tree(unsafe_position<SharedPositionSpan>(payload));
        } else if (tag == 11) {
            let fields = unsafe_position<PositionConditionalFields>(payload);
            children.first = presence_tree(fields.condition);
            children.second = position_tree(fields.branches.first);
            children.third = position_tree(fields.branches.second);
        } else if (tag == 12) {
            let fields = unsafe_position<PositionPairFields>(payload);
            children.first = position_tree(fields.first);
            children.second = position_tree(fields.second);
        } else if (tag == 2 || tag == 3) {
            drop_payload(value, kind);
        }
    }
    return children;
}

void push_shared_position_release(inout PositionFrames frames, usize depth, SharedPositionRelease release) on cpu {
    let slot = reserve_position_frame(frames, depth, size_of<SharedPositionRelease>());
    unsafe_position<SharedPositionRelease>(slot) = release;
}

void release_shared_nodes(SharedNode root, PresenceView view,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    if (root.span.count == 0u64 || !release_position_reference(root.span.positions)) { return; }
    let positions = unsafe_position<PositionView>(view.positions);
    PositionFrames pending = PositionFrames(address(), 0u64);
    usize depth = 0u64;
    SharedPositionRelease current = SharedPositionRelease(root, 0u64, true);
    while (true) {
        if (!current.owns_payload) {
            current.owns_payload = release_position_reference(current.node.span.positions);
        }
        let condition = current.node.kind == SharedNodeKind::Presence;
        let width = condition ? view.width : positions.stride;
        let offset = condition ? view.payload_offset : positions.payload_offset;
        bool descend = false;
        while (current.owns_payload && current.next < current.node.span.count) {
            let value = position_frame(current.node.span.positions, current.next, width);
            let children = detach_shared_children(value, current.node.kind, offset, drop_payload);
            current.next += 1u64;
            if (children.first.span.count == 0u64) { continue; }

            push_shared_position_release(pending, depth, current);
            depth += 1u64;
            if (children.third.span.count != 0u64) {
                push_shared_position_release(pending, depth, SharedPositionRelease(children.third, 0u64, false));
                depth += 1u64;
            }
            if (children.second.span.count != 0u64) {
                push_shared_position_release(pending, depth, SharedPositionRelease(children.second, 0u64, false));
                depth += 1u64;
            }
            current = SharedPositionRelease(children.first, 0u64, false);
            descend = true;
            break;
        }
        if (descend) { continue; }

        if (current.owns_payload) {
            HeapFree(GetProcessHeap(), 0, shared_position_header(current.node.span.positions));
        }
        if (depth == 0u64) { break; }
        depth -= 1u64;
        let slot = position_frame(pending.data, depth, size_of<SharedPositionRelease>());
        current = unsafe_position<SharedPositionRelease>(slot);
    }
    release_position_frames(pending);
}

extern "C" void release_shared_positions(SharedPositionSpan positions, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    release_shared_nodes(position_tree(positions), unsafe_position<PresenceView>(layout), drop_payload);
}

extern "C" void release_shared_presence(address value, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    release_shared_nodes(presence_tree(value), unsafe_position<PresenceView>(layout), drop_payload);
}

void transfer_presence(address output, address source, usize width) on cpu {
    RtlMoveMemory(output, source, width);
    unsafe_position<PresenceTag>(source) = PresenceTag::None;
}

extern "C" address publish_presence(address value, address layout) on cpu {
    let view = unsafe_position<PresenceView>(layout);
    let result = allocate_shared_positions(view.width);
    transfer_presence(result, value, view.width);
    return result;
}

void clear_presence(address value, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    let tag = unsafe_position<PresenceTag>(value);
    if (tag != PresenceTag::Input && u32(tag) < u32(PresenceTag::Not)) { return; }
    let view = unsafe_position<PresenceView>(layout);
    let children = detach_shared_children(value, SharedNodeKind::Presence, view.payload_offset, drop_payload);
    release_shared_nodes(children.first, view, drop_payload);
    release_shared_nodes(children.second, view, drop_payload);
}

extern "C" void move_presence(address output, address source, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    if (address_bits(output) == address_bits(source)) { return; }
    // Reduction moves between the original mutable roots and scoped values.
    clear_presence(output, layout, drop_payload);
    let view = unsafe_position<PresenceView>(layout);
    transfer_presence(output, source, view.width);
}

extern "C" void write_truth(address output, u32 value, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    clear_presence(output, layout, drop_payload);
    unsafe_position<PresenceTag>(output) = value == 0 ? PresenceTag::None : PresenceTag::All;
}

extern "C" SavedIdentities selection_storage() on cpu {
    let empty = IdentityKey(IdentityKind::Register, 0, 0u64, 0u64, 0u64);
    return SavedIdentities(empty, empty);
}

extern "C" Selection save_selection(Selection value, address a, address b) on cpu {
    Selection saved = value;
    if (value.a.kind == 2) {
        RtlMoveMemory(a, value.a.identity, size_of<IdentityKey>());
        saved.a.identity = a;
    }
    if (value.b.kind == 2) {
        RtlMoveMemory(b, value.b.identity, size_of<IdentityKey>());
        saved.b.identity = b;
    }
    return saved;
}

extern "C" void write_comparison(address output, Selection value, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    // A selected operand can be borrowed from the slot being replaced.
    SavedIdentities storage = selection_storage();
    let saved = save_selection(value, address_of(storage.a), address_of(storage.b));
    clear_presence(output, layout, drop_payload);
    let view = unsafe_position<PresenceView>(layout);
    let positions = unsafe_position<PositionView>(view.positions);
    let payload = address_bits(output) + view.payload_offset;
    let first = payload + view.first_index_offset;
    unsafe_position<u8>(unsafe_address(payload)) = u8(saved.operation);
    write_index(unsafe_address(first), saved.a, positions);
    write_index(unsafe_address(first + positions.index_width), saved.b, positions);
    unsafe_position<PresenceTag>(output) = PresenceTag::Selected;
}

void store_shared_presence(address output, PresenceTag tag, PresenceBranches branches, PresenceView view) on cpu {
    let payload = unsafe_address(address_bits(output) + view.payload_offset);
    if (tag == PresenceTag::Not) { unsafe_position<address>(payload) = branches.first; }
    else { unsafe_position<PresenceBranches>(payload) = branches; }
    unsafe_position<PresenceTag>(output) = tag;
}

extern "C" void clone_presence_branches(address output, PresenceTag tag, PresenceBranches branches, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    retain_shared_positions(branches.first);
    if (tag != PresenceTag::Not) { retain_shared_positions(branches.second); }
    // The source may belong to the tree this output is about to release.
    clear_presence(output, layout, drop_payload);
    store_shared_presence(output, tag, branches, unsafe_position<PresenceView>(layout));
}

extern "C" void pair_presence(address left, address right, u32 any, address layout) on cpu {
    let a = publish_presence(left, layout);
    let b = publish_presence(right, layout);
    store_shared_presence(left, any == 0 ? PresenceTag::Both : PresenceTag::Either,
        PresenceBranches(a, b), unsafe_position<PresenceView>(layout));
}

extern "C" void wrap_not_presence(address value, address layout) on cpu {
    let child = publish_presence(value, layout);
    store_shared_presence(value, PresenceTag::Not, PresenceBranches(child, address()), unsafe_position<PresenceView>(layout));
}

void release_ownership_condition(address output, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    if (unsafe_position<u32>(output) == 3) {
        let view = unsafe_position<PresenceView>(layout);
        let payload = unsafe_address(address_bits(output) + view.ownership_payload_offset);
        release_shared_nodes(presence_tree(unsafe_position<address>(payload)), view, drop_payload);
    }
}

extern "C" void write_ownership_constant(address output, u32 kind, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    release_ownership_condition(output, layout, drop_payload);
    unsafe_position<u32>(output) = kind;
}

void store_ownership_condition(address output, address owner, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    release_ownership_condition(output, layout, drop_payload);
    let view = unsafe_position<PresenceView>(layout);
    let payload = unsafe_address(address_bits(output) + view.ownership_payload_offset);
    unsafe_position<address>(payload) = owner;
    unsafe_position<u32>(output) = 3;
}

extern "C" void conditional_ownership(address output, address value, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    store_ownership_condition(output, publish_presence(value, layout), layout, drop_payload);
}

extern "C" void clone_ownership(address output, address source, address layout,
    cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(drop_payload) {
    if (address_bits(output) == address_bits(source)) { return; }
    let kind = unsafe_position<u32>(source);
    if (kind != 3) { write_ownership_constant(output, kind, layout, drop_payload); return; }
    let view = unsafe_position<PresenceView>(layout);
    let payload = unsafe_address(address_bits(source) + view.ownership_payload_offset);
    let child = unsafe_position<address>(payload);
    retain_shared_positions(child);
    store_ownership_condition(output, child, layout, drop_payload);
}

struct DatasetPositionMapping {
    address context;
    u64 scope;
    bool scoped;
    bool descend;
    cfn<DatasetMappedLeaf,address,PositionNode> terminal;
};

extern "C" DatasetMappedLeaf dataset_element_leaf(address context, PositionNode shape) on cpu {
    let absent = address();
    if (shape.kind == 0 || shape.kind == 4 || shape.kind == 8) {
        return DatasetMappedLeaf(shape, absent, DatasetLeafAction::Unchanged);
    }
    let selected = unsafe_position<PositionIndex>(context);
    if (selected.kind != 0 && (shape.kind == 7 || shape.kind == 9)) {
        PositionNode rewrite = shape;
        rewrite.kind = shape.kind == 7 ? 8 : 9;
        rewrite.index = selected;
        return DatasetMappedLeaf(rewrite, absent, DatasetLeafAction::Rewrite);
    }
    return DatasetMappedLeaf(shape, absent, DatasetLeafAction::Rejected);
}

address map_dataset_positions(address value, DatasetPositionMapping mapping, Host host,
    DatasetPositionCleanup cleanup) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.fresh_vector) requires nonzero(host.push_vector)
    requires nonzero(host.transfer) requires nonzero(host.clone_position)
    requires nonzero(cleanup.position) requires nonzero(cleanup.vector)
    requires nonzero(mapping.terminal) {
    let absent = address();
    PositionFrames frames = PositionFrames(absent, 0u64);
    usize depth = 0u64;
    address current = value;
    address result = absent;
    while (true) {
        PositionNode shape = inspect_position(current,host.positions);
        if (mapping.descend && (shape.kind == 10 || shape.kind == 11 || shape.kind == 12)) {
            address partial = shape.kind == 10 ? host.fresh_vector() : absent;
            if (shape.kind == 10 && shape.count == 0u64) {
                result = make_position(shape, absent, absent, partial,host);
            } else {
                push_dataset_frame(frames, depth, DatasetFrame(current, shape, 0u64, partial));
                depth += 1u64;
                current = position_child(current, 0u64,host.positions);
                continue;
            }
        } else {
            DatasetMappedLeaf leaf = DatasetMappedLeaf(shape, absent, DatasetLeafAction::Unchanged);
            if (!mapping.scoped || ((shape.kind == 7 || shape.kind == 8) && shape.owner == mapping.scope)) {
                leaf = mapping.terminal(mapping.context, shape);
            }
            if (leaf.action == DatasetLeafAction::Unchanged) {
                // The owned Rust input can be returned directly when its root needs no projection.
                if (mapping.scoped && depth == 0u64) { return absent; }
                result = host.clone_position(current);
            } else if (leaf.action == DatasetLeafAction::Rewrite) {
                result = make_position(leaf.shape, absent, absent, absent,host);
            } else {
                result = leaf.position;
            }
        }

        // A frame holds only children which have returned and still belong to this node.
        while (depth != 0u64) {
            address top = position_frame(frames.data, depth - 1u64, size_of<DatasetFrame>());
            DatasetFrame frame = unsafe_position<DatasetFrame>(top);
            if (result == absent) {
                if (frame.shape.kind == 10) { cleanup.vector(frame.partial); }
                else if (frame.child != 0u64) { cleanup.position(frame.partial); }
            } else if (frame.shape.kind == 10) {
                host.push_vector(frame.partial, result);
                usize next = frame.child + 1u64;
                if (next < frame.shape.count) {
                    unsafe_position<DatasetFrame>(top).child = next;
                    current = position_child(frame.source, next,host.positions);
                    break;
                }
                result = make_position(frame.shape, absent, absent, frame.partial,host);
            } else if (frame.child == 0u64) {
                unsafe_position<DatasetFrame>(top).partial = result;
                unsafe_position<DatasetFrame>(top).child = 1u64;
                current = position_child(frame.source, 1u64,host.positions);
                break;
            } else {
                address left = frame.partial;
                address right = result;
                u32 choice = frame.shape.kind == 11
                    ? select(frame.shape.condition, left, right, host.equal)
                    : both(left, right, host.equal);
                if (choice == 0) {
                    cleanup.position(right);
                    result = left;
                } else if (choice == 1) {
                    cleanup.position(left);
                } else {
                    result = make_position(frame.shape, left, right, absent,host);
                }
            }
            depth -= 1u64;
        }
        if (depth == 0u64) { break; }
    }
    release_position_frames(frames);
    return result;
}

extern "C" address dataset_position(address value, PositionIndex selected, Host host,
    DatasetPositionCleanup cleanup) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.fresh_vector) requires nonzero(host.push_vector)
    requires nonzero(host.transfer) requires nonzero(host.clone_position)
    requires nonzero(cleanup.position) requires nonzero(cleanup.vector) {
    let mapping = DatasetPositionMapping(address_of(selected), 0u64, false, selected.kind != 0,
        c_function(dataset_element_leaf));
    return map_dataset_positions(value, mapping, host, cleanup);
}

extern "C" address dataset_output_position(address value, DatasetOutputMapping output, Host host,
    DatasetPositionCleanup cleanup) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.fresh_vector) requires nonzero(host.push_vector)
    requires nonzero(host.transfer) requires nonzero(host.clone_position)
    requires nonzero(cleanup.position) requires nonzero(cleanup.vector)
    requires nonzero(output.field) {
    let mapping = DatasetPositionMapping(output.context, output.scope, true, true, output.field);
    return map_dataset_positions(value, mapping, host, cleanup);
}

extern "C" u32 ready(address value,address known,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.field_coverage)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator) { return initialized(original(value),unconditional(known),host) ? 1 : 0;}
bool visit_missing_read_position(address value, address output, InitializationReadMode mode,
    Host host, InitializationReadHost read) on cpu
    requires nonzero(read.input) requires nonzero(read.emit) {
    let shape = inspect_position(value,host.positions);
    if (shape.kind == 10 || shape.kind == 11 || shape.kind == 12) {
        u64 slot = 0u64;
        while (slot < shape.count) {
            if (!visit_missing_read_position(position_child(value, slot,host.positions), output, mode, host, read)) {
                return false;
            }
            slot += 1u64;
        }
        return true;
    }
    if (mode == InitializationReadMode::Complete) {
        return shape.kind == 0 || (shape.kind == 2 && read.input(value) != 0);
    }
    if (shape.kind == 2 || shape.kind == 9) {
        read.emit(output, value);
    }
    return true;
}

extern "C" u32 initialization_read(InitializationReadSpan positions, address known, address output,
    InitializationReadMode mode, Host host, InitializationReadHost read) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains) requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element) requires nonzero(host.contains_input)
    requires nonzero(host.field_coverage) requires nonzero(host.iterate)
    requires nonzero(host.next) requires nonzero(host.drop_iterator)
    requires nonzero(read.input) requires nonzero(read.emit) {
    u32 missing = 0;
    usize slot = 0u64;
    while (slot < positions.count) {
        let value = unsafe_address(address_bits(positions.positions) + slot * positions.stride);
        if (ready(value, known, host) == 0) {
            missing = 1;
            if (!visit_missing_read_position(value, output, mode, host, read)) {
                return 0;
            }
        }
        slot += 1u64;
    }
    return mode == InitializationReadMode::Complete ? 1 : missing;
}

extern "C" u32 word_ready(address value,PositionIndex selected,u32 field,address known,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.field_coverage)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator) {
    return initialized(Projection(value,2,selected,field),unconditional(known),host) ? 1 : 0;
}
extern "C" u32 prefix_ready(address value,u32 length,u32 field,address known,Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.field_coverage)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator) { return prefix(value,length,field,known,host) ? 1 : 0;}
extern "C" u32 uses_scope(address value,u64 owner,Host host) on cpu
    { return scope(value,owner,host) ? 1 : 0;}
address intersect(address a, address b, Host host) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.field_coverage)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(host.fresh_set)
    requires nonzero(host.insert_set) {
    address result = host.fresh_set();
    u32 side = 0;
    while (side < 2) {
        // Preserve the first set's representative of keys present in both.
        address iterator = side == 0
            ? host.iterate(a, unsafe_address(0u64))
            : host.iterate(b, a);
        address other = side == 0 ? b : a;
        while (true) {
            PositionItem item = host.next(iterator);
            if (item.present == 0) { break; }
            if (initialized(original(item.node),unconditional(other),host)) {
                host.insert_set(result, item.node);
            }
        }
        host.drop_iterator(iterator);
        side += 1;
    }
    return result;
}

extern "C" address merge_initialization(address exits, usize count, usize condition_count,
    Host host, InitializationHost initialization) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.field_coverage)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(host.fresh_set)
    requires nonzero(host.insert_set)
    requires nonzero(initialization.positions)
    requires nonzero(initialization.retain_conditional)
    requires nonzero(initialization.append_conditional)
    requires nonzero(initialization.drop_positions) {
    address common = intersect(initialization.positions(exits, 0u64),
        initialization.positions(exits, 1u64), host);
    usize i = 2u64;
    while (i < count) {
        address previous = common;
        common = intersect(previous, initialization.positions(exits, i), host);
        initialization.drop_positions(previous);
        i += 1u64;
    }

    // Each exit must subtract the same unconditional result before any
    // conditional positions are added to it.
    i = 0u64;
    while (i < condition_count) {
        initialization.retain_conditional(exits, i, common);
        i += 1u64;
    }
    i = 0u64;
    while (i < condition_count) {
        initialization.append_conditional(exits, i, common);
        i += 1u64;
    }
    return common;
}

extern "C" void loop_field_initialization(address context, address output, usize rows, usize states,
    PositionIndex selected, Host host, LoopFieldHost exit) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.field_coverage)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(host.fresh_vector)
    requires nonzero(host.push_vector)
    requires nonzero(host.transfer)
    requires nonzero(host.clone_position)
    requires nonzero(exit.row)
    requires nonzero(exit.edge)
    requires nonzero(exit.publish) {
    PositionIndex whole = absent_index();
    usize row_index = 0u64;
    while (row_index < rows) {
        LoopFieldRow row = exit.row(context, row_index);
        usize field = 0u64;
        while (field < row.count) {
            u32 offset = unsafe_position<u32>(unsafe_address(address_bits(row.words) + field * 4u64));
            usize edge = 0u64;
            while (edge < states) {
                LoopFieldState state = exit.edge(context, edge);
                if (!initialized(Projection(row.position,2,selected,offset),state,host)) { break; }
                edge += 1u64;
            }
            if (edge == states) {
                exit.publish(output, materialize(Projection(row.position,2,whole, offset), host));
            }
            field += 1u64;
        }
        row_index += 1u64;
    }
}

extern "C" void array_initialization(address context, address output, usize count, ArrayRange range,
    PositionIndex selected, Host host, ArrayExitHost exits) on cpu
    requires nonzero(host.equal)
    requires nonzero(host.presence_equal)
    requires nonzero(host.presence_uses_index)
    requires nonzero(host.contains)
    requires nonzero(host.contains_parameter)
    requires nonzero(host.contains_element)
    requires nonzero(host.contains_input)
    requires nonzero(host.field_coverage)
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(exits.next)
    requires nonzero(exits.state)
    requires nonzero(host.insert_set) {
    while (true) {
        PositionItem item = exits.next(context);
        if (item.present == 0) { break; }
        PositionNode shape = inspect_position(item.node,host.positions);
        bool whole = range.nonempty != 0 && !uses_index(item.node, selected, host);
        bool elements = range.begin < range.limit && shape.kind == 10
            && u64(range.limit) <= shape.count && compare_position_index(shape.index, selected) == 0;
        if (!whole && !elements) { continue; }

        usize at = 0u64;
        while (at < count) {
            ArrayState state = exits.state(context, at, item.node);
            bool ready = address_bits(state.known) == 0u64 ? state.ready != 0
                : initialized(original(item.node),unconditional(state.known),host);
            if (!ready) { break; }
            at += 1u64;
        }
        if (at != count) { continue; }
        if (whole) { host.insert_set(output, item.node); }
        if (elements) {
            for (index in range.begin..range.limit) {
                host.insert_set(output, position_child(item.node, u64(index), host.positions));
            }
        }
    }
}


bool same_indexed_positions(address left, address right, u64 count, Host host) on cpu
    requires nonzero(host.equal) {
    u64 index = 0u64;
    while (index < count) {
        if (host.equal(position_child(left,index,host.positions),position_child(right,index,host.positions)) == 0) {
            return false;
        }
        index += 1u64;
    }
    return true;
}

address output_position_overlap(address left, address right, OutputInitializationHost host) on cpu
    requires nonzero(host.positions.equal)
    requires nonzero(host.presence.truth) requires nonzero(host.presence.copy) requires nonzero(host.presence.compare)
    requires nonzero(host.presence.selection) requires nonzero(host.presence.combine)
    requires nonzero(host.presence.negate) requires nonzero(host.presence.release) {
    if (host.positions.equal(left,right) != 0) { return host.presence.truth(1); }

    let a = inspect_position(left,host.positions.positions);
    let b = inspect_position(right,host.positions.positions);
    if (a.kind == 7 && b.kind == 8 && a.owner == b.owner && a.word == b.word) {
        return host.presence.truth(1);
    }
    if (a.kind == 10 && b.kind == 10 && a.count == b.count && same_indexed_positions(left,right,a.count,host.positions)) {
        return host.presence.compare(host.context,a.index,b.index);
    }

    if (a.kind == 10 || b.kind == 10) {
        let indexed = a.kind == 10 ? left : right;
        let other = a.kind == 10 ? right : left;
        let shape = a.kind == 10 ? a : b;
        address result = host.presence.truth(0);
        u64 index = 0u64;
        while (index < shape.count) {
            let covered = output_position_overlap(position_child(indexed,index,host.positions.positions),other,host);
            if (covered == address()) {
                host.presence.release(result);
                return address();
            }
            let selected = host.presence.selection(shape.index,u32(index));
            result = host.presence.combine(result,host.presence.combine(selected,covered,0),1);
            index += 1u64;
        }
        return result;
    }

    if (a.kind == 11 || b.kind == 11 || a.kind == 12 || b.kind == 12) {
        // A conditional governs each branch before a pair contributes both.
        let from_left = a.kind == 11 || (b.kind != 11 && a.kind == 12);
        let branch = from_left ? left : right;
        let other = from_left ? right : left;
        let shape = from_left ? a : b;
        let yes = output_position_overlap(position_child(branch,0u64,host.positions.positions),other,host);
        if (yes == address()) { return address(); }
        let no = output_position_overlap(position_child(branch,1u64,host.positions.positions),other,host);
        if (no == address()) {
            host.presence.release(yes);
            return address();
        }
        if (shape.kind == 12) { return host.presence.combine(yes,no,1); }
        let when = host.presence.copy(shape.condition);
        let otherwise = host.presence.negate(host.presence.copy(shape.condition));
        return host.presence.combine(host.presence.combine(when,yes,0),host.presence.combine(otherwise,no,0),1);
    }
    return host.presence.truth(0);
}

address output_position_writes(address value, SharedPositionSpan writes, OutputInitializationHost host) on cpu
    requires nonzero(host.positions.equal)
    requires nonzero(host.presence.truth) requires nonzero(host.presence.copy) requires nonzero(host.presence.compare)
    requires nonzero(host.presence.selection) requires nonzero(host.presence.combine)
    requires nonzero(host.presence.negate) requires nonzero(host.presence.release) {
    address covered = host.presence.truth(0);
    usize index = 0u64;
    while (index < writes.count) {
        let write = position_frame(writes.positions,index,host.positions.positions.stride);
        let overlap = output_position_overlap(write,value,host);
        if (overlap == address()) {
            host.presence.release(covered);
            return address();
        }
        covered = host.presence.combine(covered,overlap,1);
        index += 1u64;
    }
    return covered;
}

address initialized_output(Host host) on cpu requires nonzero(host.transfer) {
    let shape = PositionNode(0,0u64,0u64,0u64,absent_index(),address(),0u64);
    return make_position(shape,address(),address(),address(),host);
}

address revoke_output_position(address value, SharedPositionSpan writes, OutputInitializationHost host) on cpu
    requires nonzero(host.positions.equal)
    requires nonzero(host.positions.transfer) requires nonzero(host.positions.clone_position)
    requires nonzero(host.presence.truth) requires nonzero(host.presence.copy) requires nonzero(host.presence.compare)
    requires nonzero(host.presence.selection) requires nonzero(host.presence.combine)
    requires nonzero(host.presence.negate) requires nonzero(host.presence.release)
    requires nonzero(host.select_position) requires nonzero(host.join_positions) requires nonzero(host.release_position)
    requires nonzero(host.parts) requires nonzero(host.part) requires nonzero(host.publish_part)
    requires nonzero(host.release_part) {
    let shape = inspect_position(value,host.positions.positions);
    if (shape.kind == 11 || shape.kind == 12) {
        let first = revoke_output_position(position_child(value,0u64,host.positions.positions),writes,host);
        if (first == address()) { return address(); }
        let second = revoke_output_position(position_child(value,1u64,host.positions.positions),writes,host);
        if (second == address()) {
            host.release_position(first);
            return address();
        }
        if (shape.kind == 11) { return host.select_position(shape.condition,first,second); }
        return host.join_positions(first,second);
    }

    if (shape.kind == 3) {
        let parts = host.parts(position_payload(value,host.positions.positions));
        if (parts.fact != address()) {
            address surviving = initialized_output(host.positions);
            usize index = 0u64;
            while (index < parts.count) {
                let part = host.part(host.context,parts.fact,parts.origin,index);
                address retained = address();
                if (part.position != address()) {
                    let covered = output_position_writes(part.position,writes,host);
                    if (covered == address()) {
                        host.release_part(part.owner);
                        host.release_position(surviving);
                        return address();
                    }
                    retained = host.presence.negate(covered);
                }
                let published = host.publish_part(part.owner,retained);
                if (published != address()) { surviving = host.join_positions(surviving,published); }
                index += 1u64;
            }
            return surviving;
        }
    }

    let covered = output_position_writes(value,writes,host);
    if (covered == address()) { return address(); }
    let remaining = host.select_position(covered,initialized_output(host.positions),host.positions.clone_position(value));
    host.presence.release(covered);
    return remaining;
}

extern "C" void forget_output_initialization(address previous, SharedPositionSpan writes, OutputInitializationHost host) on cpu
    requires nonzero(host.positions.equal) requires nonzero(host.positions.iterate)
    requires nonzero(host.positions.next) requires nonzero(host.positions.drop_iterator)
    requires nonzero(host.positions.transfer) requires nonzero(host.positions.clone_position)
    requires nonzero(host.presence.truth) requires nonzero(host.presence.copy) requires nonzero(host.presence.compare)
    requires nonzero(host.presence.selection) requires nonzero(host.presence.combine)
    requires nonzero(host.presence.negate) requires nonzero(host.presence.release)
    requires nonzero(host.select_position) requires nonzero(host.join_positions) requires nonzero(host.release_position)
    requires nonzero(host.parts) requires nonzero(host.part) requires nonzero(host.publish_part)
    requires nonzero(host.release_part) requires nonzero(host.publish_position) {
    let iterator = host.positions.iterate(previous,address());
    while (true) {
        let item = host.positions.next(iterator);
        if (item.present == 0) { break; }
        let position = revoke_output_position(item.node,writes,host);
        if (position == address()) { break; }
        host.publish_position(host.context,position);
    }
    host.positions.drop_iterator(iterator);
}

bool initialization_matches(PositionNode position, InitializationFilter filter) on cpu {
    if (filter.kind == 0) { return position.kind == 2 || position.kind == 3; }
    if (position.owner != filter.owner || position.word != filter.word) { return false; }
    if (filter.kind == 7) { return position.kind == 7; }
    if (filter.kind == 8) { return position.kind == 7 || position.kind == 8; }
    return position.kind == 9 && position.member == filter.member
        && (filter.indexed != 0 || position.index.kind == 0);
}
bool visit_effect(address position, address context, InitializationFilter filter, Host host, InitializationEffectsHost sink) on cpu
    requires nonzero(sink.enter)
    requires nonzero(sink.leave)
    requires nonzero(sink.effect) {
    PositionNode shape = inspect_position(position,host.positions);
    if (initialization_matches(shape, filter)) { return sink.effect(context, position, shape.index) != 0; }
    if (shape.kind == 10 || shape.kind == 11 || shape.kind == 12) {
        bool branches = shape.kind != 12;
        u64 at = 0u64;
        while (at < shape.count) {
            if (branches) { sink.enter(context, shape, at); }
            bool done = visit_effect(position_child(position, at,host.positions), context, filter, host, sink);
            if (branches) { sink.leave(context); }
            if (done) { return true; }
            at += 1u64;
        }
    }
    return false;
}

extern "C" u32 visit_initialization_position(address position, address context,
    InitializationFilter filter, Host host, InitializationEffectsHost sink) on cpu
    requires nonzero(sink.enter)
    requires nonzero(sink.leave)
    requires nonzero(sink.effect) {
    return visit_effect(position,context,filter,host,sink) ? 1 : 0;
}
extern "C" u32 visit_initialization_effects(address initialized, address context,
    InitializationFilter filter, Host host, InitializationEffectsHost sink) on cpu
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(sink.enter)
    requires nonzero(sink.leave)
    requires nonzero(sink.effect) {
    address iterator = host.iterate(initialized, unsafe_address(0u64));
    bool done = false;
    while (true) {
        PositionItem item = host.next(iterator);
        if (item.present == 0) { break; }
        done = visit_effect(item.node, context, filter, host, sink);
        if (done) { break; }
    }
    host.drop_iterator(iterator);
    return done ? 1 : 0;
}


extern "C" void resolve_position(address value,address context,ResolutionHost resolver) on cpu
    requires nonzero(resolver.equal)
    requires nonzero(resolver.truth)
    requires nonzero(resolver.assume)
    requires nonzero(resolver.leave)
    requires nonzero(resolver.mark)
    requires nonzero(resolver.query_choice)
    requires nonzero(resolver.assume_choice)
    requires nonzero(resolver.release_choices)
    requires nonzero(resolver.emit)
    requires nonzero(resolver.pair)
    requires nonzero(resolver.finish_pair)
    requires nonzero(resolver.result)
    requires nonzero(resolver.finish_indexed) {
    PositionNode shape=inspect_position(value,resolver.positions);
    if(shape.kind==11){
        u32 truth=resolver.truth(context,shape.condition);
        if(truth!=2){
            resolve_position(position_child(value,truth==1 ? 0u64 : 1u64,resolver.positions),context,resolver);
            return;
        }
        resolver.assume(context,shape.condition,0);
        resolve_position(position_child(value,0u64,resolver.positions),context,resolver);
        resolver.leave(context);
        resolver.assume(context,shape.condition,1);
        resolve_position(position_child(value,1u64,resolver.positions),context,resolver);
        resolver.leave(context);
        ResolutionPair pair=resolver.pair(context);
        resolver.finish_pair(context,value,select(shape.condition,pair.left,pair.right,resolver.equal));
        return;
    }
    if(shape.kind==12){
        resolve_position(position_child(value,0u64,resolver.positions),context,resolver);
        resolve_position(position_child(value,1u64,resolver.positions),context,resolver);
        ResolutionPair pair=resolver.pair(context);
        resolver.finish_pair(context,value,both(pair.left,pair.right,resolver.equal));
        return;
    }
    if(shape.kind!=10){
        resolver.emit(context,value);
        return;
    }

    // A proven index supersedes every unresolved candidate in this same selection.
    ResolutionBase base=resolver.mark(context);
    u64 at=0u64;
    while(at<shape.count){
        if(resolver.query_choice(context,shape.index,at)==1){
            resolver.release_choices(context,base.choices);
            resolve_position(position_child(value,at,resolver.positions),context,resolver);
            return;
        }
        at+=1u64;
    }
    at=0u64;
    while(at<shape.count){
        if(resolver.assume_choice(context,base.choices+at)!=0){
            resolve_position(position_child(value,at,resolver.positions),context,resolver);
            resolver.leave(context);
        }else{
            resolver.emit(context,unsafe_address(0u64));
        }
        at+=1u64;
    }
    resolver.release_choices(context,base.choices);
    address first=resolver.result(context,base.results);
    at=1u64;
    while(at<shape.count){
        if(resolver.equal(first,resolver.result(context,base.results+at))==0){
            resolver.finish_indexed(context,shape.index,base.results,0);
            return;
        }
        at+=1u64;
    }
    resolver.finish_indexed(context,shape.index,base.results,1);
}

extern "C" void owned_position_leaves(address value,address output,PositionView view,
    cfn<void,address,address> add) on cpu requires nonzero(add) {
    let node=inspect_position(value,view);
    if(node.kind!=10){add(output,value);return;}
    u64 at=0u64;
    while(at<node.count){
        owned_position_leaves(position_child(value,at,view),output,view,add);
        at+=1u64;
    }
}
