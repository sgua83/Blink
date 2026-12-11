module bootstrap.residency_proof_map;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.contract_codec;
import bootstrap.residency_input_store;
import bootstrap.residency_store;
import codec.value_wire;

OrderedTree empty_tree() on cpu { return OrderedTree(address(), 0u64, 0u64, 0u64); }
Rows empty_rows() on cpu { return Rows(address(), 0u64, 0u64); }

i32 cmp_u64(u64 a, u64 b) on cpu {
    if (a < b) { return i32(-1); }
    if (a > b) { return i32(1); }
    return i32(0);
}

// --- 1. ResidencyName (UTF-8 byte Rows) ---

extern "C" void residency_name_drop(address name_ptr) on cpu {
    let r = unsafe_position<Rows>(name_ptr);
    if (r.data != address()) { free_bytes(r.data); }
    unsafe_position<Rows>(name_ptr) = empty_rows();
}

extern "C" void residency_name_from_bytes(address data, u64 len, address dst_ptr) on cpu {
    if (len == 0u64) {
        unsafe_position<Rows>(dst_ptr) = empty_rows();
        return;
    }
    address buf = alloc_bytes(len);
    copy_bytes(buf, data, len);
    unsafe_position<Rows>(dst_ptr) = Rows(buf, len, len);
}

extern "C" void residency_name_clone(address src_ptr, address dst_ptr) on cpu {
    let s = unsafe_position<Rows>(src_ptr);
    residency_name_from_bytes(s.data, s.count, dst_ptr);
}

extern "C" i32 residency_name_compare(address left_ptr, address right_ptr) on cpu {
    let a = unsafe_position<Rows>(left_ptr);
    let b = unsafe_position<Rows>(right_ptr);
    u64 n = a.count < b.count ? a.count : b.count;
    u64 i = 0u64;
    while (i < n) {
        u8 x = unsafe_position<u8>(unsafe_address(address_bits(a.data) + i));
        u8 y = unsafe_position<u8>(unsafe_address(address_bits(b.data) + i));
        if (x < y) { return i32(-1); }
        if (x > y) { return i32(1); }
        i += 1u64;
    }
    return cmp_u64(a.count, b.count);
}

extern "C" void residency_name_write(address name_ptr, address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    let r = unsafe_position<Rows>(name_ptr);
    wide(r.count, output, append);
    if (r.count != 0u64) { append(output, r.data, r.count); }
}

extern "C" ReadStatus residency_name_read(Bytes input, inout u64 position, address dst_ptr) on cpu {
    let len = fixed_value(input, position, 8);
    if (len.status != ReadStatus::Success) { return len.status; }
    if (len.value > input.count - position) { return ReadStatus::Truncated; }
    residency_name_drop(dst_ptr);
    if (len.value != 0u64) {
        address buf = alloc_bytes(len.value);
        copy_bytes(buf, unsafe_address(address_bits(input.data) + position), len.value);
        unsafe_position<Rows>(dst_ptr) = Rows(buf, len.value, len.value);
        position += len.value;
    }
    return ReadStatus::Success;
}

// --- 2. ProofMap (OrderedTree of { IdentityKey, address value }) ---

u64 proof_map_row_stride() on cpu { return size_of<OrderedNode>() + size_of<ProofMapRow>(); }

OrderedPlace seek_proof_map(address tree_ptr, address key_ptr) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(tree_ptr);
    u64 stride = proof_map_row_stride();
    u64 hdr = size_of<OrderedNode>();
    u64 base = address_bits(tree.records);
    u64 cur = tree.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (cur != 0u64) {
        u64 cell = base + (cur - 1u64) * stride;
        address entry = unsafe_address(cell + hdr);
        order = order_identity(key_ptr, entry);
        if (order == i32(0)) { return OrderedPlace(entry, parent, i32(0)); }
        parent = cur;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell));
        cur = order < i32(0) ? links.left : links.right;
    }
    return OrderedPlace(address(), parent, order);
}

