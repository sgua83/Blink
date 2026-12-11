module bootstrap.object_store;
import blink.windows.native_rows;
import bootstrap.bindings;
import bootstrap.coff_format;
import bootstrap.metadata;
import bootstrap.native_resources;
import codec.native_code_store;

address obj_row_ptr(address base, u64 index, u64 stride) on cpu {
    return unsafe_address(address_bits(base) + index * stride);
}

address obj_must_alloc_zeroed(u64 bytes) on cpu {
    address p = alloc_zeroed(bytes);
    if (p == address()) { abort_memory(); }
    return p;
}

address obj_must_alloc_bytes(u64 bytes) on cpu {
    address p = alloc_bytes(bytes);
    if (p == address()) { abort_memory(); }
    return p;
}

address obj_push_row(inout Rows rows, u64 stride) on cpu requires nonzero(stride) {
    if (!reserve_one(rows, stride)) { abort_memory(); }
    address slot = obj_row_ptr(rows.data, rows.count, stride);
    rows.count += 1u64;
    return slot;
}

void obj_ensure_rows(inout Rows rows, u64 needed, u64 stride) on cpu requires nonzero(stride) {
    if (needed <= rows.capacity) { return; }
    u64 cap = rows.capacity == 0u64 ? 8u64 : rows.capacity;
    while (cap < needed) { cap *= 2u64; }
    u64 bytes = cap * stride;
    address next = rows.data == address() ? alloc_bytes(bytes) : realloc_bytes(rows.data, bytes);
    if (next == address()) { abort_memory(); }
    rows.data = next;
    rows.capacity = cap;
}

address object_store_alloc_bytes(address obj, u64 length) on cpu {
    if (length == 0u64) { return address(); }
    address arena = unsafe_position<ObjectStore>(obj).arena;
    address p = scratch_alloc(arena, length);
    if (p == address()) { abort_memory(); }
    return p;
}

address object_store_alloc_zeroed(address obj, u64 length) on cpu {
    if (length == 0u64) { return address(); }
    address arena = unsafe_position<ObjectStore>(obj).arena;
    address p = scratch_alloc_zeroed(arena, length);
    if (p == address()) { abort_memory(); }
    return p;
}

BindingBytes object_store_copy(address obj, BindingBytes src) on cpu {
    if (src.length == 0u64) { return BindingBytes(address(), 0u64); }
    address dst = object_store_alloc_bytes(obj, src.length);
    copy_bytes(dst, src.bytes, src.length);
    return BindingBytes(dst, src.length);
}

extern "C" BindingRelocation read_obj_relocation(address records, u64 index) on cpu {
    address ptr = obj_row_ptr(records, index, size_of<ObjReloc>());
    ObjReloc r = unsafe_position<ObjReloc>(ptr);
    if (r.target_kind == u16(0)) {
        address sec_ptr = address_of(unsafe_position<ObjReloc>(ptr).section);
        address val_ptr = address_of(unsafe_position<ObjReloc>(ptr).value);
        return BindingRelocation(r.offset, r.kind, u16(0), r.value, r.section,
            BindingBytes(sec_ptr, size_of<u64>()), BindingBytes(val_ptr, size_of<u32>()));
    }
    return BindingRelocation(r.offset, r.kind, r.target_kind, 0, 0u64, r.name, r.dll);
}

extern "C" address object_store_create() on cpu {
    address obj = obj_must_alloc_zeroed(size_of<ObjectStore>());
    address arena = scratch_create();
    if (arena == address()) {
        free_bytes(obj);
        abort_memory();
    }
    unsafe_position<ObjectStore>(obj).arena = arena;
    return obj;
}

void release_section_layouts(Rows rows) on cpu {
    u64 i = 0u64;
    while (i < rows.count) {
        ObjSectionLayout row = unsafe_position<ObjSectionLayout>(obj_row_ptr(rows.data, i, size_of<ObjSectionLayout>()));
        if (row.kind == 1 && row.code != address()) {
            native_code_drop(row.code);
        }
        i += 1u64;
    }
}

