module bootstrap.object_restore;
import blink.windows.native_rows;
import blink.windows.coff;
import bootstrap.bindings;
import bootstrap.metadata_read;
import bootstrap.object_read;
import bootstrap.object_store;

BindingBytes copy_read_bytes(address obj, ReadBytes src) on cpu {
    return object_store_copy(obj, BindingBytes(src.bytes, src.length));
}

void restore_assoc_rows(address obj, address assocs, u64 assoc_count, address acurs, u64 total) on cpu {
    if (total == 0u64) { return; }
    Rows arows = unsafe_position<ObjectStore>(obj).associated;
    obj_ensure_rows(arows, total, size_of<u64>());
    arows.count = total;
    unsafe_position<ObjectStore>(obj).associated = arows;
    u64 i = 0u64;
    while (i < assoc_count) {
        RestoredAssociation a = unsafe_position<RestoredAssociation>(obj_row_ptr(assocs, i, size_of<RestoredAssociation>()));
        address cp = obj_row_ptr(acurs, a.parent, size_of<u64>());
        u64 at = unsafe_position<u64>(cp);
        unsafe_position<u64>(cp) = at + 1u64;
        unsafe_position<u64>(obj_row_ptr(arows.data, at, size_of<u64>())) = a.child;
        i += 1u64;
    }
}

void restore_reloc_rows(address obj, address relocs, u64 reloc_count, address rcurs, u64 total) on cpu {
    if (total == 0u64) { return; }
    Rows rrows = unsafe_position<ObjectStore>(obj).relocations;
    obj_ensure_rows(rrows, total, size_of<ObjReloc>());
    rrows.count = total;
    unsafe_position<ObjectStore>(obj).relocations = rrows;
    u64 i = 0u64;
    while (i < reloc_count) {
        RestoredRelocation r = unsafe_position<RestoredRelocation>(obj_row_ptr(relocs, i, size_of<RestoredRelocation>()));
        address cp = obj_row_ptr(rcurs, r.section, size_of<u64>());
        u64 at = unsafe_position<u64>(cp);
        unsafe_position<u64>(cp) = at + 1u64;
        u16 tk = r.target_kind == 0u64 ? u16(0) : (r.target_kind == 1u64 ? u16(2) : u16(1));
        BindingBytes rn = tk == u16(0) ? BindingBytes(address(), 0u64) : copy_read_bytes(obj, r.name);
        BindingBytes rd = tk == u16(2) ? copy_read_bytes(obj, r.dll) : BindingBytes(address(), 0u64);
        unsafe_position<ObjReloc>(obj_row_ptr(rrows.data, at, size_of<ObjReloc>())) = ObjReloc(
            r.offset, u16(r.kind), tk, u32(r.target_value), r.target_section, rn, rd
        );
        i += 1u64;
    }
}

struct SectionCounts {
    address acounts;
    address rcounts;
};

SectionCounts count_restored_children(u64 sc, address assocs, u64 assoc_count, address relocs, u64 reloc_count) on cpu {
    address acounts = obj_must_alloc_zeroed(sc * size_of<u64>());
    address rcounts = obj_must_alloc_zeroed(sc * size_of<u64>());
    u64 i = 0u64;
    while (i < assoc_count) {
        RestoredAssociation a = unsafe_position<RestoredAssociation>(obj_row_ptr(assocs, i, size_of<RestoredAssociation>()));
        unsafe_position<u64>(obj_row_ptr(acounts, a.parent, size_of<u64>())) += 1u64;
        i += 1u64;
    }
    i = 0u64;
    while (i < reloc_count) {
        RestoredRelocation r = unsafe_position<RestoredRelocation>(obj_row_ptr(relocs, i, size_of<RestoredRelocation>()));
        unsafe_position<u64>(obj_row_ptr(rcounts, r.section, size_of<u64>())) += 1u64;
        i += 1u64;
    }
    return SectionCounts(acounts, rcounts);
}