extern "C" void proof_map_drop(address tree_ptr, cfn<void,address> drop_val) on cpu requires nonzero(drop_val) {
    u64 stride = proof_map_row_stride();
    FactCursor c = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address e = ordered_tree_step(tree_ptr, stride, address_of(c), 0);
        if (e == address()) { break; }
        let row = unsafe_position<ProofMapRow>(e);
        if (row.value != address()) {
            drop_val(row.value);
            free_bytes(row.value);
        }
    }
    fact_tree_clear(tree_ptr);
}

extern "C" void proof_map_clone(address src_ptr, address dst_ptr, ProofMapOps ops) on cpu
    requires nonzero(ops.clone) {
    unsafe_position<OrderedTree>(dst_ptr) = empty_tree();
    u64 stride = proof_map_row_stride();
    FactCursor c = ordered_tree_cursor(src_ptr, stride);
    while (true) {
        address e = ordered_tree_step(src_ptr, stride, address_of(c), 0);
        if (e == address()) { break; }
        let row = unsafe_position<ProofMapRow>(e);
        address copy = alloc_bytes(ops.size);
        ops.clone(row.value, copy);
        OrderedPlace place = seek_proof_map(dst_ptr, e);
        address slot = ordered_tree_insert_slot(dst_ptr, stride, place.parent, place.order);
        unsafe_position<ProofMapRow>(slot) = ProofMapRow(row.key, copy);
    }
}

extern "C" i32 proof_map_compare(address left_ptr, address right_ptr, ProofMapOps ops) on cpu
    requires nonzero(ops.compare) {
    u64 stride = proof_map_row_stride();
    FactCursor ca = ordered_tree_cursor(left_ptr, stride);
    FactCursor cb = ordered_tree_cursor(right_ptr, stride);
    while (true) {
        address ea = ordered_tree_step(left_ptr, stride, address_of(ca), 0);
        address eb = ordered_tree_step(right_ptr, stride, address_of(cb), 0);
        if (ea == address() && eb == address()) { return i32(0); }
        if (ea == address()) { return i32(-1); }
        if (eb == address()) { return i32(1); }
        i32 kc = order_identity(ea, eb);
        if (kc != i32(0)) { return kc; }
        i32 vc = ops.compare(unsafe_position<ProofMapRow>(ea).value, unsafe_position<ProofMapRow>(eb).value);
        if (vc != i32(0)) { return vc; }
    }
}

extern "C" address proof_map_get(address tree_ptr, address key_ptr) on cpu {
    OrderedPlace place = seek_proof_map(tree_ptr, key_ptr);
    if (place.entry == address()) { return address(); }
    return unsafe_position<ProofMapRow>(place.entry).value;
}

extern "C" void proof_map_insert_clone(address tree_ptr, address key_ptr, address val_src, ProofMapOps ops) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) {
    address copy = alloc_bytes(ops.size);
    ops.clone(val_src, copy);
    OrderedPlace place = seek_proof_map(tree_ptr, key_ptr);
    if (place.entry != address()) {
        address old = unsafe_position<ProofMapRow>(place.entry).value;
        unsafe_position<ProofMapRow>(place.entry).value = copy;
        if (old != address()) { ops.drop(old); free_bytes(old); }
        return;
    }
    address slot = ordered_tree_insert_slot(tree_ptr, proof_map_row_stride(), place.parent, place.order);
    unsafe_position<ProofMapRow>(slot) = ProofMapRow(unsafe_position<IdentityKey>(key_ptr), copy);
}

extern "C" void proof_map_insert_move(address tree_ptr, address key_ptr, address val_src, ProofMapOps ops) on cpu
    requires nonzero(ops.drop) {
    address copy = alloc_bytes(ops.size);
    copy_bytes(copy, val_src, ops.size);
    OrderedPlace place = seek_proof_map(tree_ptr, key_ptr);
    if (place.entry != address()) {
        address old = unsafe_position<ProofMapRow>(place.entry).value;
        unsafe_position<ProofMapRow>(place.entry).value = copy;
        if (old != address()) { ops.drop(old); free_bytes(old); }
        return;
    }
    address slot = ordered_tree_insert_slot(tree_ptr, proof_map_row_stride(), place.parent, place.order);
    unsafe_position<ProofMapRow>(slot) = ProofMapRow(unsafe_position<IdentityKey>(key_ptr), copy);
}