extern "C" void object_store_destroy(address obj) on cpu {
    if (obj == address()) { return; }
    ObjectStore st = unsafe_position<ObjectStore>(obj);
    release_section_layouts(st.layouts);
    free_bytes(st.layouts.data);
    free_bytes(st.requirements.data);
    free_bytes(st.sections.data);
    free_bytes(st.relocations.data);
    free_bytes(st.associated.data);
    free_bytes(st.symbols.data);
    free_bytes(st.imports.data);
    free_bytes(st.libraries.data);
    free_bytes(st.exports.data);
    free_bytes(st.res_codes.data);
    free_bytes(st.frames.data);
    free_bytes(st.calls.data);
    scratch_destroy(st.arena);
    free_bytes(obj);
}

extern "C" void object_store_set_identity(
    address obj, u32 kind, BindingBytes name, u32 stack_bytes,
    BindingBytes interface, BindingBytes prefix, BindingBytes header, BindingBytes binding,
    address requirements, u64 requirement_count
) on cpu {
    unsafe_position<ObjectStore>(obj).kind = kind;
    unsafe_position<ObjectStore>(obj).stack_bytes = stack_bytes;
    unsafe_position<ObjectStore>(obj).name = object_store_copy(obj, name);
    unsafe_position<ObjectStore>(obj).interface = object_store_copy(obj, interface);
    unsafe_position<ObjectStore>(obj).prefix = object_store_copy(obj, prefix);
    unsafe_position<ObjectStore>(obj).header = object_store_copy(obj, header);
    unsafe_position<ObjectStore>(obj).binding = object_store_copy(obj, binding);
    Rows rows = unsafe_position<ObjectStore>(obj).requirements;
    rows.count = 0u64;
    u64 i = 0u64;
    while (i < requirement_count) {
        MetadataRequirement req = unsafe_position<MetadataRequirement>(obj_row_ptr(requirements, i, size_of<MetadataRequirement>()));
        BindingBytes rname = object_store_copy(obj, BindingBytes(req.name.bytes, req.name.length));
        address slot = obj_push_row(rows, size_of<MetadataRequirement>());
        unsafe_position<MetadataRequirement>(slot) = MetadataRequirement(MetadataBytes(rname.bytes, rname.length), req.kind);
        i += 1u64;
    }
    unsafe_position<ObjectStore>(obj).requirements = rows;
}

extern "C" u64 object_store_add_section(
    address obj, BindingBytes name, address body, u64 length, u32 flags, u32 zero_fill, u32 copy_body,
    address relocs, u64 reloc_count, address assocs, u64 assoc_count
) on cpu {
    BindingBytes cname = object_store_copy(obj, name);
    address stored_body = body;
    if (zero_fill != 0) {
        stored_body = address();
    } else if (copy_body != 0 && length > 0u64) {
        if (body == address()) {
            stored_body = object_store_alloc_zeroed(obj, length);
        } else {
            stored_body = object_store_alloc_bytes(obj, length);
            copy_bytes(stored_body, body, length);
        }
    }
    Rows rrows = unsafe_position<ObjectStore>(obj).relocations;
    u64 reloc_start = rrows.count;
    u64 i = 0u64;
    while (i < reloc_count) {
        ObjReloc r = unsafe_position<ObjReloc>(obj_row_ptr(relocs, i, size_of<ObjReloc>()));
        r.name = object_store_copy(obj, r.name);
        r.dll = object_store_copy(obj, r.dll);
        address rslot = obj_push_row(rrows, size_of<ObjReloc>());
        unsafe_position<ObjReloc>(rslot) = r;
        i += 1u64;
    }
    unsafe_position<ObjectStore>(obj).relocations = rrows;
    Rows arows = unsafe_position<ObjectStore>(obj).associated;
    u64 assoc_start = arows.count;
    i = 0u64;
    while (i < assoc_count) {
        u64 a = unsafe_position<u64>(obj_row_ptr(assocs, i, size_of<u64>()));
        address aslot = obj_push_row(arows, size_of<u64>());
        unsafe_position<u64>(aslot) = a;
        i += 1u64;
    }
    unsafe_position<ObjectStore>(obj).associated = arows;
    Rows srows = unsafe_position<ObjectStore>(obj).sections;
    u64 idx = srows.count;
    address sslot = obj_push_row(srows, size_of<ObjSection>());
    unsafe_position<ObjectStore>(obj).sections = srows;
    unsafe_position<ObjSection>(sslot) = ObjSection(cname, stored_body, length, flags, zero_fill,
        reloc_start, reloc_count, assoc_start, assoc_count);
    return idx;
}