void restore_sections_into(address obj, address ro_ptr) on cpu {
    u64 sc = unsafe_position<RestoredObject>(ro_ptr).section_count;
    if (sc == 0u64) { return; }
    Rows srows = unsafe_position<ObjectStore>(obj).sections;
    obj_ensure_rows(srows, sc, size_of<ObjSection>());
    srows.count = sc;
    unsafe_position<ObjectStore>(obj).sections = srows;

    address assocs = unsafe_position<RestoredObject>(ro_ptr).associations;
    u64 assoc_count = unsafe_position<RestoredObject>(ro_ptr).association_count;
    address relocs = unsafe_position<RestoredObject>(ro_ptr).relocations;
    u64 reloc_count = unsafe_position<RestoredObject>(ro_ptr).relocation_count;
    address secs = unsafe_position<RestoredObject>(ro_ptr).sections;

    SectionCounts cnt = count_restored_children(sc, assocs, assoc_count, relocs, reloc_count);
    u64 aoff = 0u64;
    u64 roff = 0u64;
    address acurs = obj_must_alloc_zeroed(sc * size_of<u64>());
    address rcurs = obj_must_alloc_zeroed(sc * size_of<u64>());
    u64 i = 0u64;
    while (i < sc) {
        RestoredSection rs = unsafe_position<RestoredSection>(obj_row_ptr(secs, i, size_of<RestoredSection>()));
        u64 ac = unsafe_position<u64>(obj_row_ptr(cnt.acounts, i, size_of<u64>()));
        u64 rc = unsafe_position<u64>(obj_row_ptr(cnt.rcounts, i, size_of<u64>()));
        unsafe_position<u64>(obj_row_ptr(acurs, i, size_of<u64>())) = aoff;
        unsafe_position<u64>(obj_row_ptr(rcurs, i, size_of<u64>())) = roff;
        u32 zf = u32(rs.zero_fill != 0u64);
        u64 blen = zf != 0 ? rs.zero_fill : rs.body.length;
        address bptr = zf != 0 ? address() : rs.body.bytes;
        unsafe_position<ObjSection>(obj_row_ptr(srows.data, i, size_of<ObjSection>())) = ObjSection(
            copy_read_bytes(obj, rs.name), bptr, blen, u32(rs.flags), zf, roff, rc, aoff, ac
        );
        aoff += ac;
        roff += rc;
        i += 1u64;
    }
    free_bytes(cnt.acounts);
    free_bytes(cnt.rcounts);
    restore_assoc_rows(obj, assocs, assoc_count, acurs, aoff);
    restore_reloc_rows(obj, relocs, reloc_count, rcurs, roff);
    free_bytes(acurs);
    free_bytes(rcurs);
}

void restore_symbols_into(address obj, address ro_ptr, u32 is_native, address contracts_buf) on cpu {
    address defs = unsafe_position<RestoredObject>(ro_ptr).definitions;
    u64 def_count = unsafe_position<RestoredObject>(ro_ptr).definition_count;
    address bindings = unsafe_position<RestoredObject>(ro_ptr).bindings;
    u64 binding_count = unsafe_position<RestoredObject>(ro_ptr).binding_count;
    u64 i = 0u64;
    while (i < def_count) {
        RestoredDefinition def = unsafe_position<RestoredDefinition>(obj_row_ptr(defs, i, size_of<RestoredDefinition>()));
        BindingBytes sname = BindingBytes(address(), 0u64);
        BindingBytes scontract = BindingBytes(address(), 0u64);
        if (is_native != 0) {
            sname = BindingBytes(def.symbol.name.bytes, def.symbol.name.length);
        } else {
            RestoredBinding rb = unsafe_position<RestoredBinding>(obj_row_ptr(bindings, def.binding_index, size_of<RestoredBinding>()));
            sname = BindingBytes(rb.name.bytes, rb.name.length);
            scontract = unsafe_position<BindingBytes>(obj_row_ptr(contracts_buf, def.binding_index, size_of<BindingBytes>()));
        }
        u32 is_fn = u32(def.symbol.role == u8(1));
        BindingBytes cname = object_store_copy(obj, sname);
        Rows srows = unsafe_position<ObjectStore>(obj).symbols;
        address sslot = obj_push_row(srows, size_of<ObjSymbol>());
        unsafe_position<ObjectStore>(obj).symbols = srows;
        unsafe_position<ObjSymbol>(sslot) = ObjSymbol(cname, scontract, def.section, def.symbol.value, is_fn);
        i += 1u64;
    }
    i = 0u64;
    while (i < binding_count) {
        RestoredBinding rb = unsafe_position<RestoredBinding>(obj_row_ptr(bindings, i, size_of<RestoredBinding>()));
        if (rb.consumed == 0) {
            BindingBytes cname = copy_read_bytes(obj, rb.name);
            BindingBytes ccontract = is_native == 0
                ? unsafe_position<BindingBytes>(obj_row_ptr(contracts_buf, i, size_of<BindingBytes>()))
                : BindingBytes(address(), 0u64);
            Rows irows = unsafe_position<ObjectStore>(obj).imports;
            address islot = obj_push_row(irows, size_of<ObjImport>());
            unsafe_position<ObjectStore>(obj).imports = irows;
            unsafe_position<ObjImport>(islot) = ObjImport(cname, ccontract);
        }
        i += 1u64;
    }
}

