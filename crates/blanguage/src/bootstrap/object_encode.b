module bootstrap.object_encode;
import blink.windows.native_rows;
import bootstrap.bindings;
import bootstrap.coff_format;
import bootstrap.coff;
import bootstrap.coff_write;
import bootstrap.metadata;
import bootstrap.object_store;
import bootstrap.host_file;

CoffSection make_coff_section(ObjSection sec, address relocs_base, address assocs_base) on cpu {
    address rptr = sec.reloc_count > 0u64 ? obj_row_ptr(relocs_base, sec.reloc_start, size_of<ObjReloc>()) : address();
    address aptr = sec.assoc_count > 0u64 ? obj_row_ptr(assocs_base, sec.assoc_start, size_of<u64>()) : address();
    return CoffSection(
        sec.name.bytes, sec.name.length, sec.length, u64(sec.flags),
        sec.reloc_count, u64(sec.zero_fill), 0u64, 0u64,
        rptr, aptr, sec.assoc_count, 0u64, 0u64,
        sec.zero_fill != 0 ? address() : sec.body, 0u64
    );
}

CoffSection make_extra_coff_section(address name, u64 name_len, address body, u64 byte_len, u64 flags) on cpu {
    return CoffSection(
        name, name_len, byte_len, flags,
        0u64, 0u64, 0u64, 0u64,
        address(), address(), 0u64, 0u64, 0u64,
        body, 0u64
    );
}

address alloc_extra_section_names() on cpu {
    address p = obj_must_alloc_bytes(20u64);
    array<u8,20> lit = array<u8,20>(
        u8(46), u8(98), u8(108), u8(109), u8(101), u8(116), u8(97),
        u8(46), u8(98), u8(108), u8(98), u8(117), u8(105), u8(108), u8(100),
        u8(46), u8(98), u8(108), u8(114), u8(116)
    );
    copy_bytes(p, address_of(lit[0]), 20u64);
    return p;
}

address build_metadata_bindings(address obj) on cpu {
    Rows syms = unsafe_position<ObjectStore>(obj).symbols;
    Rows imps = unsafe_position<ObjectStore>(obj).imports;
    u64 total = syms.count + imps.count;
    if (total == 0u64) { return address(); }
    address buf = obj_must_alloc_bytes(total * size_of<MetadataBinding>());
    u64 i = 0u64;
    while (i < syms.count) {
        ObjSymbol sym = unsafe_position<ObjSymbol>(obj_row_ptr(syms.data, i, size_of<ObjSymbol>()));
        unsafe_position<MetadataBinding>(obj_row_ptr(buf, i, size_of<MetadataBinding>())) =
            MetadataBinding(MetadataBytes(sym.name.bytes, sym.name.length), MetadataBytes(sym.contract.bytes, sym.contract.length));
        i += 1u64;
    }
    i = 0u64;
    while (i < imps.count) {
        ObjImport imp = unsafe_position<ObjImport>(obj_row_ptr(imps.data, i, size_of<ObjImport>()));
        unsafe_position<MetadataBinding>(obj_row_ptr(buf, syms.count + i, size_of<MetadataBinding>())) =
            MetadataBinding(MetadataBytes(imp.name.bytes, imp.name.length), MetadataBytes(imp.contract.bytes, imp.contract.length));
        i += 1u64;
    }
    return buf;
}

void build_metadata_frames(address obj, address frames_buf, address calls_buf) on cpu {
    MetadataBytes empty = MetadataBytes(address(), 0u64);
    Rows frames = unsafe_position<ObjectStore>(obj).frames;
    Rows calls = unsafe_position<ObjectStore>(obj).calls;
    Rows secs = unsafe_position<ObjectStore>(obj).sections;
    Rows rels = unsafe_position<ObjectStore>(obj).relocations;
    u64 call_out = 0u64;
    u64 i = 0u64;
    while (i < frames.count) {
        ObjFrame fr = unsafe_position<ObjFrame>(obj_row_ptr(frames.data, i, size_of<ObjFrame>()));
        unsafe_position<MetadataFrame>(obj_row_ptr(frames_buf, i, size_of<MetadataFrame>())) =
            MetadataFrame(MetadataBytes(fr.name.bytes, fr.name.length), u64(fr.has_coff), fr.section, u64(fr.start), u64(fr.local), fr.call_count);
        u64 ci = 0u64;
        while (ci < fr.call_count) {
            ObjCall c = unsafe_position<ObjCall>(obj_row_ptr(calls.data, fr.call_start + ci, size_of<ObjCall>()));
            u64 off = 0u64;
            MetadataBytes reason = empty;
            if (c.kind <= 1) {
                ObjSection sec = unsafe_position<ObjSection>(obj_row_ptr(secs.data, fr.section, size_of<ObjSection>()));
                ObjReloc rel = unsafe_position<ObjReloc>(obj_row_ptr(rels.data, sec.reloc_start + c.relocation, size_of<ObjReloc>()));
                off = rel.offset;
            } else if (c.kind == 3) {
                reason = MetadataBytes(c.reason.bytes, c.reason.length);
            }
            unsafe_position<MetadataCall>(obj_row_ptr(calls_buf, call_out, size_of<MetadataCall>())) =
                MetadataCall(u64(c.kind), off, reason);
            call_out += 1u64;
            ci += 1u64;
        }
        i += 1u64;
    }
}