extern "C" void proof_map_normalize(address normal, address tree_ptr, ProofMapOps ops) on cpu
    requires nonzero(ops.normalize) {
    u64 stride = proof_map_row_stride();
    FactCursor c = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address e = ordered_tree_step(tree_ptr, stride, address_of(c), 0);
        if (e == address()) { break; }
        ops.normalize(normal, unsafe_position<ProofMapRow>(e).value);
    }
}

extern "C" void proof_map_write(address tree_ptr, address output, ProofMapOps ops,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(ops.write) requires nonzero(append) {
    wide(unsafe_position<OrderedTree>(tree_ptr).count, output, append);
    u64 stride = proof_map_row_stride();
    FactCursor c = ordered_tree_cursor(tree_ptr, stride);
    while (true) {
        address e = ordered_tree_step(tree_ptr, stride, address_of(c), 0);
        if (e == address()) { break; }
        numeric_write_identity_key(e, output, append);
        ops.write(unsafe_position<ProofMapRow>(e).value, output);
    }
}

extern "C" ReadStatus proof_map_read(Bytes input, inout u64 position, address context, address tree_ptr,
    ProofMapOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.read) {
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return count.status; }
    if (count.value > (input.count - position) / 4u64) { return ReadStatus::Truncated; }
    OrderedTree result = empty_tree();
    address key_buf = alloc_bytes(size_of<IdentityKey>());
    u64 index = 0u64;
    while (index < count.value) {
        let s0 = numeric_read_identity_key(input, position, key_buf);
        if (s0 != ReadStatus::Success) {
            free_bytes(key_buf);
            proof_map_drop(address_of(result), ops.drop);
            return s0;
        }
        address val_buf = alloc_bytes(ops.size);
        let s1 = ops.read(context, val_buf);
        if (s1 != ReadStatus::Success) {
            free_bytes(val_buf);
            free_bytes(key_buf);
            proof_map_drop(address_of(result), ops.drop);
            return s1;
        }
        OrderedPlace place = seek_proof_map(address_of(result), key_buf);
        if (place.entry != address()) {
            address old = unsafe_position<ProofMapRow>(place.entry).value;
            unsafe_position<ProofMapRow>(place.entry).value = val_buf;
            if (old != address()) { ops.drop(old); free_bytes(old); }
        } else {
            address slot = ordered_tree_insert_slot(address_of(result), proof_map_row_stride(), place.parent, place.order);
            unsafe_position<ProofMapRow>(slot) = ProofMapRow(unsafe_position<IdentityKey>(key_buf), val_buf);
        }
        index += 1u64;
    }
    free_bytes(key_buf);
    proof_map_drop(tree_ptr, ops.drop);
    unsafe_position<OrderedTree>(tree_ptr) = result;
    return ReadStatus::Success;
}

// --- 3. ResidencyOutput (104B #[repr(C)]) ---

extern "C" void residency_output_drop(address out_ptr, cfn<void,address> drop_shared_args,
    cfn<void,address> drop_proof) on cpu
    requires nonzero(drop_shared_args) requires nonzero(drop_proof) {
    residency_name_drop(out_ptr);
    residency_parts_drop(unsafe_address(address_bits(out_ptr) + 40u64));
    drop_shared_args(unsafe_address(address_bits(out_ptr) + 64u64));
    proof_map_drop(unsafe_address(address_bits(out_ptr) + 72u64), drop_proof);
}

