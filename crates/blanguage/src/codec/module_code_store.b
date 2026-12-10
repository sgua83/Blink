module codec.module_code_store;
import blink.windows.native_rows;
import blink.unicode_scalar;

struct StoredModSec {
    u64 name_off;
    u64 name_len;
    u64 bytes_off;
    u64 bytes_len;
    u64 reloc_off;
    u64 reloc_count;
    u32 flags;
    u32 reserved;
};

struct StoredModReloc {
    u64 offset;
    u64 section;
    u32 value;
    u32 kind;
    u32 is_import;
    u32 reserved;
    u64 lib_off;
    u64 lib_len;
    u64 sym_off;
    u64 sym_len;
};

struct StoredModSym {
    u64 name_off;
    u64 name_len;
    u64 section;
    u32 value;
    u32 reserved;
};

struct ModuleCodeStore {
    Rows sections;
    Rows relocs;
    Rows symbols;
    Rows bytes;
    Rows text;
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

ModBytes slice_arena(Rows arena, u64 off, u64 len) on cpu {
    if (len == 0u64) { return ModBytes(address(), 0u64); }
    return ModBytes(ptr_add(arena.data, off), len);
}

i32 compare_bytes(address a, u64 alen, address b, u64 blen) on cpu {
    u64 limit = alen < blen ? alen : blen;
    u64 i = 0u64;
    while (i < limit) {
        u8 ca = unsafe_position<u8>(ptr_add(a, i));
        u8 cb = unsafe_position<u8>(ptr_add(b, i));
        if (ca < cb) { return -1; }
        if (ca > cb) { return i32(1); }
        i += 1u64;
    }
    if (alen < blen) { return -1; }
    if (alen > blen) { return i32(1); }
    return i32(0);
}

bool bytes_equal(address a, u64 alen, address b, u64 blen) on cpu {
    if (alen != blen) { return false; }
    return compare_bytes(a, alen, b, blen) == i32(0);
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

u64 find_symbol_slot(Rows symbols, Rows text, address name, u64 name_len, inout u32 found) on cpu {
    u64 lo = 0u64;
    u64 hi = symbols.count;
    found = 0;
    while (lo < hi) {
        u64 mid = lo + (hi - lo) / 2u64;
        StoredModSym sym = unsafe_position<StoredModSym>(row_ptr(symbols, mid, size_of<StoredModSym>()));
        i32 cmp = compare_bytes(ptr_add(text.data, sym.name_off), sym.name_len, name, name_len);
        if (cmp < i32(0)) {
            lo = mid + 1u64;
        } else if (cmp > i32(0)) {
            hi = mid;
        } else {
            found = 1;
            return mid;
        }
    }
    return lo;
}

void insert_symbol_sorted(address handle, address name, u64 name_len, u64 section, u32 value) on cpu {
    Rows symbols = unsafe_position<ModuleCodeStore>(handle).symbols;
    Rows text = unsafe_position<ModuleCodeStore>(handle).text;
    u32 found = 0;
    u64 idx = find_symbol_slot(symbols, text, name, name_len, found);
    if (found != 0) {
        address p = row_ptr(symbols, idx, size_of<StoredModSym>());
        unsafe_position<StoredModSym>(p).section = section;
        unsafe_position<StoredModSym>(p).value = value;
        return;
    }
    u64 name_off = append_blob(text, name, name_len);
    ensure_capacity(symbols, symbols.count + 1u64, size_of<StoredModSym>());
    u64 tail = symbols.count;
    while (tail > idx) {
        StoredModSym prev = unsafe_position<StoredModSym>(row_ptr(symbols, tail - 1u64, size_of<StoredModSym>()));
        unsafe_position<StoredModSym>(row_ptr(symbols, tail, size_of<StoredModSym>())) = prev;
        tail -= 1u64;
    }
    unsafe_position<StoredModSym>(row_ptr(symbols, idx, size_of<StoredModSym>())) = StoredModSym(name_off, name_len, section, value, 0);
    symbols.count += 1u64;
    unsafe_position<ModuleCodeStore>(handle).symbols = symbols;
    unsafe_position<ModuleCodeStore>(handle).text = text;
}

extern "C" address module_code_empty() on cpu {
    address mem = alloc_zeroed(size_of<ModuleCodeStore>());
    if (address_bits(mem) == 0u64) { abort_memory(); }
    return mem;
}

extern "C" address module_code_clone(address handle) on cpu {
    address out = module_code_empty();
    if (address_bits(handle) == 0u64) { return out; }
    unsafe_position<ModuleCodeStore>(out).sections = clone_rows(unsafe_position<ModuleCodeStore>(handle).sections, size_of<StoredModSec>());
    unsafe_position<ModuleCodeStore>(out).relocs = clone_rows(unsafe_position<ModuleCodeStore>(handle).relocs, size_of<StoredModReloc>());
    unsafe_position<ModuleCodeStore>(out).symbols = clone_rows(unsafe_position<ModuleCodeStore>(handle).symbols, size_of<StoredModSym>());
    unsafe_position<ModuleCodeStore>(out).bytes = clone_rows(unsafe_position<ModuleCodeStore>(handle).bytes, 1u64);
    unsafe_position<ModuleCodeStore>(out).text = clone_rows(unsafe_position<ModuleCodeStore>(handle).text, 1u64);
    return out;
}

extern "C" void module_code_drop(address handle) on cpu {
    if (address_bits(handle) == 0u64) { return; }
    free_bytes(unsafe_position<ModuleCodeStore>(handle).sections.data);
    free_bytes(unsafe_position<ModuleCodeStore>(handle).relocs.data);
    free_bytes(unsafe_position<ModuleCodeStore>(handle).symbols.data);
    free_bytes(unsafe_position<ModuleCodeStore>(handle).bytes.data);
    free_bytes(unsafe_position<ModuleCodeStore>(handle).text.data);
    free_bytes(handle);
}

bool relocs_equal(address left, address right, u64 l_off, u64 r_off, u64 count) on cpu {
    Rows lrel = unsafe_position<ModuleCodeStore>(left).relocs;
    Rows rrel = unsafe_position<ModuleCodeStore>(right).relocs;
    Rows ltxt = unsafe_position<ModuleCodeStore>(left).text;
    Rows rtxt = unsafe_position<ModuleCodeStore>(right).text;
    u64 i = 0u64;
    while (i < count) {
        StoredModReloc a = unsafe_position<StoredModReloc>(row_ptr(lrel, l_off + i, size_of<StoredModReloc>()));
        StoredModReloc b = unsafe_position<StoredModReloc>(row_ptr(rrel, r_off + i, size_of<StoredModReloc>()));
        if (a.offset != b.offset || a.kind != b.kind || a.is_import != b.is_import) { return false; }
        if (a.is_import == 0) {
            if (a.section != b.section || a.value != b.value) { return false; }
        } else {
            if (!bytes_equal(ptr_add(ltxt.data, a.lib_off), a.lib_len, ptr_add(rtxt.data, b.lib_off), b.lib_len)) { return false; }
            if (!bytes_equal(ptr_add(ltxt.data, a.sym_off), a.sym_len, ptr_add(rtxt.data, b.sym_off), b.sym_len)) { return false; }
        }
        i += 1u64;
    }
    return true;
}

bool sections_equal(address left, address right) on cpu {
    Rows lsec = unsafe_position<ModuleCodeStore>(left).sections;
    Rows rsec = unsafe_position<ModuleCodeStore>(right).sections;
    if (lsec.count != rsec.count) { return false; }
    Rows ltxt = unsafe_position<ModuleCodeStore>(left).text;
    Rows rtxt = unsafe_position<ModuleCodeStore>(right).text;
    Rows lbytes = unsafe_position<ModuleCodeStore>(left).bytes;
    Rows rbytes = unsafe_position<ModuleCodeStore>(right).bytes;
    u64 i = 0u64;
    while (i < lsec.count) {
        StoredModSec a = unsafe_position<StoredModSec>(row_ptr(lsec, i, size_of<StoredModSec>()));
        StoredModSec b = unsafe_position<StoredModSec>(row_ptr(rsec, i, size_of<StoredModSec>()));
        if (a.flags != b.flags || a.reloc_count != b.reloc_count) { return false; }
        if (!bytes_equal(ptr_add(ltxt.data, a.name_off), a.name_len, ptr_add(rtxt.data, b.name_off), b.name_len)) { return false; }
        if (!bytes_equal(ptr_add(lbytes.data, a.bytes_off), a.bytes_len, ptr_add(rbytes.data, b.bytes_off), b.bytes_len)) { return false; }
        if (!relocs_equal(left, right, a.reloc_off, b.reloc_off, a.reloc_count)) { return false; }
        i += 1u64;
    }
    return true;
}

bool symbols_equal(address left, address right) on cpu {
    Rows lsym = unsafe_position<ModuleCodeStore>(left).symbols;
    Rows rsym = unsafe_position<ModuleCodeStore>(right).symbols;
    if (lsym.count != rsym.count) { return false; }
    Rows ltxt = unsafe_position<ModuleCodeStore>(left).text;
    Rows rtxt = unsafe_position<ModuleCodeStore>(right).text;
    u64 i = 0u64;
    while (i < lsym.count) {
        StoredModSym a = unsafe_position<StoredModSym>(row_ptr(lsym, i, size_of<StoredModSym>()));
        StoredModSym b = unsafe_position<StoredModSym>(row_ptr(rsym, i, size_of<StoredModSym>()));
        if (a.section != b.section || a.value != b.value) { return false; }
        if (!bytes_equal(ptr_add(ltxt.data, a.name_off), a.name_len, ptr_add(rtxt.data, b.name_off), b.name_len)) { return false; }
        i += 1u64;
    }
    return true;
}

extern "C" u32 module_code_eq(address left, address right) on cpu {
    if (address_bits(left) == address_bits(right)) { return 1; }
    if (address_bits(left) == 0u64 || address_bits(right) == 0u64) { return 0; }
    if (!sections_equal(left, right)) { return 0; }
    if (!symbols_equal(left, right)) { return 0; }
    return 1;
}

extern "C" u64 module_code_section_count(address handle) on cpu {
    if (address_bits(handle) == 0u64) { return 0u64; }
    return unsafe_position<ModuleCodeStore>(handle).sections.count;
}

extern "C" ModSectionView module_code_section_view(address handle, u64 index) on cpu {
    StoredModSec sec = unsafe_position<StoredModSec>(row_ptr(unsafe_position<ModuleCodeStore>(handle).sections, index, size_of<StoredModSec>()));
    ModBytes name = slice_arena(unsafe_position<ModuleCodeStore>(handle).text, sec.name_off, sec.name_len);
    ModBytes bytes = slice_arena(unsafe_position<ModuleCodeStore>(handle).bytes, sec.bytes_off, sec.bytes_len);
    return ModSectionView(name, bytes, sec.flags, 0, sec.reloc_count);
}

extern "C" ModRelocView module_code_reloc_view(address handle, u64 section_index, u64 reloc_index) on cpu {
    StoredModSec sec = unsafe_position<StoredModSec>(row_ptr(unsafe_position<ModuleCodeStore>(handle).sections, section_index, size_of<StoredModSec>()));
    StoredModReloc r = unsafe_position<StoredModReloc>(row_ptr(unsafe_position<ModuleCodeStore>(handle).relocs, sec.reloc_off + reloc_index, size_of<StoredModReloc>()));
    Rows text = unsafe_position<ModuleCodeStore>(handle).text;
    ModBytes lib = r.is_import != 0 ? slice_arena(text, r.lib_off, r.lib_len) : ModBytes(address(), 0u64);
    ModBytes sym = r.is_import != 0 ? slice_arena(text, r.sym_off, r.sym_len) : ModBytes(address(), 0u64);
    return ModRelocView(r.offset, r.section, r.value, r.kind, r.is_import, 0, lib, sym);
}

extern "C" u64 module_code_symbol_count(address handle) on cpu {
    if (address_bits(handle) == 0u64) { return 0u64; }
    return unsafe_position<ModuleCodeStore>(handle).symbols.count;
}

extern "C" ModSymbolView module_code_symbol_at(address handle, u64 index) on cpu {
    Rows symbols = unsafe_position<ModuleCodeStore>(handle).symbols;
    if (index >= symbols.count) {
        return ModSymbolView(ModBytes(address(), 0u64), 0u64, 0, 0);
    }
    StoredModSym sym = unsafe_position<StoredModSym>(row_ptr(symbols, index, size_of<StoredModSym>()));
    ModBytes name = slice_arena(unsafe_position<ModuleCodeStore>(handle).text, sym.name_off, sym.name_len);
    return ModSymbolView(name, sym.section, sym.value, 1);
}

extern "C" ModSymbolView module_code_lookup_symbol(address handle, ModBytes name) on cpu {
    if (address_bits(handle) == 0u64) {
        return ModSymbolView(ModBytes(address(), 0u64), 0u64, 0, 0);
    }
    Rows symbols = unsafe_position<ModuleCodeStore>(handle).symbols;
    Rows text = unsafe_position<ModuleCodeStore>(handle).text;
    u32 found = 0;
    u64 idx = find_symbol_slot(symbols, text, name.data, name.length, found);
    if (found == 0) {
        return ModSymbolView(ModBytes(address(), 0u64), 0u64, 0, 0);
    }
    StoredModSym sym = unsafe_position<StoredModSym>(row_ptr(symbols, idx, size_of<StoredModSym>()));
    return ModSymbolView(slice_arena(text, sym.name_off, sym.name_len), sym.section, sym.value, 1);
}

void write_u16_le(u32 v, address output, cfn<void, address, address, u64> append) on cpu requires nonzero(append) {
    array<u8, 2> b;
    b[0] = u8(v);
    b[1] = u8(v >> 8);
    append(output, address_of(b[0]), 2u64);
}

void write_counted(ModBytes s, address output, cfn<void, address, address, u64> append) on cpu requires nonzero(append) {
    wide(s.length, output, append);
    if (s.length != 0u64) {
        append(output, s.data, s.length);
    }
}

void write_section_relocs(address handle, u64 start, u64 count, address output, cfn<void, address, address, u64> append) on cpu requires nonzero(append) {
    wide(count, output, append);
    Rows relocs = unsafe_position<ModuleCodeStore>(handle).relocs;
    Rows text = unsafe_position<ModuleCodeStore>(handle).text;
    u64 j = 0u64;
    while (j < count) {
        StoredModReloc r = unsafe_position<StoredModReloc>(row_ptr(relocs, start + j, size_of<StoredModReloc>()));
        wide(r.offset, output, append);
        write_u16_le(r.kind, output, append);
        if (r.is_import == 0) {
            word(0, output, append);
            wide(r.section, output, append);
            word(r.value, output, append);
        } else {
            word(1, output, append);
            write_counted(slice_arena(text, r.lib_off, r.lib_len), output, append);
            write_counted(slice_arena(text, r.sym_off, r.sym_len), output, append);
        }
        j += 1u64;
    }
}

extern "C" void module_code_write(
    address handle,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append) {
    Rows sections = unsafe_position<ModuleCodeStore>(handle).sections;
    Rows bytes = unsafe_position<ModuleCodeStore>(handle).bytes;
    Rows text = unsafe_position<ModuleCodeStore>(handle).text;
    wide(sections.count, output, append);
    u64 i = 0u64;
    while (i < sections.count) {
        StoredModSec sec = unsafe_position<StoredModSec>(row_ptr(sections, i, size_of<StoredModSec>()));
        write_counted(slice_arena(text, sec.name_off, sec.name_len), output, append);
        write_counted(slice_arena(bytes, sec.bytes_off, sec.bytes_len), output, append);
        word(sec.flags, output, append);
        write_section_relocs(handle, sec.reloc_off, sec.reloc_count, output, append);
        i += 1u64;
    }
    Rows symbols = unsafe_position<ModuleCodeStore>(handle).symbols;
    wide(symbols.count, output, append);
    u64 s = 0u64;
    while (s < symbols.count) {
        StoredModSym sym = unsafe_position<StoredModSym>(row_ptr(symbols, s, size_of<StoredModSym>()));
        write_counted(slice_arena(text, sym.name_off, sym.name_len), output, append);
        wide(sym.section, output, append);
        word(sym.value, output, append);
        s += 1u64;
    }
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
    Rows text = unsafe_position<ModuleCodeStore>(store).text;
    out_off = append_blob(text, raw.value.data, raw.value.count);
    out_len = raw.value.count;
    unsafe_position<ModuleCodeStore>(store).text = text;
    return ReadStatus::Success;
}

ReadStatus read_section_relocs(
    Bytes input,
    inout u64 position,
    address store,
    inout u64 out_start,
    inout u64 out_count,
    address fail_context,
    cfn<ReadStatus, address, address, u64> fail_utf8
) on cpu requires nonzero(fail_utf8) {
    ReadValue rcnt = fixed_value(input, position, 8);
    if (rcnt.status != ReadStatus::Success) { return rcnt.status; }
    out_start = unsafe_position<ModuleCodeStore>(store).relocs.count;
    out_count = rcnt.value;
    u64 j = 0u64;
    while (j < rcnt.value) {
        ReadValue off = fixed_value(input, position, 8);
        if (off.status != ReadStatus::Success) { return off.status; }
        ReadValue kind = fixed_value(input, position, 2);
        if (kind.status != ReadStatus::Success) { return kind.status; }
        ReadValue tag = fixed_value(input, position, 4);
        if (tag.status != ReadStatus::Success) { return tag.status; }
        u64 sec_idx = 0u64;
        u32 val = 0;
        u32 is_imp = 0;
        u64 lib_off = 0u64;
        u64 lib_len = 0u64;
        u64 sym_off = 0u64;
        u64 sym_len = 0u64;
        if (tag.value == 0u64) {
            ReadValue s = fixed_value(input, position, 8);
            if (s.status != ReadStatus::Success) { return s.status; }
            ReadValue v = fixed_value(input, position, 4);
            if (v.status != ReadStatus::Success) { return v.status; }
            sec_idx = s.value;
            val = u32(v.value);
        } else if (tag.value == 1u64) {
            is_imp = 1;
            ReadStatus sl = read_utf8_into(input, position, store, lib_off, lib_len, fail_context, fail_utf8);
            if (sl != ReadStatus::Success) { return sl; }
            ReadStatus ss = read_utf8_into(input, position, store, sym_off, sym_len, fail_context, fail_utf8);
            if (ss != ReadStatus::Success) { return ss; }
        } else {
            return ReadStatus::ResourceModuleTarget;
        }
        Rows relocs = unsafe_position<ModuleCodeStore>(store).relocs;
        ensure_capacity(relocs, relocs.count + 1u64, size_of<StoredModReloc>());
        unsafe_position<StoredModReloc>(row_ptr(relocs, relocs.count, size_of<StoredModReloc>())) = StoredModReloc(
            off.value, sec_idx, val, u32(kind.value), is_imp, 0, lib_off, lib_len, sym_off, sym_len
        );
        relocs.count += 1u64;
        unsafe_position<ModuleCodeStore>(store).relocs = relocs;
        j += 1u64;
    }
    return ReadStatus::Success;
}

ReadStatus read_sections(
    Bytes input,
    inout u64 position,
    address store,
    address fail_context,
    cfn<ReadStatus, address, address, u64> fail_utf8
) on cpu requires nonzero(fail_utf8) {
    ReadValue scnt = fixed_value(input, position, 8);
    if (scnt.status != ReadStatus::Success) { return scnt.status; }
    u64 i = 0u64;
    while (i < scnt.value) {
        u64 name_off = 0u64;
        u64 name_len = 0u64;
        ReadStatus sn = read_utf8_into(input, position, store, name_off, name_len, fail_context, fail_utf8);
        if (sn != ReadStatus::Success) { return sn; }
        ReadBytes sec_bytes = counted_bytes(input, position);
        if (sec_bytes.status != ReadStatus::Success) { return sec_bytes.status; }
        Rows bytes = unsafe_position<ModuleCodeStore>(store).bytes;
        u64 b_off = append_blob(bytes, sec_bytes.value.data, sec_bytes.value.count);
        unsafe_position<ModuleCodeStore>(store).bytes = bytes;
        ReadValue flags = fixed_value(input, position, 4);
        if (flags.status != ReadStatus::Success) { return flags.status; }
        u64 rel_start = 0u64;
        u64 rel_count = 0u64;
        ReadStatus sr = read_section_relocs(input, position, store, rel_start, rel_count, fail_context, fail_utf8);
        if (sr != ReadStatus::Success) { return sr; }
        Rows sections = unsafe_position<ModuleCodeStore>(store).sections;
        ensure_capacity(sections, sections.count + 1u64, size_of<StoredModSec>());
        unsafe_position<StoredModSec>(row_ptr(sections, sections.count, size_of<StoredModSec>())) = StoredModSec(
            name_off, name_len, b_off, sec_bytes.value.count, rel_start, rel_count, u32(flags.value), 0
        );
        sections.count += 1u64;
        unsafe_position<ModuleCodeStore>(store).sections = sections;
        i += 1u64;
    }
    return ReadStatus::Success;
}

ReadStatus read_symbols(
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
        ReadBytes raw = counted_bytes(input, position);
        if (raw.status != ReadStatus::Success) { return raw.status; }
        if (!valid_utf8(raw.value.data, raw.value.count)) {
            return fail_utf8(fail_context, raw.value.data, raw.value.count);
        }
        ReadValue sec = fixed_value(input, position, 8);
        if (sec.status != ReadStatus::Success) { return sec.status; }
        ReadValue val = fixed_value(input, position, 4);
        if (val.status != ReadStatus::Success) { return val.status; }
        insert_symbol_sorted(store, raw.value.data, raw.value.count, sec.value, u32(val.value));
        i += 1u64;
    }
    return ReadStatus::Success;
}

extern "C" ReadStatus module_code_read(
    Bytes input,
    inout u64 position,
    inout address handle,
    address fail_context,
    cfn<ReadStatus, address, address, u64> fail_utf8
) on cpu requires nonzero(fail_utf8) {
    address store = module_code_empty();
    ReadStatus s0 = read_sections(input, position, store, fail_context, fail_utf8);
    if (s0 != ReadStatus::Success) {
        module_code_drop(store);
        return s0;
    }
    ReadStatus s1 = read_symbols(input, position, store, fail_context, fail_utf8);
    if (s1 != ReadStatus::Success) {
        module_code_drop(store);
        return s1;
    }
    module_code_drop(handle);
    handle = store;
    return ReadStatus::Success;
}

void copy_combined_sections(address store, address sections, u64 section_count, address bytes) on cpu {
    if (section_count == 0u64) { return; }
    Rows sec_rows = unsafe_position<ModuleCodeStore>(store).sections;
    Rows blob = unsafe_position<ModuleCodeStore>(store).bytes;
    Rows text = unsafe_position<ModuleCodeStore>(store).text;
    ensure_capacity(sec_rows, section_count, size_of<StoredModSec>());
    u64 rel_cursor = 0u64;
    u64 i = 0u64;
    while (i < section_count) {
        ModCombinedSection src = unsafe_position<ModCombinedSection>(ptr_add(sections, i * size_of<ModCombinedSection>()));
        u64 name_off = append_blob(text, src.name.data, src.name.length);
        u64 b_off = src.byte_length != 0u64 ? append_blob(blob, ptr_add(bytes, src.byte_offset), src.byte_length) : blob.count;
        unsafe_position<StoredModSec>(row_ptr(sec_rows, i, size_of<StoredModSec>())) = StoredModSec(
            name_off, src.name.length, b_off, src.byte_length, rel_cursor, src.relocation_count, u32(src.flags), 0
        );
        rel_cursor += src.relocation_count;
        i += 1u64;
    }
    sec_rows.count = section_count;
    unsafe_position<ModuleCodeStore>(store).sections = sec_rows;
    unsafe_position<ModuleCodeStore>(store).bytes = blob;
    unsafe_position<ModuleCodeStore>(store).text = text;
}

void scatter_combined_relocs(address store, u64 section_count, address relocs, u64 reloc_count) on cpu {
    if (reloc_count == 0u64 || section_count == 0u64) { return; }
    Rows sec_rows = unsafe_position<ModuleCodeStore>(store).sections;
    Rows rel_rows = unsafe_position<ModuleCodeStore>(store).relocs;
    Rows text = unsafe_position<ModuleCodeStore>(store).text;
    ensure_capacity(rel_rows, reloc_count, size_of<StoredModReloc>());
    rel_rows.count = reloc_count;
    address cursors = alloc_zeroed(section_count * 8u64);
    if (address_bits(cursors) == 0u64) { abort_memory(); }
    u64 i = 0u64;
    while (i < section_count) {
        StoredModSec s = unsafe_position<StoredModSec>(row_ptr(sec_rows, i, size_of<StoredModSec>()));
        unsafe_position<u64>(ptr_add(cursors, i * 8u64)) = s.reloc_off;
        i += 1u64;
    }
    u64 r = 0u64;
    while (r < reloc_count) {
        ModCombinedReloc src = unsafe_position<ModCombinedReloc>(ptr_add(relocs, r * size_of<ModCombinedReloc>()));
        u64 dst_idx = unsafe_position<u64>(ptr_add(cursors, src.source * 8u64));
        unsafe_position<u64>(ptr_add(cursors, src.source * 8u64)) = dst_idx + 1u64;
        u32 is_imp = src.target_kind != 0u64 ? 1 : 0;
        u64 sec_idx = is_imp == 0 ? src.section : 0u64;
        u32 val = is_imp == 0 ? u32(src.value) : 0;
        u64 lib_off = is_imp != 0 ? append_blob(text, src.library, src.library_length) : 0u64;
        u64 lib_len = is_imp != 0 ? src.library_length : 0u64;
        u64 sym_off = is_imp != 0 ? append_blob(text, src.name, src.name_length) : 0u64;
        u64 sym_len = is_imp != 0 ? src.name_length : 0u64;
        unsafe_position<StoredModReloc>(row_ptr(rel_rows, dst_idx, size_of<StoredModReloc>())) = StoredModReloc(
            src.offset, sec_idx, val, u32(src.kind), is_imp, 0, lib_off, lib_len, sym_off, sym_len
        );
        r += 1u64;
    }
    free_bytes(cursors);
    unsafe_position<ModuleCodeStore>(store).relocs = rel_rows;
    unsafe_position<ModuleCodeStore>(store).text = text;
}

extern "C" address module_code_from_combined(
    address sections,
    u64 section_count,
    address bytes,
    address symbols,
    u64 symbol_count,
    address relocs,
    u64 reloc_count
) on cpu {
    address store = module_code_empty();
    copy_combined_sections(store, sections, section_count, bytes);
    scatter_combined_relocs(store, section_count, relocs, reloc_count);
    u64 s = 0u64;
    while (s < symbol_count) {
        ModCombinedSymbol src = unsafe_position<ModCombinedSymbol>(ptr_add(symbols, s * size_of<ModCombinedSymbol>()));
        insert_symbol_sorted(store, src.name, src.name_length, src.section, u32(src.value));
        s += 1u64;
    }
    return store;
}
