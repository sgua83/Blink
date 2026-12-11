module bootstrap.capture_inputs;
import blink.windows.memory;
import blink.windows.native_rows;
import blink.windows.system;
import bootstrap.names;
import bootstrap.declarations;
import bootstrap.ordered_tree;
import bootstrap.module_load;

const u32 CAPTURE_OUT_OF_MEMORY=8;
const u64 NO_CAPTURE_PROVIDER=18446744073709551615u64;

extern "C" void discard_capture_value(address value) on cpu {}

address ci_at(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

void ci_ensure_arena(inout Rows buf, u64 needed) on cpu {
    if (needed <= buf.capacity) { return; }
    u64 cap = buf.capacity;
    if (cap == 0u64) { cap = 256u64; }
    while (cap < needed) {
        if (cap > 0x7fffffffffffffffu64) { abort_memory(); }
        cap = cap * 2u64;
    }
    address next = address_bits(buf.data) == 0u64 ? alloc_bytes(cap) : realloc_bytes(buf.data, cap);
    if (next == address()) { abort_memory(); }
    buf.data = next;
    buf.capacity = cap;
}

u64 ci_append_bytes(inout Rows buf, NameBytes src) on cpu {
    u64 off = buf.count;
    if (src.length == 0u64) { return off; }
    if (src.length > 0xffffffffffffffffu64 - off) { abort_memory(); }
    ci_ensure_arena(buf, off + src.length);
    copy_bytes(ci_at(buf.data, off), src.bytes, src.length);
    buf.count = off + src.length;
    return off;
}

NameBytes ci_slice(Rows arena, u64 off, u64 len) on cpu {
    if (len == 0u64) { return NameBytes(address(), 0u64); }
    return NameBytes(ci_at(arena.data, off), len);
}

struct SelectedRow { u64 name_off; u64 name_len; u64 path_off; u64 path_len; };
struct SelectedCell { OrderedNode node; SelectedRow row; };

struct FileRow { u64 path_off; u64 path_len; FileSlots slots; };
struct FileCell { OrderedNode node; FileRow row; };

struct IfaceRow { u64 name_off; u64 name_len; u64 text_off; u64 text_len; u64 slot; };
struct IfaceCell { OrderedNode node; IfaceRow row; };

struct InterfaceTable { OrderedTree tree; Rows arena; };

struct CaptureStore {
    Rows arena;
    u64 library_off;
    u64 library_len;
    u32 has_library;
    u32 reserved;
    OrderedTree selected;
    OrderedTree files;
    InterfaceTable parsed;
    Rows units;
};

OrderedPlace seek_selected(address store, NameBytes key) on cpu {
    OrderedTree tree = unsafe_position<CaptureStore>(store).selected;
    Rows arena = unsafe_position<CaptureStore>(store).arena;
    u64 stride = size_of<SelectedCell>();
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        address node_addr = ci_at(tree.records, (current - 1u64) * stride);
        address slot = ci_at(node_addr, size_of<OrderedNode>());
        SelectedRow row = unsafe_position<SelectedRow>(slot);
        order = compare_name(key, ci_slice(arena, row.name_off, row.name_len));
        if (order == i32(0)) { return OrderedPlace(slot, parent, i32(0)); }
        parent = current;
        OrderedNode node = unsafe_position<OrderedNode>(node_addr);
        current = order < i32(0) ? node.left : node.right;
    }
    return OrderedPlace(address(), parent, order);
}

OrderedPlace seek_file(address store, NameBytes header_path) on cpu {
    OrderedTree tree = unsafe_position<CaptureStore>(store).files;
    Rows arena = unsafe_position<CaptureStore>(store).arena;
    u64 stride = size_of<FileCell>();
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        address node_addr = ci_at(tree.records, (current - 1u64) * stride);
        address slot = ci_at(node_addr, size_of<OrderedNode>());
        FileRow row = unsafe_position<FileRow>(slot);
        order = compare_name(header_path, ci_slice(arena, row.path_off, row.path_len));
        if (order == i32(0)) { return OrderedPlace(slot, parent, i32(0)); }
        parent = current;
        OrderedNode node = unsafe_position<OrderedNode>(node_addr);
        current = order < i32(0) ? node.left : node.right;
    }
    return OrderedPlace(address(), parent, order);
}