extern "C" void residency_output_clone(address src_ptr, address dst_ptr,
    cfn<void,address,address> clone_shared_args, ProofMapOps proof_ops) on cpu
    requires nonzero(clone_shared_args) requires nonzero(proof_ops.clone) {
    residency_name_clone(src_ptr, dst_ptr);
    unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(dst_ptr) + 24u64)) =
        unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(src_ptr) + 24u64));
    residency_parts_clone(unsafe_address(address_bits(src_ptr) + 40u64), unsafe_address(address_bits(dst_ptr) + 40u64));
    clone_shared_args(unsafe_address(address_bits(src_ptr) + 64u64), unsafe_address(address_bits(dst_ptr) + 64u64));
    proof_map_clone(unsafe_address(address_bits(src_ptr) + 72u64), unsafe_address(address_bits(dst_ptr) + 72u64), proof_ops);
}

extern "C" i32 residency_output_compare(address left_ptr, address right_ptr,
    cfn<address,address> shared_args_tree, ResidencyOutputOps output_ops, ProofMapOps proof_ops) on cpu
    requires nonzero(shared_args_tree) requires nonzero(output_ops.compare) requires nonzero(proof_ops.compare) {
    i32 c0 = residency_name_compare(left_ptr, right_ptr);
    if (c0 != i32(0)) { return c0; }
    let ka = unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(left_ptr) + 24u64));
    let kb = unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(right_ptr) + 24u64));
    if (ka.tag != kb.tag) { return ka.tag < kb.tag ? i32(-1) : i32(1); }
    if (ka.tag == 1 && ka.parameter != kb.parameter) { return cmp_u64(ka.parameter, kb.parameter); }
    let fa = unsafe_position<Rows>(unsafe_address(address_bits(left_ptr) + 40u64));
    let fb = unsafe_position<Rows>(unsafe_address(address_bits(right_ptr) + 40u64));
    i32 c2 = residency_parts_compare(fa.data, fa.count, fb.data, fb.count);
    if (c2 != i32(0)) { return c2; }
    address aa = shared_args_tree(unsafe_address(address_bits(left_ptr) + 64u64));
    address ab = shared_args_tree(unsafe_address(address_bits(right_ptr) + 64u64));
    i32 c3 = residency_arguments_compare(aa, ab, output_ops);
    if (c3 != i32(0)) { return c3; }
    return proof_map_compare(unsafe_address(address_bits(left_ptr) + 72u64),
        unsafe_address(address_bits(right_ptr) + 72u64), proof_ops);
}

extern "C" void residency_output_normalize(address normal, address out_ptr,
    cfn<address,address> make_mut_shared_args, ResidencyOutputOps output_ops, ProofMapOps proof_ops) on cpu
    requires nonzero(make_mut_shared_args) requires nonzero(output_ops.drop)
    requires nonzero(output_ops.compare) requires nonzero(output_ops.normalize)
    requires nonzero(proof_ops.normalize) {
    address args_tree = make_mut_shared_args(unsafe_address(address_bits(out_ptr) + 64u64));
    residency_arguments_normalize(normal, args_tree, output_ops);
    proof_map_normalize(normal, unsafe_address(address_bits(out_ptr) + 72u64), proof_ops);
}

extern "C" void residency_output_write(address out_ptr, address output,
    cfn<address,address> shared_args_tree, ResidencyOutputOps output_ops, ProofMapOps proof_ops,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(shared_args_tree) requires nonzero(output_ops.write)
    requires nonzero(proof_ops.write) requires nonzero(append) {
    residency_name_write(out_ptr, output, append);
    let kind = unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(out_ptr) + 24u64));
    word(kind.tag, output, append);
    if (kind.tag == 1) { wide(kind.parameter, output, append); }
    let fields = unsafe_position<Rows>(unsafe_address(address_bits(out_ptr) + 40u64));
    wide(fields.count, output, append);
    u64 i = 0u64;
    while (i < fields.count) {
        residency_part_write(unsafe_address(address_bits(fields.data) + i * size_of<ResidencyPart>()), output, append);
        i += 1u64;
    }
    address args_tree = shared_args_tree(unsafe_address(address_bits(out_ptr) + 64u64));
    residency_arguments_write(args_tree, output, output_ops, append);
    proof_map_write(unsafe_address(address_bits(out_ptr) + 72u64), output, proof_ops, append);
}