extern "C" void object_store_add_symbol(
    address obj, BindingBytes name, u64 section, u32 value, u32 function, BindingBytes contract
) on cpu {
    BindingBytes cname = object_store_copy(obj, name);
    BindingBytes ccontract = object_store_copy(obj, contract);
    Rows srows = unsafe_position<ObjectStore>(obj).symbols;
    address slot = obj_push_row(srows, size_of<ObjSymbol>());
    unsafe_position<ObjectStore>(obj).symbols = srows;
    unsafe_position<ObjSymbol>(slot) = ObjSymbol(cname, ccontract, section, value, function);
}

extern "C" void object_store_add_import(address obj, BindingBytes name, BindingBytes contract) on cpu {
    BindingBytes cname = object_store_copy(obj, name);
    BindingBytes ccontract = object_store_copy(obj, contract);
    Rows irows = unsafe_position<ObjectStore>(obj).imports;
    address slot = obj_push_row(irows, size_of<ObjImport>());
    unsafe_position<ObjectStore>(obj).imports = irows;
    unsafe_position<ObjImport>(slot) = ObjImport(cname, ccontract);
}

void append_bytes_row(address obj, inout Rows rows, BindingBytes item) on cpu {
    BindingBytes c = object_store_copy(obj, item);
    address slot = obj_push_row(rows, size_of<BindingBytes>());
    unsafe_position<BindingBytes>(slot) = c;
}

extern "C" void object_store_set_archive(
    address obj, BindingBytes bytes, u32 copy_flag,
    address libraries, u64 library_count,
    address exports, u64 export_count
) on cpu {
    unsafe_position<ObjectStore>(obj).has_archive = 1;
    unsafe_position<ObjectStore>(obj).archive_bytes = copy_flag != 0 ? object_store_copy(obj, bytes) : bytes;
    Rows libs = unsafe_position<ObjectStore>(obj).libraries;
    libs.count = 0u64;
    u64 i = 0u64;
    while (i < library_count) {
        append_bytes_row(obj, libs, unsafe_position<BindingBytes>(obj_row_ptr(libraries, i, size_of<BindingBytes>())));
        i += 1u64;
    }
    unsafe_position<ObjectStore>(obj).libraries = libs;
    Rows exps = unsafe_position<ObjectStore>(obj).exports;
    exps.count = 0u64;
    i = 0u64;
    while (i < export_count) {
        append_bytes_row(obj, exps, unsafe_position<BindingBytes>(obj_row_ptr(exports, i, size_of<BindingBytes>())));
        i += 1u64;
    }
    unsafe_position<ObjectStore>(obj).exports = exps;
}

