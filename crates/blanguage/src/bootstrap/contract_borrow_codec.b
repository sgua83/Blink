module bootstrap.contract_borrow_codec;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

struct ContractBorrowInline { u32 tag; u32 pad; };
struct ContractAddressLocal { u32 tag; u64 base; u64 len; };
struct ContractAddressIndex { u32 tag; u64 index; };
struct ContractIdentityConstant { u32 tag; u64 bits; };

struct CanonicalFrame {
    address key_data;
    u64 key_len;
    u64 key_cap;
    u64 synced_pos;
    u64 origin_start;
    u64 origins_before;
    u64 rels_before;
    u32 is_barrier;
    u32 pad;
};
struct OriginKey { u64 hash; u64 len; address data; u64 id; };
struct OriginKeyRow { OrderedNode links; OriginKey item; };
struct ContractRelationEntry { address graph; u64 reference; };
struct ContractRelationRow { OrderedNode links; ContractRelationEntry relation; };
struct ContractTables {
    OrderedTree relations;
    cfn<void,address> rel_release;
    OrderedTree origins;
    u64 origin_count;
    cfn<void,address> origin_release;
    HashTable arc_memo;
    OrderedTree arc_retained;
    cfn<void,address> arc_release;
    address active_frames;
    u64 active_depth;
    u64 active_cap;
};

address ensure_tables(address tables_slot) on cpu {
    address ptr = unsafe_position<address>(tables_slot);
    if (ptr == address()) {
        ptr = alloc_zeroed(size_of<ContractTables>());
        unsafe_position<address>(tables_slot) = ptr;
    }
    return ptr;
}

void frame_append(address frame_ptr,address src,u64 count) on cpu {
    if (count == 0u64) { return; }
    CanonicalFrame f = unsafe_position<CanonicalFrame>(frame_ptr);
    u64 needed = f.key_len + count;
    if (needed > f.key_cap) {
        u64 cap = f.key_cap == 0u64 ? 128u64 : f.key_cap;
        while (cap < needed) { cap *= 2u64; }
        f.key_data = f.key_data == address() ? alloc_bytes(cap) : realloc_bytes(f.key_data,cap);
        f.key_cap = cap;
    }
    copy_bytes(unsafe_address(address_bits(f.key_data) + f.key_len),src,count);
    f.key_len = needed;
    unsafe_position<CanonicalFrame>(frame_ptr) = f;
}

void push_frame(address t_ptr,CanonicalFrame frame) on cpu {
    u64 depth = unsafe_position<ContractTables>(t_ptr).active_depth;
    u64 cap = unsafe_position<ContractTables>(t_ptr).active_cap;
    if (depth == cap) {
        u64 next_cap = cap == 0u64 ? 16u64 : cap * 2u64;
        u64 bytes = next_cap * size_of<CanonicalFrame>();
        address old_buf = unsafe_position<ContractTables>(t_ptr).active_frames;
        unsafe_position<ContractTables>(t_ptr).active_frames = old_buf == address() ? alloc_bytes(bytes) : realloc_bytes(old_buf,bytes);
        unsafe_position<ContractTables>(t_ptr).active_cap = next_cap;
    }
    address slot = unsafe_address(address_bits(unsafe_position<ContractTables>(t_ptr).active_frames) + depth * size_of<CanonicalFrame>());
    unsafe_position<CanonicalFrame>(slot) = frame;
    unsafe_position<ContractTables>(t_ptr).active_depth = depth + 1u64;
}

CanonicalFrame pop_frame(address t_ptr) on cpu {
    u64 depth = unsafe_position<ContractTables>(t_ptr).active_depth - 1u64;
    unsafe_position<ContractTables>(t_ptr).active_depth = depth;
    address slot = unsafe_address(address_bits(unsafe_position<ContractTables>(t_ptr).active_frames) + depth * size_of<CanonicalFrame>());
    return unsafe_position<CanonicalFrame>(slot);
}

void flush_top_frame(address t_ptr,address output,cfn<Bytes,address> output_bytes) on cpu
    requires nonzero(output_bytes) {
    u64 depth = unsafe_position<ContractTables>(t_ptr).active_depth;
    if (depth == 0u64) { return; }
    address slot = unsafe_address(address_bits(unsafe_position<ContractTables>(t_ptr).active_frames) + (depth - 1u64) * size_of<CanonicalFrame>());
    CanonicalFrame top = unsafe_position<CanonicalFrame>(slot);
    if (top.is_barrier != 0) { return; }
    Bytes cur = output_bytes(output);
    if (cur.count > top.synced_pos) {
        u64 delta = cur.count - top.synced_pos;
        frame_append(slot,unsafe_address(address_bits(cur.data) + top.synced_pos),delta);
        unsafe_position<CanonicalFrame>(slot).synced_pos = cur.count;
    }
}

