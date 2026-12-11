module bootstrap.object_restore;
import blink.windows.native_rows;
import blink.windows.coff;
import blink.windows.path;
import blink.windows.path_core;
import blink.windows.system;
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

bool is_absolute_windows_path(UnitSpan path) on cpu {
    LexicalPrefix pre = lexical_prefix(path, false);
    if (pre.end == 0u64) { return false; }
    if (pre.end == 2u64) {
        return path.length > 2u64 && lexical_separator(unit(path, 2u64), false);
    }
    return true;
}

bool check_reuse_library(ReadBytes raw, inout u32 missing, inout u32 io_status) on cpu {
    if (raw.length == 0u64 || raw.bytes == address()) { return true; }
    if (raw.length > 2147483647u64) { io_status = 87; return false; }
    i32 needed = MultiByteToWideChar(65001, 0, raw.bytes, i32(raw.length), address(), i32(0));
    if (needed <= i32(0)) { return true; }
    u64 units = u64(needed);
    address wide = alloc_bytes((units + 1u64) * 2u64);
    if (wide == address()) { io_status = 8; return false; }
    MultiByteToWideChar(65001, 0, raw.bytes, i32(raw.length), wide, needed);
    unsafe_position<u16>(unsafe_address(address_bits(wide) + units * 2u64)) = u16(0);
    if (!is_absolute_windows_path(UnitSpan(wide, units))) {
        free_bytes(wide);
        return true;
    }
    u64 k = 0u64;
    while (k < units) {
        if (unsafe_position<u16>(unsafe_address(address_bits(wide) + k * 2u64)) == u16(0)) {
            free_bytes(wide);
            io_status = 87;
            return false;
        }
        k += 1u64;
    }
    result<bool,ExistsError> exists = native_path_exists(wide);
    free_bytes(wide);
    match (exists) {
        Ok(present) {
            if (!present) { missing = 1; return false; }
            return true;
        }
        Err(err) {
            match (err) {
                ExistsError::Query(code) { io_status = code; }
                ExistsError::Close(closing) { io_status = closing.code; }
            }
            return false;
        }
    }
}

void restore_interface_symbols_into(address obj, address ro_ptr, address contracts_buf) on cpu {
    address bindings = unsafe_position<RestoredObject>(ro_ptr).bindings;
    u64 binding_count = unsafe_position<RestoredObject>(ro_ptr).binding_count;
    u64 i = 0u64;
    while (i < binding_count) {
        RestoredBinding rb = unsafe_position<RestoredBinding>(obj_row_ptr(bindings, i, size_of<RestoredBinding>()));
        BindingBytes cname = copy_read_bytes(obj, rb.name);
        BindingBytes ccontract = unsafe_position<BindingBytes>(obj_row_ptr(contracts_buf, i, size_of<BindingBytes>()));
        Rows srows = unsafe_position<ObjectStore>(obj).symbols;
        address sslot = obj_push_row(srows, size_of<ObjSymbol>());
        unsafe_position<ObjectStore>(obj).symbols = srows;
        unsafe_position<ObjSymbol>(sslot) = ObjSymbol(cname, ccontract, 0u64, 0, 0);
        i += 1u64;
    }
}

RestoreError flatten_restore_error(RestoreObjectStatus st, u32 bad_utf8, ReadBytes utf8) on cpu {
    ReadBytes none = ReadBytes(address(), 0u64);
    if (st.format != 0) { return RestoreError(1, st.format, none); }
    if (st.object != 0) { return RestoreError(2, st.object, none); }
    if (st.metadata != 0) { return RestoreError(3, st.metadata, none); }
    if (bad_utf8 != 0) { return RestoreError(8, 1, utf8); }
    return RestoreError(0, 0, none);
}

void destroy_handle_prefix(address handles, u64 count) on cpu {
    u64 j = 0u64;
    while (j < count) {
        object_store_destroy(unsafe_position<address>(obj_row_ptr(handles, j, size_of<address>())));
        j += 1u64;
    }
    free_bytes(handles);
}

ReadBytes slice_input(ReadBytes input, ObjectArchiveRange r) on cpu {
    return ReadBytes(unsafe_address(address_bits(input.bytes) + r.start), r.length);
}