extern "C" ReadStatus residency_output_read(Bytes input, inout u64 position, address context, address out_ptr,
    cfn<void,address,address> wrap_shared_args, cfn<void,address> drop_shared_args,
    ResidencyOutputOps output_ops, ProofMapOps proof_ops, inout u32 invalid_reference) on cpu
    requires nonzero(wrap_shared_args) requires nonzero(drop_shared_args)
    requires nonzero(output_ops.drop) requires nonzero(output_ops.compare) requires nonzero(output_ops.read)
    requires nonzero(proof_ops.drop) requires nonzero(proof_ops.read) {
    Rows name = empty_rows();
    let s0 = residency_name_read(input, position, address_of(name));
    if (s0 != ReadStatus::Success) { return s0; }
    let ktag = fixed_value(input, position, 4);
    if (ktag.status != ReadStatus::Success) { residency_name_drop(address_of(name)); return ktag.status; }
    if (ktag.value > 1u64) { residency_name_drop(address_of(name)); return ReadStatus::ContractResidencyOutputKind; }
    u64 kparam = 0u64;
    if (ktag.value == 1u64) {
        let kp = fixed_value(input, position, 8);
        if (kp.status != ReadStatus::Success) { residency_name_drop(address_of(name)); return kp.status; }
        kparam = kp.value;
    }
    ResidencyOutputKind kind = ResidencyOutputKind(u32(ktag.value), 0, kparam);
    let fcount = fixed_value(input, position, 8);
    if (fcount.status != ReadStatus::Success) { residency_name_drop(address_of(name)); return fcount.status; }
    if (fcount.value > (input.count - position) / 4u64) { residency_name_drop(address_of(name)); return ReadStatus::Truncated; }
    Rows fields = empty_rows();
    address part_buf = alloc_bytes(size_of<ResidencyPart>());
    u64 fi = 0u64;
    while (fi < fcount.value) {
        let sp = residency_part_read(input, position, part_buf);
        if (sp != ReadStatus::Success) {
            free_bytes(part_buf);
            residency_parts_drop(address_of(fields));
            residency_name_drop(address_of(name));
            return sp;
        }
        residency_parts_push(address_of(fields), part_buf);
        fi += 1u64;
    }
    free_bytes(part_buf);
    address args_tree_ptr = alloc_bytes(size_of<OrderedTree>());
    unsafe_position<OrderedTree>(args_tree_ptr) = empty_tree();
    let s3 = residency_arguments_read(input, position, context, args_tree_ptr, output_ops, invalid_reference);
    if (s3 != ReadStatus::Success) {
        free_bytes(args_tree_ptr);
        residency_parts_drop(address_of(fields));
        residency_name_drop(address_of(name));
        return s3;
    }
    OrderedTree bindings = empty_tree();
    let s4 = proof_map_read(input, position, context, address_of(bindings), proof_ops);
    if (s4 != ReadStatus::Success) {
        residency_arguments_drop(args_tree_ptr, output_ops);
        free_bytes(args_tree_ptr);
        residency_parts_drop(address_of(fields));
        residency_name_drop(address_of(name));
        return s4;
    }
    residency_output_drop(out_ptr, drop_shared_args, proof_ops.drop);
    unsafe_position<Rows>(out_ptr) = name;
    unsafe_position<ResidencyOutputKind>(unsafe_address(address_bits(out_ptr) + 24u64)) = kind;
    unsafe_position<Rows>(unsafe_address(address_bits(out_ptr) + 40u64)) = fields;
    wrap_shared_args(args_tree_ptr, unsafe_address(address_bits(out_ptr) + 64u64));
    free_bytes(args_tree_ptr);
    unsafe_position<OrderedTree>(unsafe_address(address_bits(out_ptr) + 72u64)) = bindings;
    return ReadStatus::Success;
}