void restore_frames_into(address obj, address ro_ptr) on cpu {
    address frames = unsafe_position<RestoredObject>(ro_ptr).frames;
    u64 frame_count = unsafe_position<RestoredObject>(ro_ptr).frame_count;
    address calls = unsafe_position<RestoredObject>(ro_ptr).calls;
    u64 call_cursor = 0u64;
    u64 i = 0u64;
    while (i < frame_count) {
        MetaFrame mf = unsafe_position<MetaFrame>(obj_row_ptr(frames, i, size_of<MetaFrame>()));
        Rows crows = unsafe_position<ObjectStore>(obj).calls;
        u64 call_start = crows.count;
        u64 ci = 0u64;
        while (ci < mf.calls) {
            MetaCall mc = unsafe_position<MetaCall>(obj_row_ptr(calls, call_cursor + ci, size_of<MetaCall>()));
            BindingBytes rsn = mc.kind == 3u64 ? copy_read_bytes(obj, mc.reason) : BindingBytes(address(), 0u64);
            address cslot = obj_push_row(crows, size_of<ObjCall>());
            unsafe_position<ObjCall>(cslot) = ObjCall(u32(mc.kind), 0, mc.offset, rsn);
            ci += 1u64;
        }
        unsafe_position<ObjectStore>(obj).calls = crows;
        call_cursor += mf.calls;
        Rows frows = unsafe_position<ObjectStore>(obj).frames;
        address fslot = obj_push_row(frows, size_of<ObjFrame>());
        unsafe_position<ObjectStore>(obj).frames = frows;
        unsafe_position<ObjFrame>(fslot) = ObjFrame(
            copy_read_bytes(obj, mf.name), u32(mf.has_coff), u32(mf.local),
            mf.section, u32(mf.start), 0, call_start, mf.calls, obj
        );
        i += 1u64;
    }
}