void record_origin_token(address t_ptr,address output,u64 id,cfn<Bytes,address> output_bytes) on cpu
    requires nonzero(output_bytes) {
    u64 depth = unsafe_position<ContractTables>(t_ptr).active_depth;
    if (depth == 0u64) { return; }
    address slot = unsafe_address(address_bits(unsafe_position<ContractTables>(t_ptr).active_frames) + (depth - 1u64) * size_of<CanonicalFrame>());
    if (unsafe_position<CanonicalFrame>(slot).is_barrier != 0) { return; }
    u32 tag = 7;
    frame_append(slot,address_of(tag),size_of<u32>());
    frame_append(slot,address_of(id),size_of<u64>());
    unsafe_position<CanonicalFrame>(slot).synced_pos = output_bytes(output).count;
}

void record_relation_token(address t_ptr,address output,u64 id,u64 root,cfn<Bytes,address> output_bytes) on cpu
    requires nonzero(output_bytes) {
    u64 depth = unsafe_position<ContractTables>(t_ptr).active_depth;
    if (depth == 0u64) { return; }
    address slot = unsafe_address(address_bits(unsafe_position<ContractTables>(t_ptr).active_frames) + (depth - 1u64) * size_of<CanonicalFrame>());
    if (unsafe_position<CanonicalFrame>(slot).is_barrier != 0) { return; }
    u32 tag = 14;
    frame_append(slot,address_of(tag),size_of<u32>());
    frame_append(slot,address_of(id),size_of<u64>());
    frame_append(slot,address_of(root),size_of<u64>());
    unsafe_position<CanonicalFrame>(slot).synced_pos = output_bytes(output).count;
}

u64 hash_origin_bytes(address data,u64 len) on cpu {
    u64 h = 14695981039346656037u64;
    u64 i = 0u64;
    u64 base = address_bits(data);
    while (i < len) {
        u8 b = unsafe_position<u8>(unsafe_address(base + i));
        h = (h ^ u64(b)) * 1099511628211u64;
        i += 1u64;
    }
    return h;
}

i32 compare_origin_key(OriginKey a,OriginKey b) on cpu {
    if (a.hash < b.hash) { return i32(-1); }
    if (a.hash > b.hash) { return i32(1); }
    if (a.len < b.len) { return i32(-1); }
    if (a.len > b.len) { return i32(1); }
    u64 i = 0u64;
    u64 la = address_bits(a.data);
    u64 lb = address_bits(b.data);
    while (i < a.len) {
        u8 x = unsafe_position<u8>(unsafe_address(la + i));
        u8 y = unsafe_position<u8>(unsafe_address(lb + i));
        if (x < y) { return i32(-1); }
        if (x > y) { return i32(1); }
        i += 1u64;
    }
    return i32(0);
}

OrderedPlace seek_origin_key(address owner,OriginKey key) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    u64 current = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    let stride = size_of<OriginKeyRow>();
    while (current != 0u64) {
        address node_addr = ordered_tree_row(tree.records,stride,current);
        address entry = unsafe_address(address_bits(node_addr) + size_of<OrderedNode>());
        order = compare_origin_key(key,unsafe_position<OriginKey>(entry));
        if (order == i32(0)) { return OrderedPlace(entry,current,i32(0)); }
        parent = current;
        let node = unsafe_position<OrderedNode>(node_addr);
        current = order < i32(0) ? node.left : node.right;
    }
    return OrderedPlace(address(),parent,order);
}

