module bootstrap.native_code_bridge;
import blink.windows.native_rows;
import codec.native_code_store;
import codec.module_code_store;
import bootstrap.object_store;
import bootstrap.object_emit;

struct NativeCodeOwner {
    address handle;
};

struct ModSecRef {
    address handle;
    u64 index;
};

struct ModReportState {
    address handle;
    address sec_refs;
    u64 sym_cursor;
    address decode_ctx;
    cfn<u32, address, address, u64, u64, u64, u64, ArtifactSink> decode_cb;
};

address ptr_add(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

address alloc_array(u64 count, u64 stride) on cpu requires nonzero(stride) {
    if (count == 0u64) { return address(); }
    if (count > 0xffffffffffffffffu64 / stride) { abort_memory(); }
    address mem = alloc_bytes(count * stride);
    if (address_bits(mem) == 0u64) { abort_memory(); }
    return mem;
}

void fill_entry_relocs(address code, u64 count, address out_relocs, u64 start) on cpu {
    u64 i = 0u64;
    while (i < count) {
        NcRelocView r = native_code_reloc(code, i);
        NativeTargetKind k = r.kind == 0 ? NativeTargetKind::Print
            : (r.kind == 1 ? NativeTargetKind::External : NativeTargetKind::Function);
        unsafe_position<EmittedInputRelocation>(ptr_add(out_relocs, (start + i) * size_of<EmittedInputRelocation>())) = EmittedInputRelocation(
            r.offset, k, r.scalar,
            BindingBytes(r.first.data, r.first.length),
            BindingBytes(r.second.data, r.second.length)
        );
        i += 1u64;
    }
}

void fill_entry_calls(address code, u64 count, address out_calls, u64 start) on cpu {
    u64 i = 0u64;
    while (i < count) {
        NcCallView c = native_code_call(code, i);
        unsafe_position<EmittedInputCall>(ptr_add(out_calls, (start + i) * size_of<EmittedInputCall>())) = EmittedInputCall(
            c.offset, c.direct, 0
        );
        i += 1u64;
    }
}

void count_native_totals(address entries, u64 entry_count, inout u64 total_relocs, inout u64 total_calls) on cpu {
    total_relocs = 0u64;
    total_calls = 0u64;
    u64 i = 0u64;
    while (i < entry_count) {
        NativeCodeEntry e = unsafe_position<NativeCodeEntry>(ptr_add(entries, i * size_of<NativeCodeEntry>()));
        NcSummary s = native_code_summary(e.code);
        total_relocs += s.reloc_count;
        total_calls += s.call_count;
        i += 1u64;
    }
}

void fill_native_inputs(
    address entries,
    u64 entry_count,
    u32 application,
    address funcs,
    address code_lens,
    address unwind_ptrs,
    address unwind_lens,
    address relocs,
    address calls
) on cpu {
    u64 rel_cursor = 0u64;
    u64 call_cursor = 0u64;
    u64 i = 0u64;
    while (i < entry_count) {
        NativeCodeEntry e = unsafe_position<NativeCodeEntry>(ptr_add(entries, i * size_of<NativeCodeEntry>()));
        NcSummary s = native_code_summary(e.code);
        fill_entry_relocs(e.code, s.reloc_count, relocs, rel_cursor);
        fill_entry_calls(e.code, s.call_count, calls, call_cursor);
        unsafe_position<u64>(ptr_add(code_lens, i * 8u64)) = s.bytes.length;
        unsafe_position<address>(ptr_add(unwind_ptrs, i * 8u64)) = s.unwind.data;
        unsafe_position<u64>(ptr_add(unwind_lens, i * 8u64)) = s.unwind.length;
        u32 is_entry = (application != 0 && i == 0u64) ? 1 : 0;
        unsafe_position<EmittedFunctionInput>(ptr_add(funcs, i * size_of<EmittedFunctionInput>())) = EmittedFunctionInput(
            e.name, s.bytes.data, s.function_end, s.stack_bytes, is_entry,
            rel_cursor, s.reloc_count, call_cursor, s.call_count
        );
        rel_cursor += s.reloc_count;
        call_cursor += s.call_count;
        i += 1u64;
    }
}

extern "C" EmittedObjectBuild object_build_from_native_codes(
    NativeBuildRequest req,
    ObjectBuildIdentity identity
) on cpu {
    u64 total_relocs = 0u64;
    u64 total_calls = 0u64;
    count_native_totals(req.entries, req.entry_count, total_relocs, total_calls);

    address funcs = alloc_array(req.entry_count, size_of<EmittedFunctionInput>());
    address code_lens = alloc_array(req.entry_count, 8u64);
    address unwind_ptrs = alloc_array(req.entry_count, 8u64);
    address unwind_lens = alloc_array(req.entry_count, 8u64);
    address relocs = alloc_array(total_relocs, size_of<EmittedInputRelocation>());
    address calls = alloc_array(total_calls, size_of<EmittedInputCall>());

    fill_native_inputs(
        req.entries, req.entry_count, req.application,
        funcs, code_lens, unwind_ptrs, unwind_lens, relocs, calls
    );

    EmitObjectInput emit_input = EmitObjectInput(
        funcs, req.entry_count, req.factory_count, req.application, 0,
        relocs, calls, req.import_names, req.import_count, req.prefix, req.runtime
    );
    ObjectBuildExtra extra = ObjectBuildExtra(
        code_lens, unwind_ptrs, unwind_lens,
        req.export_names, req.export_contracts, req.export_count,
        req.import_contracts, req.add_defined_symbols, 0
    );
    EmittedObjectBuild built = object_build_emitted(emit_input, identity, extra);
    if (built.status == EmitObjectStatus::Ready && built.section_count > 0u64) {
        address obj_layouts = alloc_array(built.section_count, size_of<ObjSectionLayout>());
        u64 li = 0u64;
        while (li < built.section_count) {
            EmittedLayoutInfo info = unsafe_position<EmittedLayoutInfo>(
                ptr_add(built.section_layouts, li * size_of<EmittedLayoutInfo>())
            );
            u32 lkind = info.kind;
            address lcode = address();
            if (lkind == 1) {
                NativeCodeEntry entry = unsafe_position<NativeCodeEntry>(
                    ptr_add(req.entries, info.source_index * size_of<NativeCodeEntry>())
                );
                lcode = native_code_take_layout(entry.code);
                if (lcode == address()) { lkind = 0; }
            } else if (lkind > 4) {
                lkind = 0;
            }
            unsafe_position<ObjSectionLayout>(ptr_add(obj_layouts, li * size_of<ObjSectionLayout>())) =
                ObjSectionLayout(lkind, info.scalar, lcode);
            li += 1u64;
        }
        object_store_set_layouts(built.object, obj_layouts, built.section_count);
        free_bytes(obj_layouts);
    }

    free_bytes(calls);
    free_bytes(relocs);
    free_bytes(unwind_lens);
    free_bytes(unwind_ptrs);
    free_bytes(code_lens);
    free_bytes(funcs);
    return built;
}

extern "C" ImageSection mod_report_section(address context, usize index) on cpu {
    address handle = unsafe_position<ModReportState>(context).handle;
    address refs = unsafe_position<ModReportState>(context).sec_refs;
    ModSectionView s = module_code_section_view(handle, index);
    address ref_ptr = ptr_add(refs, index * size_of<ModSecRef>());
    unsafe_position<ModSecRef>(ref_ptr) = ModSecRef(handle, index);
    return ImageSection(
        EncodedBytes(s.name.data, s.name.length),
        EncodedBytes(s.bytes.data, s.bytes.length),
        ref_ptr, s.flags, s.reloc_count
    );
}

extern "C" ImageRelocation mod_report_relocation(address sec_ref, usize index) on cpu {
    ModSecRef r = unsafe_position<ModSecRef>(sec_ref);
    ModRelocView v = module_code_reloc_view(r.handle, r.index, index);
    return ImageRelocation(
        v.offset, v.section, v.value, v.kind, v.is_import,
        EncodedBytes(v.library.data, v.library.length),
        EncodedBytes(v.symbol.data, v.symbol.length)
    );
}

extern "C" ImageSymbol mod_report_symbol(address context) on cpu {
    address handle = unsafe_position<ModReportState>(context).handle;
    u64 cur = unsafe_position<ModReportState>(context).sym_cursor;
    ModSymbolView s = module_code_symbol_at(handle, cur);
    if (s.present != 0) {
        unsafe_position<ModReportState>(context).sym_cursor = cur + 1u64;
    }
    return ImageSymbol(EncodedBytes(s.name.data, s.name.length), s.section, s.value, s.present);
}

extern "C" u32 mod_report_decode(address context, usize index, usize start, usize end, ArtifactSink sink) on cpu {
    address handle = unsafe_position<ModReportState>(context).handle;
    ModSectionView s = module_code_section_view(handle, index);
    address dctx = unsafe_position<ModReportState>(context).decode_ctx;
    cfn<u32, address, address, u64, u64, u64, u64, ArtifactSink> cb = unsafe_position<ModReportState>(context).decode_cb;
    if (cb == cfn<u32, address, address, u64, u64, u64, u64, ArtifactSink>()) { return 0; }
    return cb(dctx, s.bytes.data, s.bytes.length, index, start, end, sink);
}

extern "C" ModuleImageResult module_code_write_report(
    address handle,
    ArtifactSink sink,
    address decode_ctx,
    cfn<u32, address, address, u64, u64, u64, u64, ArtifactSink> decode_cb
) on cpu requires nonzero(sink.append) requires nonzero(decode_cb) {
    u64 sec_count = module_code_section_count(handle);
    address refs = alloc_array(sec_count, size_of<ModSecRef>());
    address state_mem = alloc_zeroed(size_of<ModReportState>());
    if (address_bits(state_mem) == 0u64) {
        free_bytes(refs);
        abort_memory();
    }
    unsafe_position<ModReportState>(state_mem) = ModReportState(handle, refs, 0u64, decode_ctx, decode_cb);
    ModuleImageHost host = ModuleImageHost(
        state_mem,
        c_function(mod_report_section),
        c_function(mod_report_relocation),
        c_function(mod_report_symbol),
        c_function(mod_report_decode)
    );
    ModuleImageResult res = write_module_image_report(sec_count, sink, host);
    free_bytes(state_mem);
    free_bytes(refs);
    return res;
}

void fill_owner_calls(address handle, u64 count, address out) on cpu {
    u64 i = 0u64;
    while (i < count) {
        NcCallView c = native_code_call(handle, i);
        unsafe_position<NativeOffset>(ptr_add(out, i * size_of<NativeOffset>())) = NativeOffset(c.offset, c.direct);
        i += 1u64;
    }
}

void fill_owner_relocs(address handle, u64 count, address out) on cpu {
    u64 i = 0u64;
    while (i < count) {
        NcRelocView r = native_code_reloc(handle, i);
        RelocationKind k = r.kind == 0 ? RelocationKind::Print
            : (r.kind == 1 ? RelocationKind::External : RelocationKind::Function);
        unsafe_position<RelocationRow>(ptr_add(out, i * size_of<RelocationRow>())) = RelocationRow(
            EncodedBytes(r.first.data, r.first.length),
            EncodedBytes(r.second.data, r.second.length),
            r.offset, k, r.scalar
        );
        i += 1u64;
    }
}

void fill_owner_refs(address handle, u64 count, address out) on cpu {
    u64 i = 0u64;
    while (i < count) {
        NcRefView r = native_code_ref(handle, i);
        unsafe_position<NativeTailReference>(ptr_add(out, i * size_of<NativeTailReference>())) = NativeTailReference(
            r.target, EncodedBytes(r.fields.data, r.fields.length)
        );
        i += 1u64;
    }
}

extern "C" EncodedBytes native_code_owner_bytes(address owner) on cpu {
    address handle = unsafe_position<NativeCodeOwner>(owner).handle;
    NcSummary s = native_code_summary(handle);
    return EncodedBytes(s.bytes.data, s.bytes.length);
}

extern "C" NativeEncoding write_native_code_owner(address owner, NativeCodeSource source, u64 ip, ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(source.decode) requires nonzero(source.origin) {
    address handle = unsafe_position<NativeCodeOwner>(owner).handle;
    NcSummary s = native_code_summary(handle);
    address calls = alloc_array(s.call_count, size_of<NativeOffset>());
    address relocs = alloc_array(s.reloc_count, size_of<RelocationRow>());
    address refs = alloc_array(s.ref_count, size_of<NativeTailReference>());
    fill_owner_calls(handle, s.call_count, calls);
    fill_owner_relocs(handle, s.reloc_count, relocs);
    fill_owner_refs(handle, s.ref_count, refs);
    NativeCodeView view = NativeCodeView(
        EncodedBytes(s.bytes.data, s.bytes.length),
        EncodedBytes(s.unwind.data, s.unwind.length),
        EncodedBytes(s.tails.data, s.tails.length),
        EncodedBytes(calls, s.call_count),
        EncodedBytes(relocs, s.reloc_count),
        EncodedBytes(refs, s.ref_count),
        s.function_end,
        u64(s.stack_bytes),
        s.has_refs,
        s.has_tails,
        owner
    );
    NativeEncoding result = write_native_code(view, source, ip, sink);
    free_bytes(refs);
    free_bytes(relocs);
    free_bytes(calls);
    return result;
}

extern "C" void write_native_source_owner(
    address owner, ImageRange range, ArtifactSink sink,
    cfn<void, address, ArtifactSink, ImageRange, ImageOriginKind> origin
) on cpu requires nonzero(sink.append) requires nonzero(origin) {
    address handle = unsafe_position<NativeCodeOwner>(owner).handle;
    NcSummary s = native_code_summary(handle);
    ImageRegionView view = ImageRegionView(
        s.bytes.length, s.function_end,
        EncodedBytes(s.tails.data, s.tails.length),
        s.has_tails
    );
    write_native_source_report(view, range, sink, owner, origin);
}

extern "C" RelocationText encode_owner_relocations(address owner) on cpu {
    address handle = unsafe_position<NativeCodeOwner>(owner).handle;
    NcSummary s = native_code_summary(handle);
    address relocs = alloc_array(s.reloc_count, size_of<RelocationRow>());
    fill_owner_relocs(handle, s.reloc_count, relocs);
    RelocationText text = encode_relocations(EncodedBytes(relocs, s.reloc_count));
    free_bytes(relocs);
    return text;
}