EncodedMetadata encode_store_metadata(address obj, u64 format) on cpu {
    MetadataBytes empty = MetadataBytes(address(), 0u64);
    u32 has_arch = unsafe_position<ObjectStore>(obj).has_archive;
    u32 has_res = unsafe_position<ObjectStore>(obj).has_resource;
    BindingBytes rpref = unsafe_position<ObjectStore>(obj).res_prefix;
    BindingBytes rabi = unsafe_position<ObjectStore>(obj).res_abi;
    MetadataResource mres = MetadataResource(
        u64(has_arch != 0 && has_res != 0),
        has_res != 0 ? MetadataBytes(rpref.bytes, rpref.length) : empty,
        u64(unsafe_position<ObjectStore>(obj).res_types),
        u64(unsafe_position<ObjectStore>(obj).res_programs),
        has_res != 0 ? MetadataBytes(rabi.bytes, rabi.length) : empty,
        has_res != 0 ? unsafe_position<ObjectStore>(obj).res_codes.count : 0u64
    );
    BindingBytes nm = unsafe_position<ObjectStore>(obj).name;
    BindingBytes iface = unsafe_position<ObjectStore>(obj).interface;
    BindingBytes pfx = unsafe_position<ObjectStore>(obj).prefix;
    BindingBytes hdr = unsafe_position<ObjectStore>(obj).header;
    BindingBytes bnd = unsafe_position<ObjectStore>(obj).binding;
    u64 frame_cnt = unsafe_position<ObjectStore>(obj).frames.count;
    u64 call_cnt = unsafe_position<ObjectStore>(obj).calls.count;
    MetadataObject mobj = MetadataObject(
        format, MetadataBytes(nm.bytes, nm.length),
        u64(unsafe_position<ObjectStore>(obj).kind),
        MetadataBytes(iface.bytes, iface.length),
        u64(unsafe_position<ObjectStore>(obj).stack_bytes),
        MetadataBytes(pfx.bytes, pfx.length),
        MetadataBytes(hdr.bytes, hdr.length),
        MetadataBytes(bnd.bytes, bnd.length),
        mres,
        unsafe_position<ObjectStore>(obj).requirements.count,
        has_arch != 0 ? unsafe_position<ObjectStore>(obj).libraries.count : 0u64,
        has_arch != 0 ? unsafe_position<ObjectStore>(obj).exports.count : 0u64,
        unsafe_position<ObjectStore>(obj).symbols.count,
        unsafe_position<ObjectStore>(obj).imports.count,
        frame_cnt
    );
    address bindings_buf = build_metadata_bindings(obj);
    address frames_buf = frame_cnt > 0u64 ? obj_must_alloc_bytes(frame_cnt * size_of<MetadataFrame>()) : address();
    address calls_buf = call_cnt > 0u64 ? obj_must_alloc_bytes(call_cnt * size_of<MetadataCall>()) : address();
    if (frame_cnt > 0u64) {
        build_metadata_frames(obj, frames_buf, calls_buf);
    }
    MetadataFlatRows mrows = MetadataFlatRows(
        unsafe_position<ObjectStore>(obj).requirements.data, bindings_buf,
        has_arch != 0 ? unsafe_position<ObjectStore>(obj).libraries.data : address(),
        has_arch != 0 ? unsafe_position<ObjectStore>(obj).exports.data : address(),
        has_res != 0 ? unsafe_position<ObjectStore>(obj).res_codes.data : address(),
        frames_buf, calls_buf
    );
    EncodedMetadata meta = encode_object_bytes(mobj, mrows);
    free_bytes(bindings_buf);
    free_bytes(frames_buf);
    free_bytes(calls_buf);
    return meta;
}

address build_coff_defs(address obj) on cpu {
    Rows syms = unsafe_position<ObjectStore>(obj).symbols;
    if (syms.count == 0u64) { return address(); }
    address defs_buf = obj_must_alloc_bytes(syms.count * size_of<BindingDefinition>());
    u64 i = 0u64;
    while (i < syms.count) {
        ObjSymbol sym = unsafe_position<ObjSymbol>(obj_row_ptr(syms.data, i, size_of<ObjSymbol>()));
        unsafe_position<BindingDefinition>(obj_row_ptr(defs_buf, i, size_of<BindingDefinition>())) =
            BindingDefinition(sym.name, sym.section, u64(sym.value), u64(sym.function));
        i += 1u64;
    }
    return defs_buf;
}

