module codec.native_code_store;
import blink.windows.native_rows;
import blink.unicode_scalar;

struct StoredNcReloc {
    u64 offset;
    u32 kind;
    u32 scalar;
    u64 first_off;
    u64 first_len;
    u64 second_off;
    u64 second_len;
};

struct StoredNcCall {
    u64 offset;
    u32 direct;
    u32 reserved;
};

struct StoredNcTailRef {
    u64 target;
    u64 field_start;
    u64 field_count;
};

struct NativeCodeStore {
    Rows bytes;
    Rows unwind;
    Rows relocs;
    Rows calls;
    Rows text;
    u64 function_end;
    u32 stack_bytes;
    u32 has_tails;
    Rows tails;
    u32 has_refs;
    u32 has_saved_sources;
    Rows tail_refs;
    Rows ref_fields;
    Rows saved_abi;
    Rows saved_ops;
};

address ptr_add(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

address row_ptr(Rows rows, u64 index, u64 stride) on cpu {
    return ptr_add(rows.data, index * stride);
}

void ensure_capacity(inout Rows rows, u64 needed, u64 stride) on cpu requires nonzero(stride) {
    if (needed <= rows.capacity) { return; }
    u64 cap = rows.capacity;
    if (cap == 0u64) { cap = 8u64; }
    while (cap < needed) {
        if (cap > 0x7fffffffffffffffu64) { abort_memory(); }
        cap = cap * 2u64;
    }
    if (cap > 0xffffffffffffffffu64 / stride) { abort_memory(); }
    u64 total = cap * stride;
    address next = address_bits(rows.data) == 0u64 ? alloc_bytes(total) : realloc_bytes(rows.data, total);
    if (address_bits(next) == 0u64) { abort_memory(); }
    rows.data = next;
    rows.capacity = cap;
}

u64 append_blob(inout Rows buf, address src, u64 len) on cpu {
    u64 off = buf.count;
    if (len == 0u64) { return off; }
    if (len > 0xffffffffffffffffu64 - off) { abort_memory(); }
    ensure_capacity(buf, off + len, 1u64);
    copy_bytes(ptr_add(buf.data, off), src, len);
    buf.count = off + len;
    return off;
}

Rows clone_rows(Rows src, u64 stride) on cpu requires nonzero(stride) {
    if (src.count == 0u64) { return empty_rows(); }
    if (src.count > 0xffffffffffffffffu64 / stride) { abort_memory(); }
    u64 total = src.count * stride;
    address mem = alloc_bytes(total);
    if (address_bits(mem) == 0u64) { abort_memory(); }
    copy_bytes(mem, src.data, total);
    return Rows(mem, src.count, src.count);
}

NcBytes slice_arena(Rows arena, u64 off, u64 len) on cpu {
    if (len == 0u64) { return NcBytes(address(), 0u64); }
    return NcBytes(ptr_add(arena.data, off), len);
}

bool valid_utf8(address data, u64 len) on cpu {
    u64 pos = 0u64;
    while (pos < len) {
        u64 avail = len - pos;
        u32 b0 = u32(unsafe_position<u8>(ptr_add(data, pos)));
        u32 b1 = avail > 1u64 ? u32(unsafe_position<u8>(ptr_add(data, pos + 1u64))) : 0;
        u32 b2 = avail > 2u64 ? u32(unsafe_position<u8>(ptr_add(data, pos + 2u64))) : 0;
        u32 b3 = avail > 3u64 ? u32(unsafe_position<u8>(ptr_add(data, pos + 3u64))) : 0;
        Utf8Prefix p = utf8_prefix(b0, b1, b2, b3, avail);
        if (p.issue != Utf8Issue::None || p.bytes == 0) { return false; }
        pos += u64(p.bytes);
    }
    return true;
}

extern "C" address native_code_empty() on cpu {
    address mem = alloc_zeroed(size_of<NativeCodeStore>());
    if (address_bits(mem) == 0u64) { abort_memory(); }
    return mem;
}

extern "C" address native_code_for_emission() on cpu {
    address mem = native_code_empty();
    unsafe_position<NativeCodeStore>(mem).has_tails = 1;
    unsafe_position<NativeCodeStore>(mem).has_refs = 1;
    return mem;
}

void clone_core_rows(address dst, address src) on cpu {
    unsafe_position<NativeCodeStore>(dst).bytes = clone_rows(unsafe_position<NativeCodeStore>(src).bytes, 1u64);
    unsafe_position<NativeCodeStore>(dst).unwind = clone_rows(unsafe_position<NativeCodeStore>(src).unwind, 1u64);
    unsafe_position<NativeCodeStore>(dst).relocs = clone_rows(unsafe_position<NativeCodeStore>(src).relocs, size_of<StoredNcReloc>());
    unsafe_position<NativeCodeStore>(dst).calls = clone_rows(unsafe_position<NativeCodeStore>(src).calls, size_of<StoredNcCall>());
    unsafe_position<NativeCodeStore>(dst).text = clone_rows(unsafe_position<NativeCodeStore>(src).text, 1u64);
    unsafe_position<NativeCodeStore>(dst).function_end = unsafe_position<NativeCodeStore>(src).function_end;
    unsafe_position<NativeCodeStore>(dst).stack_bytes = unsafe_position<NativeCodeStore>(src).stack_bytes;
}

void clone_obs_rows(address dst, address src) on cpu {
    unsafe_position<NativeCodeStore>(dst).has_tails = unsafe_position<NativeCodeStore>(src).has_tails;
    unsafe_position<NativeCodeStore>(dst).tails = clone_rows(unsafe_position<NativeCodeStore>(src).tails, size_of<NcTailRegion>());
    unsafe_position<NativeCodeStore>(dst).has_refs = unsafe_position<NativeCodeStore>(src).has_refs;
    unsafe_position<NativeCodeStore>(dst).has_saved_sources = unsafe_position<NativeCodeStore>(src).has_saved_sources;
    unsafe_position<NativeCodeStore>(dst).tail_refs = clone_rows(unsafe_position<NativeCodeStore>(src).tail_refs, size_of<StoredNcTailRef>());
    unsafe_position<NativeCodeStore>(dst).ref_fields = clone_rows(unsafe_position<NativeCodeStore>(src).ref_fields, 8u64);
    unsafe_position<NativeCodeStore>(dst).saved_abi = clone_rows(unsafe_position<NativeCodeStore>(src).saved_abi, 1u64);
    unsafe_position<NativeCodeStore>(dst).saved_ops = clone_rows(unsafe_position<NativeCodeStore>(src).saved_ops, 1u64);
}

extern "C" address native_code_clone(address handle) on cpu {
    address out = native_code_empty();
    if (address_bits(handle) == 0u64) { return out; }
    clone_core_rows(out, handle);
    clone_obs_rows(out, handle);
    return out;
}

extern "C" void native_code_drop(address handle) on cpu {
    if (address_bits(handle) == 0u64) { return; }
    free_bytes(unsafe_position<NativeCodeStore>(handle).bytes.data);
    free_bytes(unsafe_position<NativeCodeStore>(handle).unwind.data);
    free_bytes(unsafe_position<NativeCodeStore>(handle).relocs.data);
    free_bytes(unsafe_position<NativeCodeStore>(handle).calls.data);
    free_bytes(unsafe_position<NativeCodeStore>(handle).text.data);
    free_bytes(unsafe_position<NativeCodeStore>(handle).tails.data);
    free_bytes(unsafe_position<NativeCodeStore>(handle).tail_refs.data);
    free_bytes(unsafe_position<NativeCodeStore>(handle).ref_fields.data);
    free_bytes(unsafe_position<NativeCodeStore>(handle).saved_abi.data);
    free_bytes(unsafe_position<NativeCodeStore>(handle).saved_ops.data);
    free_bytes(handle);
}

extern "C" address native_code_take_layout(address handle) on cpu {
    if (address_bits(handle) == 0u64) { return address(); }
    if (unsafe_position<NativeCodeStore>(handle).has_tails == 0) { return address(); }
    address out = native_code_empty();
    unsafe_position<NativeCodeStore>(out).has_tails = 1;
    unsafe_position<NativeCodeStore>(out).tails = unsafe_position<NativeCodeStore>(handle).tails;
    unsafe_position<NativeCodeStore>(out).has_refs = unsafe_position<NativeCodeStore>(handle).has_refs;
    unsafe_position<NativeCodeStore>(out).tail_refs = unsafe_position<NativeCodeStore>(handle).tail_refs;
    unsafe_position<NativeCodeStore>(out).ref_fields = unsafe_position<NativeCodeStore>(handle).ref_fields;
    unsafe_position<NativeCodeStore>(out).has_saved_sources = unsafe_position<NativeCodeStore>(handle).has_saved_sources;
    unsafe_position<NativeCodeStore>(out).saved_abi = unsafe_position<NativeCodeStore>(handle).saved_abi;
    unsafe_position<NativeCodeStore>(out).saved_ops = unsafe_position<NativeCodeStore>(handle).saved_ops;

    unsafe_position<NativeCodeStore>(handle).has_tails = 0;
    unsafe_position<NativeCodeStore>(handle).tails = empty_rows();
    unsafe_position<NativeCodeStore>(handle).has_refs = 0;
    unsafe_position<NativeCodeStore>(handle).tail_refs = empty_rows();
    unsafe_position<NativeCodeStore>(handle).ref_fields = empty_rows();
    unsafe_position<NativeCodeStore>(handle).has_saved_sources = 0;
    unsafe_position<NativeCodeStore>(handle).saved_abi = empty_rows();
    unsafe_position<NativeCodeStore>(handle).saved_ops = empty_rows();
    return out;
}

extern "C" NcSummary native_code_summary(address handle) on cpu {
    Rows bytes = unsafe_position<NativeCodeStore>(handle).bytes;
    Rows unwind = unsafe_position<NativeCodeStore>(handle).unwind;
    Rows tails = unsafe_position<NativeCodeStore>(handle).tails;
    Rows saved_abi = unsafe_position<NativeCodeStore>(handle).saved_abi;
    Rows saved_ops = unsafe_position<NativeCodeStore>(handle).saved_ops;
    return NcSummary(
        NcBytes(bytes.data, bytes.count),
        NcBytes(unwind.data, unwind.count),
        NcBytes(tails.data, tails.count),
        NcBytes(saved_abi.data, saved_abi.count),
        NcBytes(saved_ops.data, saved_ops.count),
        unsafe_position<NativeCodeStore>(handle).function_end,
        unsafe_position<NativeCodeStore>(handle).relocs.count,
        unsafe_position<NativeCodeStore>(handle).calls.count,
        unsafe_position<NativeCodeStore>(handle).tail_refs.count,
        unsafe_position<NativeCodeStore>(handle).stack_bytes,
        unsafe_position<NativeCodeStore>(handle).has_tails,
        unsafe_position<NativeCodeStore>(handle).has_refs,
        unsafe_position<NativeCodeStore>(handle).has_saved_sources
    );
}

extern "C" NcRelocView native_code_reloc(address handle, u64 index) on cpu {
    StoredNcReloc r = unsafe_position<StoredNcReloc>(row_ptr(unsafe_position<NativeCodeStore>(handle).relocs, index, size_of<StoredNcReloc>()));
    Rows text = unsafe_position<NativeCodeStore>(handle).text;
    return NcRelocView(
        r.offset, r.kind, r.scalar,
        slice_arena(text, r.first_off, r.first_len),
        slice_arena(text, r.second_off, r.second_len)
    );
}

extern "C" NcCallView native_code_call(address handle, u64 index) on cpu {
    StoredNcCall c = unsafe_position<StoredNcCall>(row_ptr(unsafe_position<NativeCodeStore>(handle).calls, index, size_of<StoredNcCall>()));
    return NcCallView(c.offset, c.direct, 0);
}

extern "C" NcRefView native_code_ref(address handle, u64 index) on cpu {
    StoredNcTailRef r = unsafe_position<StoredNcTailRef>(row_ptr(unsafe_position<NativeCodeStore>(handle).tail_refs, index, size_of<StoredNcTailRef>()));
    Rows fields = unsafe_position<NativeCodeStore>(handle).ref_fields;
    address data = r.field_count != 0u64 ? ptr_add(fields.data, r.field_start * 8u64) : address();
    return NcRefView(r.target, NcBytes(data, r.field_count));
}

extern "C" NcCodeBuf native_code_reserve_bytes(address handle, u64 extra) on cpu {
    Rows bytes = unsafe_position<NativeCodeStore>(handle).bytes;
    if (extra > 0xffffffffffffffffu64 - bytes.count) { abort_memory(); }
    ensure_capacity(bytes, bytes.count + extra, 1u64);
    unsafe_position<NativeCodeStore>(handle).bytes = bytes;
    return NcCodeBuf(bytes.data, bytes.count);
}

extern "C" void native_code_commit_bytes(address handle, u64 new_len) on cpu {
    unsafe_position<NativeCodeStore>(handle).bytes.count = new_len;
}

extern "C" void native_code_append_bytes(address handle, address data, u64 len) on cpu {
    Rows bytes = unsafe_position<NativeCodeStore>(handle).bytes;
    append_blob(bytes, data, len);
    unsafe_position<NativeCodeStore>(handle).bytes = bytes;
}

extern "C" void native_code_push_reloc(
    address handle,
    u64 offset,
    u32 kind,
    u32 scalar,
    address first_data,
    u64 first_len,
    address second_data,
    u64 second_len
) on cpu {
    Rows text = unsafe_position<NativeCodeStore>(handle).text;
    u64 f_off = append_blob(text, first_data, first_len);
    u64 s_off = append_blob(text, second_data, second_len);
    Rows relocs = unsafe_position<NativeCodeStore>(handle).relocs;
    ensure_capacity(relocs, relocs.count + 1u64, size_of<StoredNcReloc>());
    unsafe_position<StoredNcReloc>(row_ptr(relocs, relocs.count, size_of<StoredNcReloc>())) = StoredNcReloc(
        offset, kind, scalar, f_off, first_len, s_off, second_len
    );
    relocs.count += 1u64;
    unsafe_position<NativeCodeStore>(handle).relocs = relocs;
    unsafe_position<NativeCodeStore>(handle).text = text;
}

extern "C" void native_code_push_call(address handle, u64 offset, u32 direct) on cpu {
    Rows calls = unsafe_position<NativeCodeStore>(handle).calls;
    ensure_capacity(calls, calls.count + 1u64, size_of<StoredNcCall>());
    unsafe_position<StoredNcCall>(row_ptr(calls, calls.count, size_of<StoredNcCall>())) = StoredNcCall(offset, direct, 0);
    calls.count += 1u64;
    unsafe_position<NativeCodeStore>(handle).calls = calls;
}

extern "C" NcTailStorage native_code_reserve_tail(
    address handle, u64 bytes_extra, u64 regions_count, u64 refs_count, u64 unwind_extra
) on cpu {
    Rows bytes = unsafe_position<NativeCodeStore>(handle).bytes;
    if (bytes_extra > 0xffffffffffffffffu64 - bytes.count) { abort_memory(); }
    ensure_capacity(bytes, bytes.count + bytes_extra, 1u64);
    unsafe_position<NativeCodeStore>(handle).bytes = bytes;

    Rows tails = unsafe_position<NativeCodeStore>(handle).tails;
    ensure_capacity(tails, regions_count, size_of<NcTailRegion>());
    unsafe_position<NativeCodeStore>(handle).tails = tails;

    Rows refs = unsafe_position<NativeCodeStore>(handle).tail_refs;
    ensure_capacity(refs, refs_count, size_of<StoredNcTailRef>());
    unsafe_position<NativeCodeStore>(handle).tail_refs = refs;

    Rows unwind = unsafe_position<NativeCodeStore>(handle).unwind;
    if (unwind_extra > 0xffffffffffffffffu64 - unwind.count) { abort_memory(); }
    ensure_capacity(unwind, unwind.count + unwind_extra, 1u64);
    unsafe_position<NativeCodeStore>(handle).unwind = unwind;

    return NcTailStorage(bytes.data, tails.data, unwind.data);
}

extern "C" NcTailRefOut native_code_reserve_tail_fields(address handle, u64 target, u64 count) on cpu {
    Rows refs = unsafe_position<NativeCodeStore>(handle).tail_refs;
    Rows fields = unsafe_position<NativeCodeStore>(handle).ref_fields;
    u64 start = fields.count;
    if (count > 0xffffffffffffffffu64 - start) { abort_memory(); }
    ensure_capacity(fields, start + count, 8u64);
    ensure_capacity(refs, refs.count + 1u64, size_of<StoredNcTailRef>());
    unsafe_position<StoredNcTailRef>(row_ptr(refs, refs.count, size_of<StoredNcTailRef>())) = StoredNcTailRef(target, start, 0u64);
    refs.count += 1u64;
    unsafe_position<NativeCodeStore>(handle).tail_refs = refs;
    unsafe_position<NativeCodeStore>(handle).ref_fields = fields;
    address out_fields = count != 0u64 ? ptr_add(fields.data, start * 8u64) : fields.data;
    return NcTailRefOut(out_fields, handle);
}

extern "C" void native_code_publish_tail_ref(address handle, u64 count) on cpu {
    Rows refs = unsafe_position<NativeCodeStore>(handle).tail_refs;
    if (refs.count == 0u64) { return; }
    address last = row_ptr(refs, refs.count - 1u64, size_of<StoredNcTailRef>());
    unsafe_position<StoredNcTailRef>(last).field_count = count;
    unsafe_position<NativeCodeStore>(handle).ref_fields.count += count;
}

extern "C" void native_code_complete_tail(address handle, NcCodeTail facts) on cpu {
    unsafe_position<NativeCodeStore>(handle).bytes.count = facts.end;
    unsafe_position<NativeCodeStore>(handle).tails.count = facts.region_count;
    unsafe_position<NativeCodeStore>(handle).has_tails = 1;
    unsafe_position<NativeCodeStore>(handle).has_refs = 1;
    unsafe_position<NativeCodeStore>(handle).unwind.count = facts.unwind_bytes;
    unsafe_position<NativeCodeStore>(handle).function_end = facts.function_end;
    unsafe_position<NativeCodeStore>(handle).stack_bytes = facts.stack_bytes;
}

extern "C" NcLeafOut native_code_reserve_leaf(address handle, u64 bytes_extra, u64 regions_count) on cpu {
    Rows bytes = unsafe_position<NativeCodeStore>(handle).bytes;
    if (bytes_extra > 0xffffffffffffffffu64 - bytes.count) { abort_memory(); }
    ensure_capacity(bytes, bytes.count + bytes_extra, 1u64);
    unsafe_position<NativeCodeStore>(handle).bytes = bytes;

    Rows unwind = unsafe_position<NativeCodeStore>(handle).unwind;
    ensure_capacity(unwind, unwind.count + 20u64, 1u64);
    unsafe_position<NativeCodeStore>(handle).unwind = unwind;

    Rows tails = unsafe_position<NativeCodeStore>(handle).tails;
    ensure_capacity(tails, regions_count, size_of<NcTailRegion>());
    unsafe_position<NativeCodeStore>(handle).tails = tails;

    return NcLeafOut(bytes.data, unwind.data, tails.data);
}

void replace_blob_rows(inout Rows dst, NcBytes src) on cpu {
    dst.count = 0u64;
    if (src.length != 0u64) {
        ensure_capacity(dst, src.length, 1u64);
        copy_bytes(dst.data, src.data, src.length);
        dst.count = src.length;
    }
}

void copy_restored_refs(address handle, u32 has_refs, NcBytes refs) on cpu {
    Rows out_refs = unsafe_position<NativeCodeStore>(handle).tail_refs;
    Rows out_fields = unsafe_position<NativeCodeStore>(handle).ref_fields;
    out_refs.count = 0u64;
    out_fields.count = 0u64;
    unsafe_position<NativeCodeStore>(handle).has_refs = has_refs;
    if (has_refs != 0 && refs.length != 0u64) {
        ensure_capacity(out_refs, refs.length, size_of<StoredNcTailRef>());
        u64 i = 0u64;
        while (i < refs.length) {
            NcRestoredRef row = unsafe_position<NcRestoredRef>(ptr_add(refs.data, i * size_of<NcRestoredRef>()));
            u64 f_start = out_fields.count;
            u64 f_cnt = row.fields.length;
            if (f_cnt != 0u64) {
                ensure_capacity(out_fields, f_start + f_cnt, 8u64);
                copy_bytes(ptr_add(out_fields.data, f_start * 8u64), row.fields.data, f_cnt * 8u64);
                out_fields.count = f_start + f_cnt;
            }
            unsafe_position<StoredNcTailRef>(row_ptr(out_refs, i, size_of<StoredNcTailRef>())) = StoredNcTailRef(row.target, f_start, f_cnt);
            i += 1u64;
        }
        out_refs.count = refs.length;
    }
    unsafe_position<NativeCodeStore>(handle).tail_refs = out_refs;
    unsafe_position<NativeCodeStore>(handle).ref_fields = out_fields;
}

extern "C" void native_code_apply_restored(
    address handle,
    NcBytes tails,
    u32 has_refs,
    NcBytes refs,
    NcBytes abi,
    NcBytes ops
) on cpu {
    Rows out_tails = unsafe_position<NativeCodeStore>(handle).tails;
    out_tails.count = 0u64;
    if (tails.length != 0u64) {
        ensure_capacity(out_tails, tails.length, size_of<NcTailRegion>());
        copy_bytes(out_tails.data, tails.data, tails.length * size_of<NcTailRegion>());
        out_tails.count = tails.length;
    }
    unsafe_position<NativeCodeStore>(handle).tails = out_tails;
    unsafe_position<NativeCodeStore>(handle).has_tails = 1;

    copy_restored_refs(handle, has_refs, refs);

    Rows saved_abi = unsafe_position<NativeCodeStore>(handle).saved_abi;
    replace_blob_rows(saved_abi, abi);
    unsafe_position<NativeCodeStore>(handle).saved_abi = saved_abi;

    Rows saved_ops = unsafe_position<NativeCodeStore>(handle).saved_ops;
    replace_blob_rows(saved_ops, ops);
    unsafe_position<NativeCodeStore>(handle).saved_ops = saved_ops;
    unsafe_position<NativeCodeStore>(handle).has_saved_sources = 1;
}

extern "C" void native_code_set_saved_sources(address handle, NcBytes abi, NcBytes ops) on cpu {
    Rows saved_abi = unsafe_position<NativeCodeStore>(handle).saved_abi;
    replace_blob_rows(saved_abi, abi);
    unsafe_position<NativeCodeStore>(handle).saved_abi = saved_abi;
    Rows saved_ops = unsafe_position<NativeCodeStore>(handle).saved_ops;
    replace_blob_rows(saved_ops, ops);
    unsafe_position<NativeCodeStore>(handle).saved_ops = saved_ops;
    unsafe_position<NativeCodeStore>(handle).has_saved_sources = (abi.length != 0u64 || ops.length != 0u64) ? 1 : 0;
}

extern "C" void native_code_encode_tail_refs(
    address handle,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append) {
    if (unsafe_position<NativeCodeStore>(handle).has_refs == 0) {
        byte(u8(0), output, append);
        return;
    }
    byte(u8(1), output, append);
    Rows refs = unsafe_position<NativeCodeStore>(handle).tail_refs;
    Rows fields = unsafe_position<NativeCodeStore>(handle).ref_fields;
    wide(refs.count, output, append);
    u64 i = 0u64;
    while (i < refs.count) {
        StoredNcTailRef r = unsafe_position<StoredNcTailRef>(row_ptr(refs, i, size_of<StoredNcTailRef>()));
        wide(r.target, output, append);
        wide(r.field_count, output, append);
        u64 j = 0u64;
        while (j < r.field_count) {
            u64 v = unsafe_position<u64>(ptr_add(fields.data, (r.field_start + j) * 8u64));
            wide(v, output, append);
            j += 1u64;
        }
        i += 1u64;
    }
}

extern "C" void native_code_encode_saved_sources(
    address handle,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append) {
    Rows abi = unsafe_position<NativeCodeStore>(handle).saved_abi;
    Rows ops = unsafe_position<NativeCodeStore>(handle).saved_ops;
    byte(u8(abi.count != 0u64), output, append);
    if (abi.count != 0u64) {
        append(output, abi.data, abi.count);
    }
    byte(u8(ops.count != 0u64), output, append);
    if (ops.count != 0u64) {
        append(output, ops.data, ops.count);
    }
}

void write_counted(NcBytes s, address output, cfn<void, address, address, u64> append) on cpu requires nonzero(append) {
    wide(s.length, output, append);
    if (s.length != 0u64) {
        append(output, s.data, s.length);
    }
}

void write_nc_relocs(address handle, address output, cfn<void, address, address, u64> append) on cpu requires nonzero(append) {
    Rows relocs = unsafe_position<NativeCodeStore>(handle).relocs;
    Rows text = unsafe_position<NativeCodeStore>(handle).text;
    wide(relocs.count, output, append);
    u64 i = 0u64;
    while (i < relocs.count) {
        StoredNcReloc r = unsafe_position<StoredNcReloc>(row_ptr(relocs, i, size_of<StoredNcReloc>()));
        wide(r.offset, output, append);
        word(r.kind, output, append);
        if (r.kind == 0) {
            word(r.scalar, output, append);
        } else if (r.kind == 1) {
            write_counted(slice_arena(text, r.first_off, r.first_len), output, append);
            write_counted(slice_arena(text, r.second_off, r.second_len), output, append);
        } else {
            write_counted(slice_arena(text, r.first_off, r.first_len), output, append);
        }
        i += 1u64;
    }
}

void write_nc_calls(address handle, address output, cfn<void, address, address, u64> append) on cpu requires nonzero(append) {
    Rows calls = unsafe_position<NativeCodeStore>(handle).calls;
    wide(calls.count, output, append);
    u64 i = 0u64;
    while (i < calls.count) {
        StoredNcCall c = unsafe_position<StoredNcCall>(row_ptr(calls, i, size_of<StoredNcCall>()));
        if (c.direct == 0) {
            byte(u8(0), output, append);
        } else {
            byte(u8(1), output, append);
            wide(c.offset, output, append);
        }
        i += 1u64;
    }
}

extern "C" void native_code_write(
    address handle,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append) {
    Rows bytes = unsafe_position<NativeCodeStore>(handle).bytes;
    write_counted(NcBytes(bytes.data, bytes.count), output, append);
    write_nc_relocs(handle, output, append);
    word(unsafe_position<NativeCodeStore>(handle).stack_bytes, output, append);
    write_nc_calls(handle, output, append);
    wide(unsafe_position<NativeCodeStore>(handle).function_end, output, append);
    Rows unwind = unsafe_position<NativeCodeStore>(handle).unwind;
    write_counted(NcBytes(unwind.data, unwind.count), output, append);
}

void buf_byte(inout Rows out, u8 v) on cpu {
    u8 tmp = v;
    append_blob(out, address_of(tmp), 1u64);
}

void buf_word(inout Rows out, u32 v) on cpu {
    u32 tmp = v;
    append_blob(out, address_of(tmp), 4u64);
}

void buf_wide(inout Rows out, u64 v) on cpu {
    u64 tmp = v;
    append_blob(out, address_of(tmp), 8u64);
}

void buf_counted(inout Rows out, NcBytes s) on cpu {
    buf_wide(out, s.length);
    if (s.length != 0u64) {
        append_blob(out, s.data, s.length);
    }
}

extern "C" NcBytes native_code_encode_bytes(address handle) on cpu {
    Rows out = empty_rows();
    Rows bytes = unsafe_position<NativeCodeStore>(handle).bytes;
    buf_counted(out, NcBytes(bytes.data, bytes.count));
    Rows relocs = unsafe_position<NativeCodeStore>(handle).relocs;
    Rows text = unsafe_position<NativeCodeStore>(handle).text;
    buf_wide(out, relocs.count);
    u64 i = 0u64;
    while (i < relocs.count) {
        StoredNcReloc r = unsafe_position<StoredNcReloc>(row_ptr(relocs, i, size_of<StoredNcReloc>()));
        buf_wide(out, r.offset);
        buf_word(out, r.kind);
        if (r.kind == 0) {
            buf_word(out, r.scalar);
        } else if (r.kind == 1) {
            buf_counted(out, slice_arena(text, r.first_off, r.first_len));
            buf_counted(out, slice_arena(text, r.second_off, r.second_len));
        } else {
            buf_counted(out, slice_arena(text, r.first_off, r.first_len));
        }
        i += 1u64;
    }
    buf_word(out, unsafe_position<NativeCodeStore>(handle).stack_bytes);
    Rows calls = unsafe_position<NativeCodeStore>(handle).calls;
    buf_wide(out, calls.count);
    i = 0u64;
    while (i < calls.count) {
        StoredNcCall c = unsafe_position<StoredNcCall>(row_ptr(calls, i, size_of<StoredNcCall>()));
        if (c.direct == 0) {
            buf_byte(out, u8(0));
        } else {
            buf_byte(out, u8(1));
            buf_wide(out, c.offset);
        }
        i += 1u64;
    }
    buf_wide(out, unsafe_position<NativeCodeStore>(handle).function_end);
    Rows unwind = unsafe_position<NativeCodeStore>(handle).unwind;
    buf_counted(out, NcBytes(unwind.data, unwind.count));
    return NcBytes(out.data, out.count);
}

extern "C" void native_code_free_bytes(address data) on cpu {
    free_bytes(data);
}

ReadStatus read_utf8_into(
    Bytes input,
    inout u64 position,
    address store,
    inout u64 out_off,
    inout u64 out_len,
    address fail_context,
    cfn<ReadStatus, address, address, u64> fail_utf8
) on cpu requires nonzero(fail_utf8) {
    ReadBytes raw = counted_bytes(input, position);
    if (raw.status != ReadStatus::Success) { return raw.status; }
    if (!valid_utf8(raw.value.data, raw.value.count)) {
        return fail_utf8(fail_context, raw.value.data, raw.value.count);
    }
    Rows text = unsafe_position<NativeCodeStore>(store).text;
    out_off = append_blob(text, raw.value.data, raw.value.count);
    out_len = raw.value.count;
    unsafe_position<NativeCodeStore>(store).text = text;
    return ReadStatus::Success;
}

ReadStatus read_nc_relocs(
    Bytes input,
    inout u64 position,
    address store,
    address fail_context,
    cfn<ReadStatus, address, address, u64> fail_utf8
) on cpu requires nonzero(fail_utf8) {
    ReadValue cnt = fixed_value(input, position, 8);
    if (cnt.status != ReadStatus::Success) { return cnt.status; }
    u64 i = 0u64;
    while (i < cnt.value) {
        ReadValue off = fixed_value(input, position, 8);
        if (off.status != ReadStatus::Success) { return off.status; }
        ReadValue tag = fixed_value(input, position, 4);
        if (tag.status != ReadStatus::Success) { return tag.status; }
        u32 scalar = 0;
        u64 f_off = 0u64;
        u64 f_len = 0u64;
        u64 s_off = 0u64;
        u64 s_len = 0u64;
        if (tag.value == 0u64) {
            ReadScalar sc = read_scalar(input, position);
            if (sc.status != ReadStatus::Success) { return sc.status; }
            scalar = u32(sc.value);
        } else if (tag.value == 1u64) {
            ReadStatus s0 = read_utf8_into(input, position, store, f_off, f_len, fail_context, fail_utf8);
            if (s0 != ReadStatus::Success) { return s0; }
            ReadStatus s1 = read_utf8_into(input, position, store, s_off, s_len, fail_context, fail_utf8);
            if (s1 != ReadStatus::Success) { return s1; }
        } else if (tag.value == 2u64) {
            ReadStatus s0 = read_utf8_into(input, position, store, f_off, f_len, fail_context, fail_utf8);
            if (s0 != ReadStatus::Success) { return s0; }
        } else {
            return ReadStatus::ResourceNativeSymbol;
        }
        Rows relocs = unsafe_position<NativeCodeStore>(store).relocs;
        ensure_capacity(relocs, relocs.count + 1u64, size_of<StoredNcReloc>());
        unsafe_position<StoredNcReloc>(row_ptr(relocs, relocs.count, size_of<StoredNcReloc>())) = StoredNcReloc(
            off.value, u32(tag.value), scalar, f_off, f_len, s_off, s_len
        );
        relocs.count += 1u64;
        unsafe_position<NativeCodeStore>(store).relocs = relocs;
        i += 1u64;
    }
    return ReadStatus::Success;
}

ReadStatus read_nc_calls(Bytes input, inout u64 position, address store) on cpu {
    ReadValue cnt = fixed_value(input, position, 8);
    if (cnt.status != ReadStatus::Success) { return cnt.status; }
    u64 i = 0u64;
    while (i < cnt.value) {
        ReadValue present = read_boolean(input, position);
        if (present.status != ReadStatus::Success) { return present.status; }
        u64 off = 0u64;
        if (present.value != 0u64) {
            ReadValue v = fixed_value(input, position, 8);
            if (v.status != ReadStatus::Success) { return v.status; }
            off = v.value;
        }
        native_code_push_call(store, off, u32(present.value));
        i += 1u64;
    }
    return ReadStatus::Success;
}

extern "C" ReadStatus native_code_read(
    Bytes input,
    inout u64 position,
    inout address handle,
    address fail_context,
    cfn<ReadStatus, address, address, u64> fail_utf8
) on cpu requires nonzero(fail_utf8) {
    address store = native_code_empty();
    ReadBytes code = counted_bytes(input, position);
    if (code.status != ReadStatus::Success) { native_code_drop(store); return code.status; }
    native_code_append_bytes(store, code.value.data, code.value.count);

    ReadStatus sr = read_nc_relocs(input, position, store, fail_context, fail_utf8);
    if (sr != ReadStatus::Success) { native_code_drop(store); return sr; }

    ReadValue sb = fixed_value(input, position, 4);
    if (sb.status != ReadStatus::Success) { native_code_drop(store); return sb.status; }
    unsafe_position<NativeCodeStore>(store).stack_bytes = u32(sb.value);

    ReadStatus sc = read_nc_calls(input, position, store);
    if (sc != ReadStatus::Success) { native_code_drop(store); return sc; }

    ReadValue fe = fixed_value(input, position, 8);
    if (fe.status != ReadStatus::Success) { native_code_drop(store); return fe.status; }
    unsafe_position<NativeCodeStore>(store).function_end = fe.value;

    ReadBytes uw = counted_bytes(input, position);
    if (uw.status != ReadStatus::Success) { native_code_drop(store); return uw.status; }
    Rows unwind = unsafe_position<NativeCodeStore>(store).unwind;
    append_blob(unwind, uw.value.data, uw.value.count);
    unsafe_position<NativeCodeStore>(store).unwind = unwind;

    native_code_drop(handle);
    handle = store;
    return ReadStatus::Success;
}