OrderedPlace seek_iface(address table, NameBytes name, NameBytes text) on cpu {
    OrderedTree tree = unsafe_position<InterfaceTable>(table).tree;
    Rows arena = unsafe_position<InterfaceTable>(table).arena;
    u64 stride = size_of<IfaceCell>();
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        address node_addr = ci_at(tree.records, (current - 1u64) * stride);
        address slot = ci_at(node_addr, size_of<OrderedNode>());
        IfaceRow row = unsafe_position<IfaceRow>(slot);
        order = compare_name(name, ci_slice(arena, row.name_off, row.name_len));
        if (order == i32(0)) {
            order = compare_name(text, ci_slice(arena, row.text_off, row.text_len));
        }
        if (order == i32(0)) { return OrderedPlace(slot, parent, i32(0)); }
        parent = current;
        OrderedNode node = unsafe_position<OrderedNode>(node_addr);
        current = order < i32(0) ? node.left : node.right;
    }
    return OrderedPlace(address(), parent, order);
}

u64 iface_table_find(address table, NameBytes name, NameBytes text) on cpu {
    if (table == address()) { return 0u64; }
    OrderedPlace place = seek_iface(table, name, text);
    if (place.entry == address()) { return 0u64; }
    return unsafe_position<IfaceRow>(place.entry).slot;
}

void iface_table_put(address table, NameBytes name, NameBytes text, u64 value) on cpu {
    OrderedPlace place = seek_iface(table, name, text);
    if (place.entry != address()) {
        unsafe_position<IfaceRow>(place.entry).slot = value;
        return;
    }
    Rows arena = unsafe_position<InterfaceTable>(table).arena;
    u64 name_off = ci_append_bytes(arena, name);
    u64 text_off = ci_append_bytes(arena, text);
    unsafe_position<InterfaceTable>(table).arena = arena;
    address slot = ordered_tree_insert_slot(
        address_of(unsafe_position<InterfaceTable>(table).tree), size_of<IfaceCell>(), place.parent, place.order
    );
    unsafe_position<IfaceRow>(slot) = IfaceRow(name_off, name.length, text_off, text.length, value);
}

extern "C" address capture_store_create(NameBytes library) on cpu {
    address mem = alloc_zeroed(size_of<CaptureStore>());
    if (mem == address()) { abort_memory(); }
    if (library.bytes != address()) {
        Rows arena = empty_rows();
        u64 off = ci_append_bytes(arena, library);
        unsafe_position<CaptureStore>(mem).arena = arena;
        unsafe_position<CaptureStore>(mem).library_off = off;
        unsafe_position<CaptureStore>(mem).library_len = library.length;
        unsafe_position<CaptureStore>(mem).has_library = 1;
    }
    return mem;
}

void ci_ensure_units(inout Rows units, u64 needed) on cpu {
    if (needed <= units.capacity) { return; }
    u64 cap = units.capacity == 0u64 ? 8u64 : units.capacity;
    while (cap < needed) {
        if (cap > 0x7fffffffffffffffu64) { abort_memory(); }
        cap = cap * 2u64;
    }
    u64 stride = size_of<InterfaceTable>();
    if (cap > 0xffffffffffffffffu64 / stride) { abort_memory(); }
    address next = address_bits(units.data) == 0u64 ? alloc_bytes(cap * stride) : realloc_bytes(units.data, cap * stride);
    if (next == address()) { abort_memory(); }
    units.data = next;
    units.capacity = cap;
}

u64 capture_store_alloc_unit(address store) on cpu {
    Rows units = unsafe_position<CaptureStore>(store).units;
    u64 idx = units.count;
    ci_ensure_units(units, idx + 1u64);
    unsafe_position<InterfaceTable>(ci_at(units.data, idx * size_of<InterfaceTable>())) =
        InterfaceTable(OrderedTree(address(), 0u64, 0u64, 0u64), empty_rows());
    units.count = idx + 1u64;
    unsafe_position<CaptureStore>(store).units = units;
    return idx + 1u64;
}

