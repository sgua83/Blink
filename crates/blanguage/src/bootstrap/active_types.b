module bootstrap.active_types;
import bootstrap.ordered_tree;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output, address input, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

struct ActiveKey { TypeIdentity kind; NameBytes name; };
struct ActiveCell { OrderedNode node; ActiveKey key; };

extern "C" i32 compare_key(address left, address right) on cpu {
    let a = unsafe_position<ActiveKey>(left);
    let b = unsafe_position<ActiveKey>(right);
    if (a.kind != b.kind) { return u32(a.kind) < u32(b.kind) ? i32(-1) : i32(1); }
    return compare_name(a.name, b.name);
}

bool enter_type(address active, TypeIdentity kind, NameBytes name) on cpu {
    let key = ActiveKey(kind, name);
    let stride = size_of<ActiveCell>();
    let place = ordered_tree_seek(active, stride, address_of(key), c_function(compare_key));
    if (place.entry != address()) { return false; }

    let bytes = HeapAlloc(GetProcessHeap(), 0, name.length);
    if (bytes == address()) { abort(); }
    RtlMoveMemory(bytes, name.bytes, name.length);
    let entry = ordered_tree_insert_slot(active, stride, place.parent, place.order);
    unsafe_position<ActiveKey>(entry) = ActiveKey(kind, NameBytes(bytes, name.length));
    return true;
}

void leave_type(address active, TypeIdentity kind, NameBytes name) on cpu {
    let key = ActiveKey(kind, name);
    let stride = size_of<ActiveCell>();
    let place = ordered_tree_seek(active, stride, address_of(key), c_function(compare_key));
    HeapFree(GetProcessHeap(), 0, unsafe_position<ActiveKey>(place.entry).name.bytes);
    ordered_tree_erase_slot(active, stride, place.entry);
}

extern "C" void release_types(address active) on cpu {
    let heap = GetProcessHeap();
    let stride = size_of<ActiveCell>();
    FactCursor cursor = ordered_tree_cursor(active, stride);
    address entry = ordered_tree_step(active, stride, address_of(cursor), 0);
    while (entry != address()) {
        HeapFree(heap, 0, unsafe_position<ActiveKey>(entry).name.bytes);
        entry = ordered_tree_step(active, stride, address_of(cursor), 0);
    }
    fact_tree_clear(active);
}

struct MemberCell { OrderedNode node; MemberKey key; };

extern "C" i32 compare_member(address left, address right) on cpu {
    let a = unsafe_position<MemberKey>(left);
    let b = unsafe_position<MemberKey>(right);
    if (a.kind != b.kind) { return i32(u32(a.kind)) - i32(u32(b.kind)); }
    if (a.kind == MemberKind::Name) { return compare_name(a.name, b.name); }
    return i32(a.tag > b.tag) - i32(a.tag < b.tag);
}

bool enter_member(address members, MemberKey key) on cpu {
    let stride = size_of<MemberCell>();
    let place = ordered_tree_seek(members, stride, address_of(key), c_function(compare_member));
    if (place.entry != address()) { return false; }
    let entry = ordered_tree_insert_slot(members, stride, place.parent, place.order);
    unsafe_position<MemberKey>(entry) = key;
    return true;
}
