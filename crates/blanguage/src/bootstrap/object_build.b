module bootstrap.object_build;
import blink.windows.native_rows;
import bootstrap.bindings;
import bootstrap.object_store;
import bootstrap.object_emit;
import bootstrap.resource_factory;

address ptr_at(address base, u64 index, u64 stride) on cpu {
    return unsafe_address(address_bits(base) + index * stride);
}

BindingBytes concat_two(address obj, address a, u64 alen, address b, u64 blen) on cpu {
    u64 total = alen + blen;
    address dst = object_store_alloc_bytes(obj, total);
    if (alen > 0u64) { copy_bytes(dst, a, alen); }
    if (blen > 0u64) { copy_bytes(unsafe_address(address_bits(dst) + alen), b, blen); }
    return BindingBytes(dst, total);
}

BindingBytes format_print_name(address obj, u32 scalar) on cpu {
    array<u8,12> buf = array<u8,12>(
        u8(80), u8(114), u8(105), u8(110), u8(116), u8(40), // "Print("
        u8(0), u8(0), u8(0), u8(0), u8(0), u8(0)
    );
    u32 len = 6;
    if (scalar == 0) { buf[6]=u8(70); buf[7]=u8(51); buf[8]=u8(50); len=9; }        // F32
    else if (scalar == 1) { buf[6]=u8(85); buf[7]=u8(51); buf[8]=u8(50); len=9; }   // U32
    else if (scalar == 2) { buf[6]=u8(73); buf[7]=u8(51); buf[8]=u8(50); len=9; }   // I32
    else if (scalar == 3) { buf[6]=u8(66); buf[7]=u8(111); buf[8]=u8(111); buf[9]=u8(108); len=10; } // Bool
    else if (scalar == 4) { buf[6]=u8(85); buf[7]=u8(54); buf[8]=u8(52); len=9; }   // U64
    else if (scalar == 5) { buf[6]=u8(73); buf[7]=u8(54); buf[8]=u8(52); len=9; }   // I64
    else if (scalar == 6) { buf[6]=u8(70); buf[7]=u8(54); buf[8]=u8(52); len=9; }   // F64
    else if (scalar == 7) { buf[6]=u8(85); buf[7]=u8(56); len=8; }                  // U8
    else if (scalar == 8) { buf[6]=u8(73); buf[7]=u8(56); len=8; }                  // I8
    else if (scalar == 9) { buf[6]=u8(85); buf[7]=u8(49); buf[8]=u8(54); len=9; }   // U16
    else { buf[6]=u8(73); buf[7]=u8(49); buf[8]=u8(54); len=9; }                    // I16
    buf[len] = u8(41); // ')'
    len += 1;
    return object_store_copy(obj, BindingBytes(address_of(buf[0]), u64(len)));
}

BindingBytes format_external_name(address obj, BindingBytes lib, BindingBytes sym) on cpu {
    array<u8,34> p1 = array<u8,34>(
        u8(69), u8(120), u8(116), u8(101), u8(114), u8(110), u8(97), u8(108),
        u8(40), u8(69), u8(120), u8(116), u8(101), u8(114), u8(110), u8(97), u8(108),
        u8(78), u8(97), u8(109), u8(101), u8(32), u8(123), u8(32),
        u8(108), u8(105), u8(98), u8(114), u8(97), u8(114), u8(121), u8(58), u8(32), u8(34)
    );
    array<u8,12> p2 = array<u8,12>(
        u8(34), u8(44), u8(32), u8(115), u8(121), u8(109), u8(98), u8(111), u8(108), u8(58), u8(32), u8(34)
    );
    array<u8,4> p3 = array<u8,4>(u8(34), u8(32), u8(125), u8(41));
    u64 total = 34u64 + lib.length + 12u64 + sym.length + 4u64;
    address dst = object_store_alloc_bytes(obj, total);
    u64 at = 0u64;
    copy_bytes(unsafe_address(address_bits(dst) + at), address_of(p1[0]), 34u64); at += 34u64;
    if (lib.length > 0u64) { copy_bytes(unsafe_address(address_bits(dst) + at), lib.bytes, lib.length); at += lib.length; }
    copy_bytes(unsafe_address(address_bits(dst) + at), address_of(p2[0]), 12u64); at += 12u64;
    if (sym.length > 0u64) { copy_bytes(unsafe_address(address_bits(dst) + at), sym.bytes, sym.length); at += sym.length; }
    copy_bytes(unsafe_address(address_bits(dst) + at), address_of(p3[0]), 4u64);
    return BindingBytes(dst, total);
}