u64 write_address_origin_inner(address output,address t_ptr,address source,
    cfn<void,address,address> write_body,cfn<Bytes,address> output_bytes,
    cfn<void,address,u64> output_truncate,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_body) requires nonzero(output_bytes)
    requires nonzero(output_truncate) requires nonzero(append) {
    flush_top_frame(t_ptr,output,output_bytes);
    u64 start = output_bytes(output).count;
    u64 origins_before = unsafe_position<ContractTables>(t_ptr).origin_count;
    u64 rels_before = unsafe_position<ContractTables>(t_ptr).relations.count;
    push_frame(t_ptr,CanonicalFrame(address(),0u64,0u64,start,start,origins_before,rels_before,0,0));
    write_body(source,output);
    flush_top_frame(t_ptr,output,output_bytes);
    CanonicalFrame frame = pop_frame(t_ptr);
    u64 hash = hash_origin_bytes(frame.key_data,frame.key_len);
    OriginKey probe = OriginKey(hash,frame.key_len,frame.key_data,0u64);
    address origins_addr = address_of(unsafe_position<ContractTables>(t_ptr).origins);
    OrderedPlace found = seek_origin_key(origins_addr,probe);
    u64 cur_origins = unsafe_position<ContractTables>(t_ptr).origin_count;
    u64 cur_rels = unsafe_position<ContractTables>(t_ptr).relations.count;
    u64 assigned_id = 0u64;
    if (found.entry != address() && cur_origins == frame.origins_before && cur_rels == frame.rels_before) {
        assigned_id = unsafe_position<OriginKey>(found.entry).id;
        output_truncate(output,frame.origin_start);
        word(7,output,append);
        wide(assigned_id,output,append);
        if (frame.key_data != address()) { free_bytes(frame.key_data); }
    } else {
        assigned_id = cur_origins;
        unsafe_position<ContractTables>(t_ptr).origin_count = cur_origins + 1u64;
        if (found.entry != address()) {
            if (frame.key_data != address()) { free_bytes(frame.key_data); }
        } else {
            let row = ordered_tree_insert_slot(origins_addr,size_of<OriginKeyRow>(),found.parent,found.order);
            unsafe_position<OriginKey>(row) = OriginKey(hash,frame.key_len,frame.key_data,assigned_id);
        }
    }
    record_origin_token(t_ptr,output,assigned_id,output_bytes);
    return assigned_id;
}

extern "C" void contract_write_address_origin(address output,address tables,address source,address arc_ptr,
    cfn<void,address,address> write_body,cfn<void,address> release_arc,
    cfn<Bytes,address> output_bytes,cfn<void,address,u64> output_truncate,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_body) requires nonzero(output_bytes)
    requires nonzero(output_truncate) requires nonzero(append) {
    address t_ptr = ensure_tables(tables);
    if (arc_ptr != address()) {
        unsafe_position<ContractTables>(t_ptr).arc_release = release_arc;
        u64 key = address_bits(arc_ptr);
        u64 memo = hash_table_find(address_of(unsafe_position<ContractTables>(t_ptr).arc_memo),key);
        if (memo != 0u64) {
            u64 found_id = memo - 1u64;
            if (release_arc != cfn<void,address>()) { release_arc(arc_ptr); }
            flush_top_frame(t_ptr,output,output_bytes);
            word(7,output,append);
            wide(found_id,output,append);
            record_origin_token(t_ptr,output,found_id,output_bytes);
            return;
        }
        u64 assigned_id = write_address_origin_inner(output,t_ptr,source,write_body,output_bytes,output_truncate,append);
        u64 prev = hash_table_bind(address_of(unsafe_position<ContractTables>(t_ptr).arc_memo),key,assigned_id + 1u64);
        if (prev != 0u64) {
            if (release_arc != cfn<void,address>()) { release_arc(arc_ptr); }
        } else {
            address retained_addr = address_of(unsafe_position<ContractTables>(t_ptr).arc_retained);
            let row = ordered_tree_prepare(retained_addr,size_of<address>());
            unsafe_position<address>(row) = arc_ptr;
            unsafe_position<OrderedTree>(retained_addr).count += 1u64;
        }
        return;
    }
    let ignored = write_address_origin_inner(output,t_ptr,source,write_body,output_bytes,output_truncate,append);
}

extern "C" ReadStatus contract_read_address_origin(Bytes input,inout u64 position,address context,address tables,
    cfn<DecodedContractRelation,address> read_body,cfn<void,address> release_origin,
    inout address out_arc) on cpu
    requires nonzero(read_body) requires nonzero(release_origin) {
    address t_ptr = ensure_tables(tables);
    unsafe_position<ContractTables>(t_ptr).origin_release = release_origin;
    out_arc = address();
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value == 7u64) {
        let ref_id = fixed_value(input,position,8);
        if (ref_id.status != ReadStatus::Success) { return ref_id.status; }
        let tree = unsafe_position<ContractTables>(t_ptr).origins;
        if (ref_id.value >= tree.count) { return ReadStatus::ContractAddressRoot; }
        let row = ordered_tree_row(tree.records,size_of<address>(),ref_id.value + 1u64);
        out_arc = unsafe_position<address>(row);
        return ReadStatus::Success;
    }
    if (raw_tag.value > 6u64) { return ReadStatus::ContractAddressRoot; }
    position -= 4u64;
    let built = read_body(context);
    if (built.status != ReadStatus::Success) { return built.status; }
    address origins_addr = address_of(unsafe_position<ContractTables>(t_ptr).origins);
    let row = ordered_tree_prepare(origins_addr,size_of<address>());
    unsafe_position<address>(row) = built.graph;
    unsafe_position<OrderedTree>(origins_addr).count += 1u64;
    out_arc = built.graph;
    return ReadStatus::Success;
}