address capture_store_unit_table(address store, u64 unit_id) on cpu {
    if (store == address() || unit_id == 0u64) { return address(); }
    Rows units = unsafe_position<CaptureStore>(store).units;
    if (unit_id > units.count) { return address(); }
    return ci_at(units.data, (unit_id - 1u64) * size_of<InterfaceTable>());
}

extern "C" void capture_store_release(address store) on cpu {
    if (store == address()) { return; }
    Rows units = unsafe_position<CaptureStore>(store).units;
    u64 i = 0u64;
    while (i < units.count) {
        address tbl = ci_at(units.data, i * size_of<InterfaceTable>());
        fact_tree_clear(address_of(unsafe_position<InterfaceTable>(tbl).tree));
        free_bytes(unsafe_position<InterfaceTable>(tbl).arena.data);
        i += 1u64;
    }
    free_bytes(units.data);
    fact_tree_clear(address_of(unsafe_position<CaptureStore>(store).selected));
    fact_tree_clear(address_of(unsafe_position<CaptureStore>(store).files));
    fact_tree_clear(address_of(unsafe_position<CaptureStore>(store).parsed.tree));
    free_bytes(unsafe_position<CaptureStore>(store).parsed.arena.data);
    free_bytes(unsafe_position<CaptureStore>(store).arena.data);
    free_bytes(store);
}

bool capture_library_namespace(NameBytes name) on cpu {
    array<u8,6> prefix = "blink.";
    return name.length >= 6u64 && compare_name(NameBytes(name.bytes,6u64),
        NameBytes(address_of(prefix[0]),6u64)) == i32(0);
}

extern "C" NameBytes capture_store_select(address store, NameBytes name, NameBytes path) on cpu {
    OrderedPlace place = seek_selected(store, name);
    if (place.entry != address()) {
        SelectedRow existing = unsafe_position<SelectedRow>(place.entry);
        NameBytes prior = ci_slice(unsafe_position<CaptureStore>(store).arena, existing.path_off, existing.path_len);
        return compare_name(prior, path) == i32(0) ? NameBytes(address(), 0u64) : prior;
    }
    Rows arena = unsafe_position<CaptureStore>(store).arena;
    u64 name_off = ci_append_bytes(arena, name);
    u64 path_off = ci_append_bytes(arena, path);
    unsafe_position<CaptureStore>(store).arena = arena;
    address slot = ordered_tree_insert_slot(
        address_of(unsafe_position<CaptureStore>(store).selected), size_of<SelectedCell>(), place.parent, place.order
    );
    unsafe_position<SelectedRow>(slot) = SelectedRow(name_off, name.length, path_off, path.length);
    return NameBytes(address(), 0u64);
}

extern "C" CapturePath capture_store_import_path(address store, NameBytes root, NameBytes name) on cpu {
    OrderedPlace place = seek_selected(store, name);
    if (place.entry != address()) {
        SelectedRow row = unsafe_position<SelectedRow>(place.entry);
        return CapturePath(ci_slice(unsafe_position<CaptureStore>(store).arena, row.path_off, row.path_len), 1);
    }
    if (unsafe_position<CaptureStore>(store).has_library != 0 && capture_library_namespace(name)) {
        u64 loff = unsafe_position<CaptureStore>(store).library_off;
        u64 llen = unsafe_position<CaptureStore>(store).library_len;
        return CapturePath(ci_slice(unsafe_position<CaptureStore>(store).arena, loff, llen), 0);
    }
    return CapturePath(root, 0);
}

extern "C" FileSlots capture_store_file_slots(address store, NameBytes header_path) on cpu {
    OrderedPlace place = seek_file(store, header_path);
    if (place.entry == address()) { return FileSlots(0u64, 0u64, 0u64); }
    return unsafe_position<FileRow>(place.entry).slots;
}