extern "C" RestoredObjectHandle object_store_restore(
    ReadBytes input,
    ReadBytes section_headers,
    ReadBytes native_name,
    address reuse_state,
    u64 format,
    RestoreMode mode,
    u32 is_native,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu {
    ReadBytes none = ReadBytes(address(), 0u64);
    RestoreError ok_err = RestoreError(0, 0, none);
    ReadBytes resolved_headers = section_headers;
    if (reuse_state == address() && resolved_headers.bytes == address()) {
        ReadRange hdr = headers(input);
        if (hdr.error != 0) {
            return RestoredObjectHandle(address(), RestoreError(1, hdr.error, none), none);
        }
        resolved_headers = hdr.bytes;
    }

    address libs_owner = address();
    address reused_libs = address();
    u64 reused_lib_count = 0u64;
    u32 has_reused_libs = 0;
    if (reuse_state != address()) {
        RestoredObject libs_ro = restore_from_reuse(reuse_state, none, none, none, format, RestoreMode::LibrariesOnly);
        RestoreError err = flatten_restore_error(libs_ro.status, libs_ro.has_invalid_utf8, libs_ro.invalid_utf8);
        if (err.group != 0) {
            release_restored_object(libs_ro.owner);
            return RestoredObjectHandle(address(), err, none);
        }
        u64 li = 0u64;
        while (li < libs_ro.library_count) {
            ReadBytes lib = unsafe_position<ReadBytes>(obj_row_ptr(libs_ro.libraries, li, size_of<ReadBytes>()));
            u32 missing = 0;
            u32 io_status = 0;
            if (!check_reuse_library(lib, missing, io_status)) {
                release_restored_object(libs_ro.owner);
                RestoreError lib_err = io_status != 0 ? RestoreError(10, io_status, none) : RestoreError(11, 1, none);
                return RestoredObjectHandle(address(), lib_err, none);
            }
            li += 1u64;
        }
        libs_owner = libs_ro.owner;
        reused_libs = libs_ro.libraries;
        reused_lib_count = libs_ro.library_count;
        has_reused_libs = 1;
    }

    RestoredObject ro = restore_from_reuse(reuse_state, input, resolved_headers, native_name, format, mode);
    RestoreError ro_err = flatten_restore_error(ro.status, ro.has_invalid_utf8, ro.invalid_utf8);
    if (ro_err.group != 0) {
        release_restored_object(libs_owner);
        release_restored_object(ro.owner);
        return RestoredObjectHandle(address(), ro_err, none);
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
            release_restored_object(libs_owner);
            release_restored_object(ro.owner);
            return RestoredObjectHandle(address(), RestoreError(9, 1, none), none);
        }
    }

    address ro_ptr = address_of(ro);
    restore_archive_and_identity(obj, ro_ptr, reused_libs, reused_lib_count, has_reused_libs);
    if (mode == RestoreMode::InterfaceOnly) {
        restore_interface_symbols_into(obj, ro_ptr, contracts_buf);
        free_bytes(contracts_buf);
    } else {
        restore_sections_into(obj, ro_ptr);
        restore_symbols_into(obj, ro_ptr, is_native, contracts_buf);
        free_bytes(contracts_buf);
        restore_frames_into(obj, ro_ptr);
    }

    release_restored_object(libs_owner);
    release_restored_object(ro.owner);
    return RestoredObjectHandle(obj, ok_err, none);
}

