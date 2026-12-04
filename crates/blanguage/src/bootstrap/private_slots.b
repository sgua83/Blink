module bootstrap.private_slots;
import codec.ir_dataflow;
import bootstrap.ordered_tree;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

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

Span private_snapshot(address slots) on cpu {
    let count = unsafe_position<OrderedTree>(slots).count;
    if (count == 0u64) { return Span(address(), 0u64, size_of<TilePrivateKey>()); }
    let output = HeapAlloc(GetProcessHeap(), 0, count * size_of<TilePrivateKey>());
    if (output == address()) { abort(); }
    FactCursor cursor = live_cursor(slots);
    address key = live_next(slots,address_of(cursor));
    usize index = 0u64;
    while (key != address()) {
        let slot = unsafe_address(address_bits(output) + index * size_of<TilePrivateKey>());
        unsafe_position<TilePrivateKey>(slot) = unsafe_position<TilePrivateKey>(key);
        index += 1u64;
        key = live_next(slots,address_of(cursor));
    }
    return Span(output, count, size_of<TilePrivateKey>());
}

extern "C" void release_private_snapshot(Span snapshot) on cpu {
    if (snapshot.data != address()) { HeapFree(GetProcessHeap(), 0, snapshot.data); }
}

bool live_has(address slots,TilePrivateSpace space,usize index) on cpu {
    return live_place(slots,TilePrivateKey(space,index)).entry != address();
}

TilePrivateKey tile_private_at(Span slots,usize index) on cpu {
    let address_at=unsafe_address(address_bits(slots.data)+index*u64(slots.stride));
    return unsafe_position<TilePrivateKey>(address_at);
}