extern "C" void capture_store_set_file_slot(address store, NameBytes header_path, u32 field, u64 slot) on cpu {
    OrderedPlace place = seek_file(store, header_path);
    address entry = place.entry;
    if (entry == address()) {
        Rows arena = unsafe_position<CaptureStore>(store).arena;
        u64 path_off = ci_append_bytes(arena, header_path);
        unsafe_position<CaptureStore>(store).arena = arena;
        entry = ordered_tree_insert_slot(
            address_of(unsafe_position<CaptureStore>(store).files), size_of<FileCell>(), place.parent, place.order
        );
        unsafe_position<FileRow>(entry) = FileRow(path_off, header_path.length, FileSlots(0u64, 0u64, 0u64));
    }
    if (field == 0) { unsafe_position<FileRow>(entry).slots.header = slot; }
    else if (field == 1) { unsafe_position<FileRow>(entry).slots.body = slot; }
    else { unsafe_position<FileRow>(entry).slots.provider = slot; }
}

extern "C" u64 capture_store_find_parsed(address store, NameBytes name, NameBytes text) on cpu {
    return iface_table_find(address_of(unsafe_position<CaptureStore>(store).parsed), name, text);
}

extern "C" void capture_store_put_parsed(address store, NameBytes name, NameBytes text, u64 slot) on cpu {
    iface_table_put(address_of(unsafe_position<CaptureStore>(store).parsed), name, text, slot);
}

extern "C" u64 capture_store_unit_interface(address store, u64 unit_id, NameBytes name, NameBytes text) on cpu {
    return iface_table_find(capture_store_unit_table(store, unit_id), name, text);
}

struct CaptureStep { NameRows imports; u32 status; };
struct CaptureProviderRow { NameBytes name; u64 input; };

u64 lookup_provider(CaptureProviders providers,NameBytes name) on cpu {
    u64 first=0u64;
    u64 end=providers.count;
    while (first<end) {
        u64 middle=first+(end-first)/2u64;
        CaptureProviderRow row=unsafe_position<CaptureProviderRow>(
            unsafe_address(address_bits(providers.rows)+middle*size_of<CaptureProviderRow>()));
        if (compare_name(row.name,name)<i32(0)) {
            first=middle+1u64;
        } else {
            end=middle;
        }
    }
    if (first<providers.count) {
        CaptureProviderRow selected=unsafe_position<CaptureProviderRow>(
            unsafe_address(address_bits(providers.rows)+first*size_of<CaptureProviderRow>()));
        if (compare_name(selected.name,name)==i32(0)) {
            return unsafe_position<u64>(unsafe_address(address_bits(providers.ids)+selected.input*8u64));
        }
    }
    return NO_CAPTURE_PROVIDER;
}

CaptureStep open_capture(CaptureHost host, address visited, u64 unit_id, NameBytes name) on cpu
    requires nonzero(host.source) requires nonzero(host.open_provider) {
    CaptureOpened opened;
    if (name.bytes==address()) {
        opened=host.source(host.context,name,CapturePath(host.entry,1));
    } else {
        u64 provider=lookup_provider(host.providers,name);
        if (provider==NO_CAPTURE_PROVIDER) {
            opened=host.source(host.context,name,capture_store_import_path(host.store,host.root,name));
        } else {
            opened=host.open_provider(host.context,name,provider);
            if (opened.slot!=0u64) {
                iface_table_put(capture_store_unit_table(host.store,unit_id),name,opened.interface_text,opened.slot);
            }
        }
    }
    NameRows empty=NameRows(address(),0u64);
    if (opened.status == CaptureStatus::Failed) { return CaptureStep(empty,0); }
    if (opened.status == CaptureStatus::Ignored) { return CaptureStep(empty,1); }
    // The catalog owner is a nonzero marker for every present module name.
    Insertion added=insert(visited,opened.name,visited);
    if (added.success==0) { return CaptureStep(empty,CAPTURE_OUT_OF_MEMORY); }
    return CaptureStep(added.replaced == address() ? retain_name_rows(opened.imports) : empty, 1);
}

struct CaptureFrame { NameRows imports; usize next; };
struct CaptureStack { address rows; usize count; usize capacity; };

address capture_frame(address rows,usize index) on cpu {
    return unsafe_address(address_bits(rows)+index*size_of<CaptureFrame>());
}