struct DefinedPos {
    BindingBytes name;
    u64 section;
};

struct GroupedRelocs {
    address counts;
    address starts;
    address relocs;
};

GroupedRelocs group_emitted_relocs(u64 sc, address erelocs, u64 rc_total) on cpu {
    address rcounts = sc > 0u64 ? obj_must_alloc_zeroed(sc * size_of<u64>()) : address();
    u64 i = 0u64;
    while (i < rc_total) {
        EmittedRelocation er = unsafe_position<EmittedRelocation>(ptr_at(erelocs, i, size_of<EmittedRelocation>()));
        unsafe_position<u64>(ptr_at(rcounts, u64(er.section), size_of<u64>())) += 1u64;
        i += 1u64;
    }
    address rstarts = sc > 0u64 ? obj_must_alloc_zeroed(sc * size_of<u64>()) : address();
    address rcurs = sc > 0u64 ? obj_must_alloc_zeroed(sc * size_of<u64>()) : address();
    u64 roff = 0u64;
    i = 0u64;
    while (i < sc) {
        unsafe_position<u64>(ptr_at(rstarts, i, size_of<u64>())) = roff;
        unsafe_position<u64>(ptr_at(rcurs, i, size_of<u64>())) = roff;
        roff += unsafe_position<u64>(ptr_at(rcounts, i, size_of<u64>()));
        i += 1u64;
    }
    address grouped_relocs = rc_total > 0u64 ? obj_must_alloc_bytes(rc_total * size_of<ObjReloc>()) : address();
    i = 0u64;
    while (i < rc_total) {
        EmittedRelocation er = unsafe_position<EmittedRelocation>(ptr_at(erelocs, i, size_of<EmittedRelocation>()));
        address cp = ptr_at(rcurs, u64(er.section), size_of<u64>());
        u64 at = unsafe_position<u64>(cp);
        unsafe_position<u64>(cp) = at + 1u64;
        u16 tk = u16(u32(er.target));
        BindingBytes rn = tk == u16(0) ? BindingBytes(address(), 0u64) : er.name;
        BindingBytes rd = tk == u16(2) ? er.dll : BindingBytes(address(), 0u64);
        unsafe_position<ObjReloc>(ptr_at(grouped_relocs, at, size_of<ObjReloc>())) =
            ObjReloc(u64(er.offset), er.kind, tk, 0, u64(er.target_section), rn, rd);
        i += 1u64;
    }
    free_bytes(rcurs);
    return GroupedRelocs(rcounts, rstarts, grouped_relocs);
}