extern "C" void contract_write_address_root(address source,u64 storage_size,address output,
    cfn<void,address,address> write_storage,cfn<void,address,address> write_index,
    cfn<void,address,address> write_identity,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_storage) requires nonzero(write_index) requires nonzero(write_identity) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let p = address_bits(source) + size_of<ContractBorrowInline>();
    word(tag,output,append);
    if (tag == 0) {
        let local = unsafe_position<ContractAddressLocal>(source);
        wide(local.base,output,append);
        wide(local.len,output,append);
    } else if (tag == 1 || tag == 3) {
        wide(unsafe_position<ContractAddressIndex>(source).index,output,append);
    } else if (tag == 2 || tag == 6) {
        write_storage(unsafe_address(p),output);
        write_index(unsafe_address(p + storage_size),output);
    } else if (tag == 4) {
        write_storage(unsafe_address(p),output);
    } else {
        write_identity(unsafe_address(p),output);
    }
}

extern "C" ReadStatus contract_read_address_root(Bytes input,inout u64 position,address context,address output,
    u64 storage_size,cfn<ReadStatus,address,address> read_borrow,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_identity,cfn<void,address> drop_borrow) on cpu
    requires nonzero(read_borrow) requires nonzero(read_index) requires nonzero(read_identity) requires nonzero(drop_borrow) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 6u64) { return ReadStatus::ContractAddressRoot; }
    let p = address_bits(output) + size_of<ContractBorrowInline>();
    if (raw_tag.value == 0u64) {
        let a = fixed_value(input,position,8);
        if (a.status != ReadStatus::Success) { return a.status; }
        let b = fixed_value(input,position,8);
        if (b.status != ReadStatus::Success) { return b.status; }
        unsafe_position<ContractAddressLocal>(output) = ContractAddressLocal(0,a.value,b.value);
        return ReadStatus::Success;
    } else if (raw_tag.value == 1u64 || raw_tag.value == 3u64) {
        let a = fixed_value(input,position,8);
        if (a.status != ReadStatus::Success) { return a.status; }
        unsafe_position<ContractAddressIndex>(output) = ContractAddressIndex(u32(raw_tag.value),a.value);
        return ReadStatus::Success;
    } else if (raw_tag.value == 2u64 || raw_tag.value == 6u64) {
        let bslot = unsafe_address(p);
        let s0 = read_borrow(context,bslot);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_index(context,unsafe_address(p + storage_size));
        if (s1 != ReadStatus::Success) { drop_borrow(bslot); return s1; }
    } else if (raw_tag.value == 4u64) {
        let s0 = read_borrow(context,unsafe_address(p));
        if (s0 != ReadStatus::Success) { return s0; }
    } else {
        let s0 = read_identity(context,unsafe_address(p));
        if (s0 != ReadStatus::Success) { return s0; }
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
    return ReadStatus::Success;
}

extern "C" void contract_write_relation_op(address source,u64 payload_offset,u64 origin_size,u64 vec_size,address output,
    cfn<void,address,address> write_origin,cfn<void,address,address> write_frame,
    cfn<void,address,address> write_fields,cfn<void,address,address> write_index,
    cfn<void,address,address> write_indices,cfn<void,address,address,u64> append) on cpu
    requires nonzero(payload_offset) requires nonzero(write_origin) requires nonzero(write_frame)
    requires nonzero(write_fields) requires nonzero(write_index) requires nonzero(write_indices) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let p = address_bits(source) + payload_offset;
    word(tag,output,append);
    if (tag == 1) {
        write_origin(unsafe_address(p),output);
    } else if (tag == 2) {
        word(unsafe_position<u32>(unsafe_address(p)),output,append);
        write_frame(unsafe_address(p + size_of<ContractBorrowInline>()),output);
    } else if (tag == 3) {
        write_fields(unsafe_address(p),output);
        let index_offset = ((payload_offset + vec_size + payload_offset - 1u64) / payload_offset) * payload_offset;
        write_index(unsafe_address(address_bits(source) + index_offset),output);
    } else if (tag == 4) {
        write_fields(unsafe_address(p),output);
    } else if (tag == 7) {
        write_indices(unsafe_address(p),output);
    } else if (tag == 8) {
        write_origin(unsafe_address(p),output);
        write_frame(unsafe_address(p + origin_size),output);
    }
}