u32 read_packed_u32(address base, u64 offset) on cpu {
    u32 b0 = u32(unsafe_position<u8>(unsafe_address(address_bits(base) + offset)));
    u32 b1 = u32(unsafe_position<u8>(unsafe_address(address_bits(base) + offset + 1u64)));
    u32 b2 = u32(unsafe_position<u8>(unsafe_address(address_bits(base) + offset + 2u64)));
    u32 b3 = u32(unsafe_position<u8>(unsafe_address(address_bits(base) + offset + 3u64)));
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

extern "C" void object_store_attach_entry_archive(
    address obj, BindingBytes bytes, u32 runtime,
    address packed_exports, u64 packed_length, u64 export_count
) on cpu {
    unsafe_position<ObjectStore>(obj).has_archive = 1;
    unsafe_position<ObjectStore>(obj).archive_bytes = bytes;
    Rows libs = unsafe_position<ObjectStore>(obj).libraries;
    libs.count = 0u64;
    if (runtime != 0) {
        array<u8, 8> rt = "BRuntime";
        append_bytes_row(obj, libs, BindingBytes(address_of(rt[0]), 8u64));
    }
    unsafe_position<ObjectStore>(obj).libraries = libs;
    Rows exps = unsafe_position<ObjectStore>(obj).exports;
    exps.count = 0u64;
    u64 cursor = 0u64;
    u64 i = 0u64;
    while (i < export_count && cursor + 4u64 <= packed_length) {
        u32 len = read_packed_u32(packed_exports, cursor);
        cursor += 4u64;
        if (cursor + u64(len) > packed_length) { break; }
        address name_ptr = len > 0 ? unsafe_address(address_bits(packed_exports) + cursor) : address();
        append_bytes_row(obj, exps, BindingBytes(name_ptr, u64(len)));
        cursor += u64(len);
        i += 1u64;
    }
    unsafe_position<ObjectStore>(obj).exports = exps;
    free_bytes(packed_exports);
}

extern "C" void release_entry_archive_exports(address packed_exports) on cpu {
    free_bytes(packed_exports);
}

extern "C" void object_store_set_resource(
    address obj, BindingBytes prefix, u32 types, u32 programs,
    BindingBytes abi, address codes, u64 code_count
) on cpu {
    unsafe_position<ObjectStore>(obj).has_resource = 1;
    unsafe_position<ObjectStore>(obj).res_prefix = object_store_copy(obj, prefix);
    unsafe_position<ObjectStore>(obj).res_types = types;
    unsafe_position<ObjectStore>(obj).res_programs = programs;
    unsafe_position<ObjectStore>(obj).res_abi = object_store_copy(obj, abi);
    Rows grows = unsafe_position<ObjectStore>(obj).res_codes;
    grows.count = 0u64;
    u64 i = 0u64;
    while (i < code_count) {
        append_bytes_row(obj, grows, unsafe_position<BindingBytes>(obj_row_ptr(codes, i, size_of<BindingBytes>())));
        i += 1u64;
    }
    unsafe_position<ObjectStore>(obj).res_codes = grows;
}

extern "C" void object_store_add_frame(
    address obj, BindingBytes name, u32 has_coff, u64 section, u32 start, u32 local,
    address calls, u64 call_count
) on cpu {
    BindingBytes cname = object_store_copy(obj, name);
    Rows crows = unsafe_position<ObjectStore>(obj).calls;
    u64 call_start = crows.count;
    u64 i = 0u64;
    while (i < call_count) {
        ObjCall c = unsafe_position<ObjCall>(obj_row_ptr(calls, i, size_of<ObjCall>()));
        c.reason = object_store_copy(obj, c.reason);
        address cslot = obj_push_row(crows, size_of<ObjCall>());
        unsafe_position<ObjCall>(cslot) = c;
        i += 1u64;
    }
    unsafe_position<ObjectStore>(obj).calls = crows;
    Rows frows = unsafe_position<ObjectStore>(obj).frames;
    address fslot = obj_push_row(frows, size_of<ObjFrame>());
    unsafe_position<ObjectStore>(obj).frames = frows;
    unsafe_position<ObjFrame>(fslot) = ObjFrame(cname, has_coff, local, section, start, 0, call_start, call_count, obj);
}

extern "C" void object_store_set_layouts(address obj, address layouts, u64 count) on cpu {
    Rows rows = unsafe_position<ObjectStore>(obj).layouts;
    release_section_layouts(rows);
    rows.count = 0u64;
    if (count > 0u64) {
        obj_ensure_rows(rows, count, size_of<ObjSectionLayout>());
        copy_bytes(rows.data, layouts, count * size_of<ObjSectionLayout>());
        rows.count = count;
    }
    unsafe_position<ObjectStore>(obj).layouts = rows;
}

extern "C" void object_store_set_factory_layout(address obj, u64 code_section) on cpu {
    u64 total = unsafe_position<ObjectStore>(obj).sections.count;
    Rows rows = unsafe_position<ObjectStore>(obj).layouts;
    if (rows.count < total) {
        obj_ensure_rows(rows, total, size_of<ObjSectionLayout>());
        u64 i = rows.count;
        while (i < total) {
            unsafe_position<ObjSectionLayout>(obj_row_ptr(rows.data, i, size_of<ObjSectionLayout>())) =
                ObjSectionLayout(0, 0, address());
            i += 1u64;
        }
        rows.count = total;
        unsafe_position<ObjectStore>(obj).layouts = rows;
    }
    if (code_section < rows.count) {
        address slot = obj_row_ptr(rows.data, code_section, size_of<ObjSectionLayout>());
        ObjSectionLayout prev = unsafe_position<ObjSectionLayout>(slot);
        if (prev.kind == 1 && prev.code != address()) {
            native_code_drop(prev.code);
        }
        unsafe_position<ObjSectionLayout>(slot) = ObjSectionLayout(5, 0, address());
    }
}

extern "C" ObjLayouts object_store_layouts(address obj) on cpu {
    Rows rows = unsafe_position<ObjectStore>(obj).layouts;
    return ObjLayouts(rows.data, rows.count);
}

extern "C" ObjHeaderView object_store_header(address obj) on cpu {
    ObjectStore st = unsafe_position<ObjectStore>(obj);
    u32 has_code = 0;
    u64 i = 0u64;
    while (i < st.sections.count) {
        ObjSection sec = unsafe_position<ObjSection>(obj_row_ptr(st.sections.data, i, size_of<ObjSection>()));
        if ((sec.flags & 0x20) != 0) { has_code = 1; break; }
        i += 1u64;
    }
    return ObjHeaderView(
        st.kind, st.stack_bytes, st.name, st.interface, st.prefix, st.header, st.binding,
        st.requirements.data, st.requirements.count,
        st.symbols.data, st.symbols.count,
        st.imports.data, st.imports.count,
        st.sections.count,
        st.has_archive, st.has_resource, st.archive_bytes,
        st.libraries.data, st.libraries.count,
        st.exports.data, st.exports.count,
        st.res_prefix, st.res_types, st.res_programs, st.res_abi,
        has_code, 0
    );
}

extern "C" u32 object_store_expand_runtime_libs(
    address obj, BindingBytes marker, address runtime_libs, u64 runtime_count
) on cpu {
    ObjectStore st = unsafe_position<ObjectStore>(obj);
    if (st.has_archive == 0) { return 0; }
    u64 found = st.libraries.count;
    u64 i = 0u64;
    while (i < st.libraries.count) {
        BindingBytes cur = unsafe_position<BindingBytes>(obj_row_ptr(st.libraries.data, i, size_of<BindingBytes>()));
        if (bytes_compare(cur, marker) == i32(0)) { found = i; break; }
        i += 1u64;
    }
    if (found == st.libraries.count) { return 0; }
    Rows next = empty_rows();
    i = 0u64;
    while (i < found) {
        BindingBytes cur = unsafe_position<BindingBytes>(obj_row_ptr(st.libraries.data, i, size_of<BindingBytes>()));
        address slot = obj_push_row(next, size_of<BindingBytes>());
        unsafe_position<BindingBytes>(slot) = cur;
        i += 1u64;
    }
    i = 0u64;
    while (i < runtime_count) {
        BindingBytes cur = unsafe_position<BindingBytes>(obj_row_ptr(runtime_libs, i, size_of<BindingBytes>()));
        append_bytes_row(obj, next, cur);
        i += 1u64;
    }
    i = found + 1u64;
    while (i < st.libraries.count) {
        BindingBytes cur = unsafe_position<BindingBytes>(obj_row_ptr(st.libraries.data, i, size_of<BindingBytes>()));
        address slot = obj_push_row(next, size_of<BindingBytes>());
        unsafe_position<BindingBytes>(slot) = cur;
        i += 1u64;
    }
    free_bytes(st.libraries.data);
    unsafe_position<ObjectStore>(obj).libraries = next;
    return 1;
}

extern "C" ResourceRow object_store_resource_row(address obj) on cpu {
    ObjectStore st = unsafe_position<ObjectStore>(obj);
    if (st.has_archive == 0 || st.has_resource == 0) {
        return ResourceRow(ResourceModule(BindingBytes(address(), 0u64), BindingBytes(address(), 0u64), 0u64, 0u64), 0u64);
    }
    return ResourceRow(ResourceModule(st.res_prefix, st.res_abi, u64(st.res_types), u64(st.res_programs)), 1u64);
}