address add_emitted_sections(
    address obj, address emitted_ptr, address input_ptr, address extra_ptr
) on cpu {
    u64 sc = u64(unsafe_position<EmittedObject>(emitted_ptr).section_count);
    u64 rc_total = u64(unsafe_position<EmittedObject>(emitted_ptr).relocation_count);
    address erelocs = unsafe_position<EmittedObject>(emitted_ptr).relocations;
    address esecs = unsafe_position<EmittedObject>(emitted_ptr).sections;
    address ifuncs = unsafe_position<EmitObjectInput>(input_ptr).functions;
    address code_lens = unsafe_position<ObjectBuildExtra>(extra_ptr).code_lens;
    address unwind_ptrs = unsafe_position<ObjectBuildExtra>(extra_ptr).unwind_ptrs;
    address unwind_lens = unsafe_position<ObjectBuildExtra>(extra_ptr).unwind_lens;

    GroupedRelocs gr = group_emitted_relocs(sc, erelocs, rc_total);
    address layouts = sc > 0u64 ? object_store_alloc_bytes(obj, sc * size_of<EmittedLayoutInfo>()) : address();
    array<u8,5> n_text = array<u8,5>(u8(46), u8(116), u8(101), u8(120), u8(116));
    array<u8,6> n_pdata = array<u8,6>(u8(46), u8(112), u8(100), u8(97), u8(116), u8(97));
    array<u8,6> n_xdata = array<u8,6>(u8(46), u8(120), u8(100), u8(97), u8(116), u8(97));
    u64 i = 0u64;
    while (i < sc) {
        EmittedSection es = unsafe_position<EmittedSection>(ptr_at(esecs, i, size_of<EmittedSection>()));
        BindingBytes sname = BindingBytes(address_of(n_text[0]), 5u64);
        address sbody = es.bytes;
        u64 slen = u64(es.length);
        if (es.kind == EmittedSectionKind::InputText) {
            EmittedFunctionInput fin = unsafe_position<EmittedFunctionInput>(ptr_at(ifuncs, u64(es.source_index), size_of<EmittedFunctionInput>()));
            sbody = fin.code;
            slen = unsafe_position<u64>(ptr_at(code_lens, u64(es.source_index), size_of<u64>()));
        } else if (es.kind == EmittedSectionKind::InputXdata) {
            sname = BindingBytes(address_of(n_xdata[0]), 6u64);
            sbody = unsafe_position<address>(ptr_at(unwind_ptrs, u64(es.source_index), size_of<address>()));
            slen = unsafe_position<u64>(ptr_at(unwind_lens, u64(es.source_index), size_of<u64>()));
        } else if (es.kind == EmittedSectionKind::GeneratedPdata) {
            sname = BindingBytes(address_of(n_pdata[0]), 6u64);
        } else if (es.kind == EmittedSectionKind::GeneratedXdata) {
            sname = BindingBytes(address_of(n_xdata[0]), 6u64);
        }
        array<u64,2> assocs = array<u64,2>(u64(es.pdata), u64(es.xdata));
        u64 rc = unsafe_position<u64>(ptr_at(gr.counts, i, size_of<u64>()));
        u64 rs = unsafe_position<u64>(ptr_at(gr.starts, i, size_of<u64>()));
        address rp = rc > 0u64 ? ptr_at(gr.relocs, rs, size_of<ObjReloc>()) : address();
        object_store_add_section(
            obj, sname, sbody, slen, es.flags, 0, 1,
            rp, rc, address_of(assocs[0]), es.has_associated != 0 ? 2u64 : 0u64
        );
        unsafe_position<EmittedLayoutInfo>(ptr_at(layouts, i, size_of<EmittedLayoutInfo>())) =
            EmittedLayoutInfo(es.layout_kind, es.layout_scalar, u64(es.source_index));
        i += 1u64;
    }
    free_bytes(gr.counts);
    free_bytes(gr.starts);
    free_bytes(gr.relocs);
    return layouts;
}