extern "C" ReadStatus contract_read_relation_op(Bytes input,inout u64 position,address context,address output,
    u64 payload_offset,u64 origin_size,u64 vec_size,u64 epoch_offset,
    cfn<ReadStatus,address,address> read_frame,cfn<ReadStatus,address,address> read_origin,
    cfn<ReadStatus,address,address> read_fields,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_indices,cfn<void,address> init_epoch,
    cfn<void,address> drop_origin,cfn<void,address> drop_fields) on cpu
    requires nonzero(payload_offset) requires nonzero(read_frame) requires nonzero(read_origin)
    requires nonzero(read_fields) requires nonzero(read_index) requires nonzero(read_indices)
    requires nonzero(init_epoch) requires nonzero(drop_origin) requires nonzero(drop_fields) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 8u64) { return ReadStatus::ContractRelationOp; }
    let base = address_bits(output);
    let p = base + payload_offset;
    if (raw_tag.value == 1u64) {
        let s = read_origin(context,unsafe_address(p));
        if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 2u64) {
        let w = fixed_value(input,position,4);
        if (w.status != ReadStatus::Success) { return w.status; }
        let s = read_frame(context,unsafe_address(p + size_of<ContractBorrowInline>()));
        if (s != ReadStatus::Success) { return s; }
        unsafe_position<u32>(unsafe_address(p)) = u32(w.value);
        init_epoch(unsafe_address(base + epoch_offset));
    } else if (raw_tag.value == 3u64) {
        let fslot = unsafe_address(p);
        let s0 = read_fields(context,fslot);
        if (s0 != ReadStatus::Success) { return s0; }
        let index_offset = ((payload_offset + vec_size + payload_offset - 1u64) / payload_offset) * payload_offset;
        let s1 = read_index(context,unsafe_address(base + index_offset));
        if (s1 != ReadStatus::Success) { drop_fields(fslot); return s1; }
    } else if (raw_tag.value == 4u64) {
        let s = read_fields(context,unsafe_address(p));
        if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 7u64) {
        let s = read_indices(context,unsafe_address(p));
        if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 8u64) {
        let oslot = unsafe_address(p);
        let s0 = read_origin(context,oslot);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_frame(context,unsafe_address(p + origin_size));
        if (s1 != ReadStatus::Success) { drop_origin(oslot); return s1; }
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
    return ReadStatus::Success;
}
extern "C" void contract_write_ownership(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let kind = unsafe_position<u32>(source);
    u32 tag = 0;
    if (kind == 0) { tag = 2; }
    else if (kind == 2) { tag = 1; }
    word(tag,output,append);
}
extern "C" void contract_write_address_identity(address source,address output,
    cfn<void,address,address> write_ids,cfn<void,address,address> write_storage,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_ids) requires nonzero(write_storage) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let payload = unsafe_address(address_bits(source) + size_of<ContractBorrowInline>());
    byte(u8(tag),output,append);
    if (tag == 0) { wide(unsafe_position<ContractIdentityConstant>(source).bits,output,append); }
    else if (tag == 1) { write_ids(payload,output); }
    else { write_storage(payload,output); }
}