u32 decode_restored_contracts(
    address obj, address bindings, u64 binding_count, address contracts_buf,
    u32 same_producer, address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu {
    if (decode_contract == cfn<DecodedContract,address,ReadBytes,u32>()) { return 1; }
    u64 i = 0u64;
    while (i < binding_count) {
        RestoredBinding rb = unsafe_position<RestoredBinding>(obj_row_ptr(bindings, i, size_of<RestoredBinding>()));
        DecodedContract dc = decode_contract(contract_ctx, rb.value, same_producer);
        if (dc.ok == 0) { return 0; }
        BindingBytes copied = object_store_copy(obj, BindingBytes(dc.bytes, dc.length));
        if (release_contract != cfn<void,address,address,u64>() && dc.bytes != address()) {
            release_contract(contract_ctx, dc.bytes, dc.length);
        }
        unsafe_position<BindingBytes>(obj_row_ptr(contracts_buf, i, size_of<BindingBytes>())) = copied;
        i += 1u64;
    }
    return 1;
}

void restore_archive_and_identity(address obj, address ro_ptr, address reused_libs, u64 reused_lib_count, u32 has_reused_libs) on cpu {
    MetaHeader hdr = unsafe_position<RestoredObject>(ro_ptr).header;
    object_store_set_identity(
        obj, u32(hdr.kind), BindingBytes(hdr.name.bytes, hdr.name.length), u32(hdr.stack),
        BindingBytes(hdr.interface.bytes, hdr.interface.length),
        BindingBytes(hdr.prefix.bytes, hdr.prefix.length),
        BindingBytes(hdr.header.bytes, hdr.header.length),
        BindingBytes(hdr.binding.bytes, hdr.binding.length),
        unsafe_position<RestoredObject>(ro_ptr).requirements,
        unsafe_position<RestoredObject>(ro_ptr).requirement_count
    );
    ReadBytes arch = unsafe_position<RestoredObject>(ro_ptr).archive;
    if (arch.bytes != address()) {
        address libs_src = has_reused_libs != 0 ? reused_libs : unsafe_position<RestoredObject>(ro_ptr).libraries;
        u64 libs_cnt = has_reused_libs != 0 ? reused_lib_count : unsafe_position<RestoredObject>(ro_ptr).library_count;
        object_store_set_archive(
            obj, BindingBytes(arch.bytes, arch.length), 0,
            libs_src, libs_cnt,
            unsafe_position<RestoredObject>(ro_ptr).exports,
            unsafe_position<RestoredObject>(ro_ptr).export_count
        );
        RestoredResource mr = unsafe_position<RestoredObject>(ro_ptr).resource;
        if (mr.present != 0) {
            object_store_set_resource(
                obj, BindingBytes(mr.prefix.bytes, mr.prefix.length),
                u32(mr.types), u32(mr.programs),
                BindingBytes(mr.abi.bytes, mr.abi.length),
                unsafe_position<RestoredObject>(ro_ptr).resource_codes,
                unsafe_position<RestoredObject>(ro_ptr).resource_code_count
            );
        }
    }
}

extern "C" RestoredObjectHandle object_store_restore(
    ReadBytes input,
    ReadBytes headers,
    ReadBytes native_name,
    address reuse_state,
    u64 format,
    RestoreMode mode,
    u32 is_native,
    address reused_libs,
    u64 reused_lib_count,
    u32 has_reused_libs,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu {
    RestoredObject ro = restore_from_reuse(reuse_state, input, headers, native_name, format, mode);
    if (ro.status.format != 0 || ro.status.object != 0 || ro.status.metadata != 0 || ro.has_invalid_utf8 != 0) {
        RestoredObjectHandle fail = RestoredObjectHandle(address(), ro.status, ro.has_invalid_utf8, 0, ro.invalid_utf8);
        release_restored_object(ro.owner);
        return fail;
    }

    address obj = object_store_create();
    address contracts_buf = ro.binding_count > 0u64 ? obj_must_alloc_zeroed(ro.binding_count * size_of<BindingBytes>()) : address();
    if (is_native == 0) {
        u32 ok = decode_restored_contracts(
            obj, ro.bindings, ro.binding_count, contracts_buf,
            u32(reuse_state != address()), contract_ctx, decode_contract, release_contract
        );
        if (ok == 0) {
            free_bytes(contracts_buf);
            object_store_destroy(obj);
            release_restored_object(ro.owner);
            return RestoredObjectHandle(address(), RestoreObjectStatus(0, 0, 0), 0, 1, ReadBytes(address(), 0u64));
        }
    }

    address ro_ptr = address_of(ro);
    restore_archive_and_identity(obj, ro_ptr, reused_libs, reused_lib_count, has_reused_libs);
    restore_sections_into(obj, ro_ptr);
    restore_symbols_into(obj, ro_ptr, is_native, contracts_buf);
    free_bytes(contracts_buf);
    restore_frames_into(obj, ro_ptr);

    release_restored_object(ro.owner);
    return RestoredObjectHandle(obj, RestoreObjectStatus(0, 0, 0), 0, 0, ReadBytes(address(), 0u64));
}