bool push_capture(inout CaptureStack stack,handle heap,NameRows imports) on cpu {
    if (stack.count==stack.capacity) {
        usize limit=18446744073709551615u64/size_of<CaptureFrame>();
        if (stack.capacity==limit) { return false; }
        usize capacity=stack.capacity==0u64 ? 4u64 : stack.capacity+min(stack.capacity,limit-stack.capacity);
        usize size=capacity*size_of<CaptureFrame>();
        address rows=stack.capacity==0u64 ? HeapAlloc(heap,0,size) : HeapReAlloc(heap,0,stack.rows,size);
        if (rows==address()) { return false; }
        stack.rows=rows;
        stack.capacity=capacity;
    }
    unsafe_position<CaptureFrame>(capture_frame(stack.rows,stack.count))=CaptureFrame(imports,0u64);
    stack.count+=1u64;
    return true;
}

void release_capture(inout CaptureStack stack,handle heap) on cpu {
    while(stack.count!=0u64) {
        stack.count-=1u64;
        CaptureFrame frame=unsafe_position<CaptureFrame>(capture_frame(stack.rows,stack.count));
        release_name_rows(frame.imports);
    }
    if(stack.rows!=address()){HeapFree(heap,0,stack.rows);}
}

u32 capture_branch(CaptureHost host, address visited, u64 unit_id, NameBytes name) on cpu
    requires nonzero(host.source) requires nonzero(host.open_provider) {
    CaptureStep step=open_capture(host,visited,unit_id,name);
    NameRows imports=step.imports;
    if (imports.count == 0u64) { return step.status; }
    handle heap=GetProcessHeap();
    CaptureStack active=CaptureStack(address(),0u64,0u64);
    if (!push_capture(active,heap,imports)) {
        release_name_rows(imports);
        return CAPTURE_OUT_OF_MEMORY;
    }
    u32 status=1;
    while (active.count!=0u64) {
        address slot=capture_frame(active.rows,active.count-1u64);
        CaptureFrame frame=unsafe_position<CaptureFrame>(slot);
        if (frame.next==frame.imports.count) {
            active.count-=1u64;
            release_name_rows(frame.imports);
            continue;
        }
        NameBytes next=name_at(frame.imports.data,frame.next);
        unsafe_position<CaptureFrame>(slot).next+=1u64;
        if (find(visited,next)!=address()) { continue; }
        CaptureStep child=open_capture(host,visited,unit_id,next);
        status=child.status;
        if (status!=1) { break; }
        if (child.imports.count!=0u64 && !push_capture(active,heap,child.imports)) {
            release_name_rows(child.imports);
            status=CAPTURE_OUT_OF_MEMORY;
            break;
        }
    }
    release_capture(active,heap);
    return status;
}

u32 capture_export(CaptureHost host,address visited,u64 unit_id,usize index) on cpu
    requires nonzero(host.export) requires nonzero(host.export_owner)
    requires nonzero(host.source) requires nonzero(host.open_provider) {
    let view=host.export(host.context,index);
    if (view.owners==address()) { return 0; }
    ExportWalk walk=export_walk(view.storage,view.arguments);
    NameBytes name=next_export_owner(walk);
    u32 status=1;
    while (name.bytes!=address()) {
        if (find(visited,name)==address() && lookup_provider(host.providers,name)!=NO_CAPTURE_PROVIDER) {
            status=capture_branch(host,visited,unit_id,name);
            if (status==CAPTURE_OUT_OF_MEMORY) { break; }
            host.export_owner(view.owners,name);
            if (status!=1) { break; }
        }
        name=next_export_owner(walk);
    }
    close_export_walk(walk);
    return status;
}

extern "C" CaptureResult capture_build_inputs(CaptureHost host, usize requests) on cpu
    requires nonzero(host.source) requires nonzero(host.open_provider)
    requires nonzero(host.export) requires nonzero(host.export_owner) {
    u64 unit_id = capture_store_alloc_unit(host.store);
    Catalog visited=Catalog(address(),0u64,0u64,address());
    // The export ABI borrows the catalog only for synchronous re-entry.
    address names=unsafe_address(address_bits(address_of(visited)));
    u32 complete=capture_branch(host,names,unit_id,NameBytes(address(),0u64));
    u32 exports=host.providers.count!=0u64 && requests!=0u64 ? 1 : 0;
    usize index = 0u64;
    while (exports!=0 && index<requests && complete==1) {
        complete=capture_export(host,names,unit_id,index);
        index += 1u64;
    }
    bootstrap.declarations::release(names,c_function(discard_capture_value));
    // Source failures are held in the original snapshot for ordered replay.
    return CaptureResult(complete==CAPTURE_OUT_OF_MEMORY ? i32(CAPTURE_OUT_OF_MEMORY) : i32(0),exports,unit_id);
}