extern "C" ReadStatus contract_read_address_identity(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_ids,cfn<ReadStatus,address,address> read_borrow) on cpu
    requires nonzero(read_ids) requires nonzero(read_borrow) {
    let raw_tag = fixed_value(input,position,1);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 2u64) { return ReadStatus::ContractAddressIdentity; }
    let payload = unsafe_address(address_bits(output) + size_of<ContractBorrowInline>());
    if (raw_tag.value == 0u64) {
        let raw_bits = fixed_value(input,position,8);
        if (raw_bits.status != ReadStatus::Success) { return raw_bits.status; }
        unsafe_position<ContractIdentityConstant>(output) = ContractIdentityConstant(0,raw_bits.value);
        return ReadStatus::Success;
    } else if (raw_tag.value == 1u64) {
        let s = read_ids(context,payload);
        if (s != ReadStatus::Success) { return s; }
    } else {
        let s = read_borrow(context,payload);
        if (s != ReadStatus::Success) { return s; }
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
    return ReadStatus::Success;
}
extern "C" void contract_write_borrow_source(address source,u64 payload_offset,u64 id_size,u64 vec_size,address output,
    cfn<void,address,address> write_id,cfn<void,address,address> write_indices,
    cfn<void,address,address> write_origin,cfn<void,address,address> write_borrow,
    cfn<void,address,address> write_fields,cfn<void,address,address> write_index,
    cfn<void,address,address> write_outputs,cfn<void,address,address> write_guards,
    cfn<void,address,address> write_completions,cfn<void,address,address> write_projection,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(payload_offset) requires nonzero(write_id) requires nonzero(write_indices) requires nonzero(write_origin)
    requires nonzero(write_borrow) requires nonzero(write_fields) requires nonzero(write_index)
    requires nonzero(write_outputs) requires nonzero(write_guards) requires nonzero(write_completions)
    requires nonzero(write_projection) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let base = address_bits(source);
    let p = base + payload_offset;
    let ptr_size = size_of<address>();
    word(tag,output,append);
    if (tag == 0) {
        write_id(unsafe_address(p),output);
    } else if (tag == 1) {
        write_id(unsafe_address(p),output);
        write_indices(unsafe_address(p + id_size),output);
    } else if (tag == 5) {
        write_origin(unsafe_address(p),output);
    } else if (tag == 6) {
        write_borrow(unsafe_address(p),output);
        write_fields(unsafe_address(p + ptr_size),output);
        let index_offset = ((payload_offset + ptr_size + vec_size + payload_offset - 1u64) / payload_offset) * payload_offset;
        write_index(unsafe_address(base + index_offset),output);
    } else if (tag == 7) {
        write_borrow(unsafe_address(p),output);
        write_fields(unsafe_address(p + ptr_size),output);
    } else if (tag == 8) {
        write_origin(unsafe_address(p),output);
        word(unsafe_position<u32>(unsafe_address(p + ptr_size)),output,append);
    } else if (tag == 10) {
        write_borrow(unsafe_address(p),output);
        write_outputs(unsafe_address(p + ptr_size),output);
        write_borrow(unsafe_address(p + ptr_size + vec_size),output);
        write_guards(unsafe_address(p + ptr_size + ptr_size + vec_size),output);
        write_completions(unsafe_address(p + ptr_size + ptr_size + vec_size + vec_size),output);
    } else if (tag == 11) {
        write_borrow(unsafe_address(p),output);
        write_projection(unsafe_address(p + ptr_size),output);
    }
}
extern "C" void contract_write_borrow_source_relation(address output,address tables,address graph,u64 root,
    cfn<i32,address,address> compare,cfn<void,address,address> write,
    cfn<void,address> release,cfn<Bytes,address> output_bytes,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(compare) requires nonzero(write) requires nonzero(release)
    requires nonzero(output_bytes) requires nonzero(append) {
    address t_ptr = ensure_tables(tables);
    unsafe_position<ContractTables>(t_ptr).rel_release = release;
    flush_top_frame(t_ptr,output,output_bytes);
    address relations = address_of(unsafe_position<ContractTables>(t_ptr).relations);
    let stride = size_of<ContractRelationRow>();
    let found = ordered_tree_seek(relations,stride,graph,compare);
    if (found.entry != address()) {
        let rel_id = unsafe_position<ContractRelationEntry>(found.entry).reference;
        word(root == 0u64 ? 12 : 14,output,append);
        wide(rel_id,output,append);
        if (root != 0u64) { wide(root,output,append); }
        release(graph);
        record_relation_token(t_ptr,output,rel_id,root,output_bytes);
        return;
    }

    // Nested definitions take their numbers before the graph that owns them.
    push_frame(t_ptr,CanonicalFrame(address(),0u64,0u64,0u64,0u64,0u64,0u64,1,0));
    word(root == 0u64 ? 9 : 13,output,append);
    write(graph,output);
    if (root != 0u64) { wide(root,output,append); }
    let ignored = pop_frame(t_ptr);
    let reference = unsafe_position<OrderedTree>(relations).count;
    let placement = ordered_tree_seek(relations,stride,graph,compare);
    if (placement.entry != address()) {
        let previous = unsafe_position<ContractRelationEntry>(placement.entry);
        unsafe_position<ContractRelationEntry>(placement.entry) = ContractRelationEntry(previous.graph,reference);
        release(graph);
    } else {
        let row = ordered_tree_insert_slot(relations,stride,placement.parent,placement.order);
        unsafe_position<ContractRelationEntry>(row) = ContractRelationEntry(graph,reference);
    }
    record_relation_token(t_ptr,output,reference,root,output_bytes);
}
void save_decoded_relation(address relations,address graph) on cpu {
    let row = ordered_tree_prepare(relations,size_of<address>());
    unsafe_position<address>(row) = graph;
    unsafe_position<OrderedTree>(relations).count += 1u64;
}
extern "C" void contract_clear_relations(address tables,u32 indexed) on cpu {
    address ptr = unsafe_position<address>(tables);
    if (ptr == address()) { return; }
    ContractTables t = unsafe_position<ContractTables>(ptr);
    if (t.relations.count != 0u64) {
        let stride = indexed != 0 ? size_of<ContractRelationRow>() : size_of<address>();
        u64 index = 0u64;
        while (index < t.relations.count) {
            let row = ordered_tree_row(t.relations.records,stride,index + 1u64);
            let graph = indexed != 0 ? unsafe_position<ContractRelationRow>(row).relation.graph
                : unsafe_position<address>(row);
            if (t.rel_release != cfn<void,address>()) { t.rel_release(graph); }
            index += 1u64;
        }
    }
    fact_tree_clear(address_of(t.relations));
    if (t.origins.count != 0u64) {
        let stride = indexed != 0 ? size_of<OriginKeyRow>() : size_of<address>();
        u64 index = 0u64;
        while (index < t.origins.count) {
            let row = ordered_tree_row(t.origins.records,stride,index + 1u64);
            if (indexed != 0) {
                let data = unsafe_position<OriginKeyRow>(row).item.data;
                if (data != address()) { free_bytes(data); }
            } else {
                let arc_ptr = unsafe_position<address>(row);
                if (t.origin_release != cfn<void,address>()) { t.origin_release(arc_ptr); }
            }
            index += 1u64;
        }
    }
    fact_tree_clear(address_of(t.origins));
    if (t.arc_retained.count != 0u64) {
        u64 index = 0u64;
        while (index < t.arc_retained.count) {
            let row = ordered_tree_row(t.arc_retained.records,size_of<address>(),index + 1u64);
            let arc_ptr = unsafe_position<address>(row);
            if (t.arc_release != cfn<void,address>()) { t.arc_release(arc_ptr); }
            index += 1u64;
        }
    }
    fact_tree_clear(address_of(t.arc_retained));
    hash_table_drop(address_of(t.arc_memo));
    if (t.active_frames != address()) { free_bytes(t.active_frames); }
    free_bytes(ptr);
    unsafe_position<address>(tables) = address();
}
extern "C" ReadStatus contract_read_ownership(Bytes input,inout u64 position,address output) on cpu {
    let tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    u32 kind = 1;
    if (tag.value == 0u64) { kind = 1; }
    else if (tag.value == 1u64) { kind = 2; }
    else if (tag.value == 2u64) { kind = 0; }
    else { return ReadStatus::ContractOwnership; }
    unsafe_position<u32>(output) = kind;
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_borrow_source(Bytes input,inout u64 position,address context,address tables,
    address output,u64 payload_offset,u64 id_size,u64 vec_size,inout address out_graph,inout u64 out_root,
    cfn<ReadStatus,address,address> read_id,cfn<ReadStatus,address,address> read_indices,
    cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_borrow,
    cfn<ReadStatus,address,address> read_fields,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_outputs,cfn<ReadStatus,address,address> read_guards,
    cfn<ReadStatus,address,address> read_completions,cfn<ReadStatus,address,address> read_projection,
    cfn<DecodedContractRelation,address> read_relation,cfn<void,address> release_relation,
    cfn<void,address> drop_origin,cfn<void,address> drop_borrow,cfn<void,address> drop_fields,
    cfn<void,address> drop_outputs,cfn<void,address> drop_guards) on cpu
    requires nonzero(payload_offset) requires nonzero(read_id) requires nonzero(read_indices) requires nonzero(read_origin)
    requires nonzero(read_borrow) requires nonzero(read_fields) requires nonzero(read_index)
    requires nonzero(read_outputs) requires nonzero(read_guards) requires nonzero(read_completions)
    requires nonzero(read_projection) requires nonzero(read_relation) requires nonzero(release_relation)
    requires nonzero(drop_origin) requires nonzero(drop_borrow) requires nonzero(drop_fields)
    requires nonzero(drop_outputs) requires nonzero(drop_guards) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    let base = address_bits(output);
    let p = base + payload_offset;
    let ptr_size = size_of<address>();
    out_graph = address();
    if (raw_tag.value == 0u64) {
        let s = read_id(context,unsafe_address(p)); if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 1u64) {
        let s0 = read_id(context,unsafe_address(p)); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_indices(context,unsafe_address(p + id_size)); if (s1 != ReadStatus::Success) { return s1; }
    } else if (raw_tag.value == 2u64 || raw_tag.value == 3u64 || raw_tag.value == 4u64) {
    } else if (raw_tag.value == 5u64) {
        let s = read_origin(context,unsafe_address(p)); if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 6u64) {
        let bslot = unsafe_address(p);
        let fslot = unsafe_address(p + ptr_size);
        let s0 = read_borrow(context,bslot); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_fields(context,fslot); if (s1 != ReadStatus::Success) { drop_borrow(bslot); return s1; }
        let index_offset = ((payload_offset + ptr_size + vec_size + payload_offset - 1u64) / payload_offset) * payload_offset;
        let s2 = read_index(context,unsafe_address(base + index_offset));
        if (s2 != ReadStatus::Success) { drop_fields(fslot); drop_borrow(bslot); return s2; }
    } else if (raw_tag.value == 7u64) {
        let bslot = unsafe_address(p);
        let s0 = read_borrow(context,bslot); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_fields(context,unsafe_address(p + ptr_size));
        if (s1 != ReadStatus::Success) { drop_borrow(bslot); return s1; }
    } else if (raw_tag.value == 8u64) {
        let oslot = unsafe_address(p);
        let s0 = read_origin(context,oslot); if (s0 != ReadStatus::Success) { return s0; }
        let w = fixed_value(input,position,4);
        if (w.status != ReadStatus::Success) { drop_origin(oslot); return w.status; }
        unsafe_position<u32>(unsafe_address(p + ptr_size)) = u32(w.value);
    } else if (raw_tag.value == 9u64 || raw_tag.value == 13u64) {
        let definition = read_relation(context);
        if (definition.status != ReadStatus::Success) { return definition.status; }
        address t_ptr = ensure_tables(tables);
        unsafe_position<ContractTables>(t_ptr).rel_release = release_relation;
        save_decoded_relation(address_of(unsafe_position<ContractTables>(t_ptr).relations),definition.graph);
        u64 root = 0u64;
        if (raw_tag.value == 13u64) {
            let decoded_root = fixed_value(input,position,8);
            if (decoded_root.status != ReadStatus::Success) { return decoded_root.status; }
            root = decoded_root.value;
        }
        out_graph = definition.graph;
        out_root = root;
        return ReadStatus::Success;
    } else if (raw_tag.value == 10u64) {
        let cslot = unsafe_address(p);
        let oslot = unsafe_address(p + ptr_size);
        let islot = unsafe_address(p + ptr_size + vec_size);
        let gslot = unsafe_address(p + ptr_size + ptr_size + vec_size);
        let mslot = unsafe_address(p + ptr_size + ptr_size + vec_size + vec_size);
        let s0 = read_borrow(context,cslot); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_outputs(context,oslot); if (s1 != ReadStatus::Success) { drop_borrow(cslot); return s1; }
        let s2 = read_borrow(context,islot);
        if (s2 != ReadStatus::Success) { drop_outputs(oslot); drop_borrow(cslot); return s2; }
        let s3 = read_guards(context,gslot);
        if (s3 != ReadStatus::Success) { drop_borrow(islot); drop_outputs(oslot); drop_borrow(cslot); return s3; }
        let s4 = read_completions(context,mslot);
        if (s4 != ReadStatus::Success) { drop_guards(gslot); drop_borrow(islot); drop_outputs(oslot); drop_borrow(cslot); return s4; }
    } else if (raw_tag.value == 11u64) {
        let tslot = unsafe_address(p);
        let s0 = read_borrow(context,tslot); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_projection(context,unsafe_address(p + ptr_size));
        if (s1 != ReadStatus::Success) { drop_borrow(tslot); return s1; }
    } else if (raw_tag.value == 12u64 || raw_tag.value == 14u64) {
        let reference = fixed_value(input,position,8);
        if (reference.status != ReadStatus::Success) { return reference.status; }
        address t_ptr = ensure_tables(tables);
        let tree = unsafe_position<ContractTables>(t_ptr).relations;
        if (reference.value >= tree.count) { return ReadStatus::ContractBorrowSource; }
        u64 root = 0u64;
        if (raw_tag.value == 14u64) {
            let decoded_root = fixed_value(input,position,8);
            if (decoded_root.status != ReadStatus::Success) { return decoded_root.status; }
            root = decoded_root.value;
        }
        let row = ordered_tree_row(tree.records,size_of<address>(),reference.value + 1u64);
        out_graph = unsafe_position<address>(row);
        out_root = root;
        return ReadStatus::Success;
    } else {
        return ReadStatus::ContractBorrowSource;
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
    return ReadStatus::Success;
}