u64 add_emitted_frames(
    address obj, address emitted_ptr, address input_ptr, address pos_buf, address frame_names
) on cpu {
    u64 fc = u64(unsafe_position<EmittedObject>(emitted_ptr).frame_count);
    address eframes = unsafe_position<EmittedObject>(emitted_ptr).frames;
    address ecalls = unsafe_position<EmittedObject>(emitted_ptr).calls;
    address ifuncs = unsafe_position<EmitObjectInput>(input_ptr).functions;
    address irels = unsafe_position<EmitObjectInput>(input_ptr).relocations;
    array<u8,14> startup_name = array<u8,14>(
        u8(109), u8(97), u8(105), u8(110), u8(67), u8(82), u8(84),
        u8(83), u8(116), u8(97), u8(114), u8(116), u8(117), u8(112)
    );
    array<u8,6> entry_pfx = array<u8,6>(u8(101), u8(110), u8(116), u8(114), u8(121), u8(32));
    u64 pos_count = 0u64;
    u64 i = 0u64;
    while (i < fc) {
        EmittedFrame ef = unsafe_position<EmittedFrame>(ptr_at(eframes, i, size_of<EmittedFrame>()));
        BindingBytes fname = BindingBytes(address(), 0u64);
        if (ef.kind == EmittedFrameKind::Startup) {
            fname = object_store_copy(obj, BindingBytes(address_of(startup_name[0]), 14u64));
        } else if (ef.kind == EmittedFrameKind::Entry) {
            EmittedFunctionInput fin = unsafe_position<EmittedFunctionInput>(ptr_at(ifuncs, u64(ef.source_index), size_of<EmittedFunctionInput>()));
            fname = concat_two(obj, address_of(entry_pfx[0]), 6u64, fin.name.bytes, fin.name.length);
        } else if (ef.kind == EmittedFrameKind::Defined) {
            EmittedFunctionInput fin = unsafe_position<EmittedFunctionInput>(ptr_at(ifuncs, u64(ef.source_index), size_of<EmittedFunctionInput>()));
            fname = fin.name;
            unsafe_position<DefinedPos>(ptr_at(pos_buf, pos_count, size_of<DefinedPos>())) = DefinedPos(fname, u64(ef.section));
            pos_count += 1u64;
        } else {
            EmittedInputRelocation ir = unsafe_position<EmittedInputRelocation>(ptr_at(irels, u64(ef.source_index), size_of<EmittedInputRelocation>()));
            fname = ir.kind == NativeTargetKind::Print
                ? format_print_name(obj, ir.scalar)
                : format_external_name(obj, ir.first, ir.second);
        }
        unsafe_position<BindingBytes>(ptr_at(frame_names, i, size_of<BindingBytes>())) = fname;

        u64 cc = u64(ef.call_count);
        address cbuf = cc > 0u64 ? obj_must_alloc_bytes(cc * size_of<ObjCall>()) : address();
        u64 ci = 0u64;
        while (ci < cc) {
            EmittedCall ec = unsafe_position<EmittedCall>(ptr_at(ecalls, u64(ef.call_start) + ci, size_of<EmittedCall>()));
            u32 ck = ec.kind <= 1 ? ec.kind : 2;
            unsafe_position<ObjCall>(ptr_at(cbuf, ci, size_of<ObjCall>())) =
                ObjCall(ck, 0, u64(ec.relocation), BindingBytes(address(), 0u64));
            ci += 1u64;
        }
        object_store_add_frame(obj, fname, 1, u64(ef.section), 0, ef.local, cbuf, cc);
        free_bytes(cbuf);
        i += 1u64;
    }
    return pos_count;
}

void add_emitted_symbols(
    address obj, u32 kind, address emitted_ptr, address extra_ptr,
    address pos_buf, u64 pos_count, address frame_names
) on cpu {
    BindingBytes empty = BindingBytes(address(), 0u64);
    u64 i = 0u64;
    if (kind == 0) {
        array<u8,4> main_nm = array<u8,4>(u8(109), u8(97), u8(105), u8(110));
        u64 main_sec = u64(unsafe_position<EmittedObject>(emitted_ptr).main_section);
        while (i < pos_count) {
            DefinedPos dp = unsafe_position<DefinedPos>(ptr_at(pos_buf, i, size_of<DefinedPos>()));
            if (bytes_compare(dp.name, BindingBytes(address_of(main_nm[0]), 4u64)) == i32(0)) {
                main_sec = dp.section;
                break;
            }
            i += 1u64;
        }
        object_store_add_symbol(obj, BindingBytes(address_of(main_nm[0]), 4u64), main_sec, 0, 1, empty);
    } else if (kind == 2) {
        u64 ecnt = unsafe_position<ObjectBuildExtra>(extra_ptr).export_count;
        address enames = unsafe_position<ObjectBuildExtra>(extra_ptr).export_names;
        address econtracts = unsafe_position<ObjectBuildExtra>(extra_ptr).export_contracts;
        while (i < ecnt) {
            BindingBytes ename = unsafe_position<BindingBytes>(ptr_at(enames, i, size_of<BindingBytes>()));
            BindingBytes econtract = unsafe_position<BindingBytes>(ptr_at(econtracts, i, size_of<BindingBytes>()));
            u64 sec = 0u64;
            u64 j = 0u64;
            while (j < pos_count) {
                DefinedPos dp = unsafe_position<DefinedPos>(ptr_at(pos_buf, j, size_of<DefinedPos>()));
                if (bytes_compare(dp.name, ename) == i32(0)) { sec = dp.section; break; }
                j += 1u64;
            }
            object_store_add_symbol(obj, ename, sec, 0, 1, econtract);
            i += 1u64;
        }
    }
    if (unsafe_position<ObjectBuildExtra>(extra_ptr).add_defined_symbols != 0) {
        i = 0u64;
        while (i < pos_count) {
            DefinedPos dp = unsafe_position<DefinedPos>(ptr_at(pos_buf, i, size_of<DefinedPos>()));
            object_store_add_symbol(obj, dp.name, dp.section, 0, 1, empty);
            i += 1u64;
        }
    } else {
        u64 fstart = u64(unsafe_position<EmittedObject>(emitted_ptr).first_factory_frame);
        u64 fcnt = u64(unsafe_position<EmittedObject>(emitted_ptr).factory_count);
        address eframes = unsafe_position<EmittedObject>(emitted_ptr).frames;
        i = 0u64;
        while (i < fcnt) {
            BindingBytes fnm = unsafe_position<BindingBytes>(ptr_at(frame_names, fstart + i, size_of<BindingBytes>()));
            EmittedFrame ef = unsafe_position<EmittedFrame>(ptr_at(eframes, fstart + i, size_of<EmittedFrame>()));
            object_store_add_symbol(obj, fnm, u64(ef.section), 0, 1, empty);
            i += 1u64;
        }
    }
}