void fill_coff_sections(address obj, address secs_buf) on cpu {
    Rows secs = unsafe_position<ObjectStore>(obj).sections;
    address rels_data = unsafe_position<ObjectStore>(obj).relocations.data;
    address assocs_data = unsafe_position<ObjectStore>(obj).associated.data;
    u64 i = 0u64;
    while (i < secs.count) {
        ObjSection sec = unsafe_position<ObjSection>(obj_row_ptr(secs.data, i, size_of<ObjSection>()));
        unsafe_position<CoffSection>(obj_row_ptr(secs_buf, i, size_of<CoffSection>())) =
            make_coff_section(sec, rels_data, assocs_data);
        i += 1u64;
    }
}

extern "C" ObjectCoffEncoded object_store_encode_coff(
    address obj, u64 format, BindingBytes build_bytes, u32 has_build
) on cpu {
    MetadataBytes empty = MetadataBytes(address(), 0u64);
    EncodedMetadata meta = encode_store_metadata(obj, format);
    if (meta.preparation.error != 0) {
        if (meta.bytes.data != address()) { release_host_bytes(meta.bytes.data); }
        return ObjectCoffEncoded(HostBytes(address(), 0u64, HostReadError(0, 0)), meta.preparation.error, 0, meta.preparation.conflict);
    }

    u64 sec_count = unsafe_position<ObjectStore>(obj).sections.count;
    u32 has_arch = unsafe_position<ObjectStore>(obj).has_archive;
    u64 extra = 1u64 + u64(has_build != 0) + u64(has_arch != 0);
    u64 total_secs = sec_count + extra;
    address secs_buf = obj_must_alloc_bytes(total_secs * size_of<CoffSection>());
    fill_coff_sections(obj, secs_buf);

    address names_buf = alloc_extra_section_names();
    u64 cur = sec_count;
    unsafe_position<CoffSection>(obj_row_ptr(secs_buf, cur, size_of<CoffSection>())) =
        make_extra_coff_section(names_buf, 7u64, meta.bytes.data, meta.bytes.length, 0x840u64);
    cur += 1u64;
    if (has_build != 0) {
        unsafe_position<CoffSection>(obj_row_ptr(secs_buf, cur, size_of<CoffSection>())) =
            make_extra_coff_section(obj_row_ptr(names_buf, 7u64, 1u64), 8u64, build_bytes.bytes, build_bytes.length, 0x840u64);
        cur += 1u64;
    }
    if (has_arch != 0) {
        BindingBytes ab = unsafe_position<ObjectStore>(obj).archive_bytes;
        unsafe_position<CoffSection>(obj_row_ptr(secs_buf, cur, size_of<CoffSection>())) =
            make_extra_coff_section(obj_row_ptr(names_buf, 15u64, 1u64), 5u64, ab.bytes, ab.length, 0x840u64);
        cur += 1u64;
    }

    address defs_buf = build_coff_defs(obj);
    CoffEncoded coff = encode_coff_bytes(
        unsafe_position<ObjectStore>(obj).name, secs_buf, total_secs, sec_count,
        defs_buf, unsafe_position<ObjectStore>(obj).symbols.count, c_function(read_obj_relocation), address()
    );
    free_bytes(names_buf);
    free_bytes(secs_buf);
    free_bytes(defs_buf);
    if (meta.bytes.data != address()) { release_host_bytes(meta.bytes.data); }
    return ObjectCoffEncoded(coff.bytes, 0, coff.error, empty);
}

extern "C" u32 object_store_with_coff_plan(
    address obj, address context, cfn<void,address,address> consume
) on cpu requires nonzero(consume) {
    Rows secs = unsafe_position<ObjectStore>(obj).sections;
    u64 sec_count = secs.count;
    bool has_code = false;
    u64 ci = 0u64;
    while (ci < sec_count) {
        ObjSection sec = unsafe_position<ObjSection>(obj_row_ptr(secs.data, ci, size_of<ObjSection>()));
        if ((sec.flags & 0x20) != 0) { has_code = true; break; }
        ci += 1u64;
    }
    if (!has_code) {
        consume(context, address());
        return 0;
    }
    address secs_buf = sec_count > 0u64 ? obj_must_alloc_bytes(sec_count * size_of<CoffSection>()) : address();
    if (sec_count > 0u64) {
        fill_coff_sections(obj, secs_buf);
    }
    address defs_buf = build_coff_defs(obj);
    u32 err = with_flat_coff_plan(
        unsafe_position<ObjectStore>(obj).name, secs_buf, sec_count, sec_count,
        defs_buf, unsafe_position<ObjectStore>(obj).symbols.count, c_function(read_obj_relocation), context, consume
    );
    free_bytes(secs_buf);
    free_bytes(defs_buf);
    return err;
}