struct CaptureSlot { address record; u32 occupied; };

CaptureSlot reserve_capture_row(address owner, address key, u32 bytes, cfn<i32,address,address> compare) on cpu
    requires nonzero(compare) {
    let stride = size_of<OrderedNode>() + u64(bytes);
    let place = ordered_tree_seek(owner, stride, key, compare);
    if (place.entry != address()) { return CaptureSlot(place.entry, 1); }
    let record = ordered_tree_insert_slot(owner, stride, place.parent, place.order);
    return CaptureSlot(record, 0);
}

// The ordered key table may move. A job's address and lock stay fixed while workers share it.
struct EntryCheckTable { u64 lock; OrderedTree rows; };
struct EntryCheckRow { EntryCheckKey key; address job; };

extern "C" i32 order_entry_check(address left, address right) on cpu {
    let a = unsafe_position<EntryCheckKey>(left);
    let b = unsafe_position<EntryCheckKey>(right);
    let name = compare_name(a.name, b.name);
    if (name != i32(0)) { return name; }
    if (a.route < b.route) { return i32(-1); }
    if (a.route > b.route) { return i32(1); }
    return i32(a.cpu_signature) - i32(b.cpu_signature);
}

address entry_check_address(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

extern "C" address check_entry(address owner, EntryCheckKey key, u32 job_bytes, u32 value_offset, EntryCheckHost host) on cpu
    requires nonzero(host.produce) requires nonzero(host.wait) {
    let lock = address_of(unsafe_position<EntryCheckTable>(owner).lock);
    let rows = address_of(unsafe_position<EntryCheckTable>(owner).rows);
    AcquireSRWLockExclusive(lock);
    let slot = reserve_capture_row(rows, address_of(key), u32(size_of<EntryCheckRow>()), c_function(order_entry_check));
    if (slot.occupied != 0) {
        let job = unsafe_position<EntryCheckRow>(slot.record).job;
        ReleaseSRWLockExclusive(lock);
        if (TryAcquireSRWLockShared(job) != u8(0)) {
            ReleaseSRWLockShared(job);
        } else {
            host.wait(host.context,job);
        }
        return entry_check_address(job,u64(value_offset));
    }

    let job = alloc_bytes(u64(job_bytes)+key.name.length);
    unsafe_position<u64>(job) = 0u64;
    AcquireSRWLockExclusive(job);
    let name = entry_check_address(job,u64(job_bytes));
    copy_bytes(name,key.name.bytes,key.name.length);
    unsafe_position<EntryCheckRow>(slot.record) = EntryCheckRow(EntryCheckKey(NameBytes(name,key.name.length),key.route,key.cpu_signature),job);
    ReleaseSRWLockExclusive(lock);
    let value = entry_check_address(job,u64(value_offset));
    host.produce(host.context,value);
    ReleaseSRWLockExclusive(job);
    return value;
}

extern "C" void wait_entry_check(address job) on cpu {
    AcquireSRWLockShared(job);
    ReleaseSRWLockShared(job);
}

extern "C" void release_entry_checks(address owner, u32 value_offset, cfn<void,address> destroy) on cpu
    requires nonzero(destroy) {
    let rows = address_of(unsafe_position<EntryCheckTable>(owner).rows);
    let stride = size_of<OrderedNode>() + size_of<EntryCheckRow>();
    FactCursor cursor = ordered_tree_cursor(rows, stride);
    address slot = ordered_tree_step(rows, stride, address_of(cursor), 0);
    while (slot != address()) {
        let job = unsafe_position<EntryCheckRow>(slot).job;
        destroy(entry_check_address(job, u64(value_offset)));
        free_bytes(job);
        slot = ordered_tree_step(rows, stride, address_of(cursor), 0);
    }
    fact_tree_clear(rows);
}