address copy_emitted_imports_and_factories(address obj, address emitted_ptr, address input_ptr, address extra_ptr) on cpu {
    u64 icnt = u64(unsafe_position<EmitObjectInput>(input_ptr).import_count);
    address imps = unsafe_position<EmitObjectInput>(input_ptr).imports;
    address icontracts = unsafe_position<ObjectBuildExtra>(extra_ptr).import_contracts;
    u64 i = 0u64;
    while (i < icnt) {
        BindingBytes iname = unsafe_position<BindingBytes>(ptr_at(imps, i, size_of<BindingBytes>()));
        BindingBytes icontract = unsafe_position<BindingBytes>(ptr_at(icontracts, i, size_of<BindingBytes>()));
        object_store_add_import(obj, iname, icontract);
        i += 1u64;
    }
    u64 fe_cnt = u64(unsafe_position<EmittedObject>(emitted_ptr).factory_count);
    address efacts = unsafe_position<EmittedObject>(emitted_ptr).factories;
    address fe_buf = fe_cnt > 0u64 ? object_store_alloc_bytes(obj, fe_cnt * size_of<FactoryRelocation>()) : address();
    i = 0u64;
    while (i < fe_cnt) {
        EmittedFactory ef = unsafe_position<EmittedFactory>(ptr_at(efacts, i, size_of<EmittedFactory>()));
        unsafe_position<FactoryRelocation>(ptr_at(fe_buf, i, size_of<FactoryRelocation>())) =
            FactoryRelocation(ef.offset, ef.section, ef.kind);
        i += 1u64;
    }
    return fe_buf;
}

extern "C" EmittedObjectBuild object_build_emitted(
    EmitObjectInput emit_input,
    ObjectBuildIdentity identity,
    ObjectBuildExtra extra
) on cpu {
    EmittedObject emitted = emit_native_object(emit_input);
    if (emitted.status != EmitObjectStatus::Ready) {
        EmittedObjectBuild fail = EmittedObjectBuild(
            address(), emitted.status, 0, emitted.missing_function,
            address(), 0u64, address(), 0u64
        );
        release_emitted_object(emitted.owner);
        return fail;
    }

    address obj = object_store_create();
    object_store_set_identity(
        obj, identity.kind, identity.name, emitted.stack_bytes,
        identity.interface, identity.prefix, identity.header, identity.binding,
        identity.requirements, identity.requirement_count
    );

    address em_ptr = address_of(emitted);
    address in_ptr = address_of(emit_input);
    address ex_ptr = address_of(extra);

    address layouts = add_emitted_sections(obj, em_ptr, in_ptr, ex_ptr);
    u64 fc = u64(emitted.frame_count);
    address pos_buf = fc > 0u64 ? obj_must_alloc_bytes(fc * size_of<DefinedPos>()) : address();
    address frame_names = fc > 0u64 ? obj_must_alloc_bytes(fc * size_of<BindingBytes>()) : address();
    u64 pos_count = add_emitted_frames(obj, em_ptr, in_ptr, pos_buf, frame_names);
    add_emitted_symbols(obj, identity.kind, em_ptr, ex_ptr, pos_buf, pos_count, frame_names);
    free_bytes(pos_buf);
    free_bytes(frame_names);

    address fe_buf = copy_emitted_imports_and_factories(obj, em_ptr, in_ptr, ex_ptr);
    u64 fe_cnt = u64(emitted.factory_count);
    u64 sc = u64(emitted.section_count);
    u32 stack_b = emitted.stack_bytes;
    release_emitted_object(emitted.owner);
    return EmittedObjectBuild(obj, EmitObjectStatus::Ready, stack_b, BindingBytes(address(), 0u64), fe_buf, fe_cnt, layouts, sc);
}