extern "C" RestoredObjectBatch object_store_restore_interfaces(
    ReadBytes input,
    u64 format,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu {
    ReadBytes none = ReadBytes(address(), 0u64);
    RestoreError ok_err = RestoreError(0, 0, none);
    ObjectArchiveRead ok_arch = ObjectArchiveRead(0, 0u64, ObjectArchiveRange(0u64, 0u64));
    if (!object_archive_has_signature(input)) {
        RestoredObjectHandle one = object_store_restore(
            input, none, none, address(), format, RestoreMode::InterfaceOnly, 0,
            contract_ctx, decode_contract, release_contract
        );
        if (one.error.group != 0) {
            return RestoredObjectBatch(address(), 0u64, one.error, ok_arch, none);
        }
        address handles = obj_must_alloc_bytes(size_of<address>());
        unsafe_position<address>(handles) = one.object;
        return RestoredObjectBatch(handles, 1u64, ok_err, ok_arch, none);
    }

    ObjectArchiveList list = object_archive_list_members(input);
    if (list.read.error != 0) {
        object_archive_release_members(list.members);
        return RestoredObjectBatch(address(), 0u64, ok_err, list.read, none);
    }
    address handles = list.count > 0u64 ? obj_must_alloc_bytes(list.count * size_of<address>()) : address();
    u64 i = 0u64;
    while (i < list.count) {
        ObjectArchiveMember m = unsafe_position<ObjectArchiveMember>(
            obj_row_ptr(list.members, i, size_of<ObjectArchiveMember>())
        );
        RestoredObjectHandle one = object_store_restore(
            slice_input(input, m.body), none, none, address(), format, RestoreMode::InterfaceOnly, 0,
            contract_ctx, decode_contract, release_contract
        );
        if (one.error.group != 0) {
            destroy_handle_prefix(handles, i);
            ReadBytes mname = slice_input(input, m.name);
            object_archive_release_members(list.members);
            return RestoredObjectBatch(address(), 0u64, one.error, ok_arch, mname);
        }
        unsafe_position<address>(obj_row_ptr(handles, i, size_of<address>())) = one.object;
        i += 1u64;
    }
    object_archive_release_members(list.members);
    return RestoredObjectBatch(handles, list.count, ok_err, ok_arch, none);
}

extern "C" RestoredObjectBatch object_store_restore_library(
    address library,
    ReadBytes input,
    u64 format,
    u32 is_native,
    RestoreMode mode,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu {
    ReadBytes none = ReadBytes(address(), 0u64);
    RestoreError ok_err = RestoreError(0, 0, none);
    ObjectArchiveRead ok_arch = ObjectArchiveRead(0, 0u64, ObjectArchiveRange(0u64, 0u64));
    u64 total = object_library_member_count(library);
    address handles = total > 0u64 ? obj_must_alloc_bytes(total * size_of<address>()) : address();
    u64 out_count = 0u64;
    u64 i = 0u64;
    while (i < total) {
        ObjectArchiveMemberState st = object_library_member(library, i);
        if (st.available != 0) {
            ReadBytes mname = slice_input(input, st.member.name);
            ReadBytes mbody = slice_input(input, st.member.body);
            u32 eff_native = mode == RestoreMode::InterfaceOnly ? 0 : is_native;
            RestoreMode eff_mode = eff_native != 0 ? RestoreMode::LinkNoStack : mode;
            ReadBytes eff_name = eff_native != 0 ? mname : none;
            RestoredObjectHandle one = object_store_restore(
                mbody, none, eff_name, address(), format, eff_mode, eff_native,
                contract_ctx, decode_contract, release_contract
            );
            if (one.error.group != 0) {
                destroy_handle_prefix(handles, out_count);
                return RestoredObjectBatch(address(), 0u64, one.error, ok_arch, mname);
            }
            unsafe_position<address>(obj_row_ptr(handles, out_count, size_of<address>())) = one.object;
            out_count += 1u64;
        }
        i += 1u64;
    }
    return RestoredObjectBatch(handles, out_count, ok_err, ok_arch, none);
}

extern "C" RestoredObjectHandle object_store_extract_library_member(
    address library,
    ReadBytes input,
    ReadBytes symbol,
    u64 format,
    u32 is_native,
    RestoreMode mode,
    address contract_ctx,
    cfn<DecodedContract,address,ReadBytes,u32> decode_contract,
    cfn<void,address,address,u64> release_contract
) on cpu {
    ReadBytes none = ReadBytes(address(), 0u64);
    ObjectArchiveSelection sel = object_library_take(library, symbol);
    if (sel.result == 0) {
        return RestoredObjectHandle(address(), RestoreError(11, 1, none), none);
    }
    if (sel.result != 1) {
        return RestoredObjectHandle(address(), RestoreError(12, 1, none), none);
    }
    ReadBytes mname = slice_input(input, sel.member.name);
    ReadBytes mbody = slice_input(input, sel.member.body);
    RestoreMode eff_mode = is_native != 0 ? RestoreMode::LinkNoStack : mode;
    ReadBytes eff_name = is_native != 0 ? mname : none;
    RestoredObjectHandle one = object_store_restore(
        mbody, none, eff_name, address(), format, eff_mode, is_native,
        contract_ctx, decode_contract, release_contract
    );
    if (one.error.group != 0) {
        return RestoredObjectHandle(address(), one.error, mname);
    }
    if (unsafe_position<ObjectStore>(one.object).kind != 2) {
        object_store_destroy(one.object);
        return RestoredObjectHandle(address(), RestoreError(13, 1, none), mname);
    }
    return one;
}

extern "C" void release_restored_batch(address handles) on cpu {
    free_bytes(handles);
}