// ---- Factory Emit directly into ObjectStore ----

struct FactoryEmitCtx {
    address obj;
    BindingBytes image;
    address entries;
    u64 entry_count;
    BindingBytes abi;
    u64 code_section;
};

extern "C" void factory_add_section(address context, FactorySection input) on cpu {
    FactoryEmitCtx ctx = unsafe_position<FactoryEmitCtx>(context);
    BindingBytes empty = BindingBytes(address(), 0u64);
    if (input.kind == FactorySectionKind::Image) {
        object_store_add_section(ctx.obj, input.name, ctx.image.bytes, ctx.image.length, input.flags, 0, 1, address(), 0u64, address(), 0u64);
        return;
    }
    if (input.kind == FactorySectionKind::Ranges) {
        address rbuf = ctx.entry_count > 0u64 ? obj_must_alloc_bytes(ctx.entry_count * size_of<ObjReloc>()) : address();
        u64 i = 0u64;
        while (i < ctx.entry_count) {
            FactoryRelocation fr = unsafe_position<FactoryRelocation>(ptr_at(ctx.entries, i, size_of<FactoryRelocation>()));
            unsafe_position<ObjReloc>(ptr_at(rbuf, i, size_of<ObjReloc>())) =
                ObjReloc(u64(fr.offset), fr.kind, u16(0), 0, u64(fr.section), empty, empty);
            i += 1u64;
        }
        object_store_add_section(ctx.obj, input.name, address(), u64(input.length), input.flags, 0, 1, rbuf, ctx.entry_count, address(), 0u64);
        free_bytes(rbuf);
        return;
    }
    u64 rc = u64(input.relocation_count);
    address rbuf = rc > 0u64 ? obj_must_alloc_bytes(rc * size_of<ObjReloc>()) : address();
    u64 i = 0u64;
    while (i < rc) {
        FactoryRelocation fr = unsafe_position<FactoryRelocation>(ptr_at(input.relocations, i, size_of<FactoryRelocation>()));
        unsafe_position<ObjReloc>(ptr_at(rbuf, i, size_of<ObjReloc>())) =
            ObjReloc(u64(fr.offset), fr.kind, u16(0), 0, u64(fr.section), empty, empty);
        i += 1u64;
    }
    u64 sec_idx = object_store_add_section(ctx.obj, input.name, input.bytes, u64(input.length), input.flags, 0, 1, rbuf, rc, address(), 0u64);
    free_bytes(rbuf);
    unsafe_position<FactoryEmitCtx>(context).code_section = sec_idx;
}

extern "C" void factory_add_define(address context, BindingBytes text, usize section, bool function) on cpu {
    FactoryEmitCtx ctx = unsafe_position<FactoryEmitCtx>(context);
    object_store_add_symbol(ctx.obj, text, u64(section), 0, u32(function), BindingBytes(address(), 0u64));
}

extern "C" void factory_bind(address context, FactoryInfo info, usize section) on cpu {
    FactoryEmitCtx ctx = unsafe_position<FactoryEmitCtx>(context);
    BindingBytes fname = info.names.factory;
    object_store_add_frame(ctx.obj, fname, 1, u64(section), 0, 0, address(), 0u64);
    object_store_set_resource(ctx.obj, info.prefix, info.types, info.programs, ctx.abi, address_of(fname), 1u64);
}

extern "C" void object_build_emit_factory(
    address obj,
    FactoryInfo info,
    BindingBytes image,
    address entries,
    u64 entry_count,
    BindingBytes abi
) on cpu {
    ObjHeaderView hdr = object_store_header(obj);
    FactoryEmitCtx ctx = FactoryEmitCtx(obj, image, entries, entry_count, abi, 18446744073709551615u64);
    emit_module_factory(
        info, usize(hdr.section_count), image.length, entry_count, address_of(ctx),
        FactoryObject(c_function(factory_add_section), c_function(factory_add_define), c_function(factory_bind))
    );
    object_store_set_factory_layout(obj, ctx.code_section);
}
