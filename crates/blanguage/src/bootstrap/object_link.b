module bootstrap.object_link;
import blink.windows.native_rows;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.object_store;
import bootstrap.native_select;
import bootstrap.native_resources;
import bootstrap.combine;
import bootstrap.stack_report;

extern "C" StackFrame stack_obj_frame(address ptr) on cpu {
    ObjFrame f = unsafe_position<ObjFrame>(ptr);
    return StackFrame(StackName(f.name.bytes, f.name.length), StackPosition(f.section, f.start, f.has_coff), f.call_count, f.local);
}

extern "C" StackCall stack_obj_call(address ptr, u64 index) on cpu {
    ObjFrame f = unsafe_position<ObjFrame>(ptr);
    ObjectStore st = unsafe_position<ObjectStore>(f.owner);
    ObjCall c = unsafe_position<ObjCall>(obj_row_ptr(st.calls.data, f.call_start + index, size_of<ObjCall>()));
    StackCallKind ck = c.kind == 0 ? StackCallKind::Reference
        : (c.kind == 1 ? StackCallKind::Tail
        : (c.kind == 2 ? StackCallKind::Indirect : StackCallKind::Unreported));
    return StackCall(StackName(c.reason.bytes, c.reason.length), StackName(address(), 0u64),
        0u64, 0, ck, StackTarget::Section, c.relocation);
}

extern "C" BindingDefinition stack_obj_symbol(address ptr) on cpu {
    ObjSymbol s = unsafe_position<ObjSymbol>(ptr);
    return BindingDefinition(s.name, s.section, u64(s.value), u64(s.function));
}

extern "C" StackSpan stack_obj_section(address ptr) on cpu {
    return unsafe_position<StackSpan>(ptr);
}

extern "C" BindingRelocation stack_obj_relocation(address records, usize index) on cpu {
    return read_obj_relocation(records, u64(index));
}

extern "C" StackReportOutput object_store_stack_report(
    address obj, u64 budget, u32 has_budget, BindingBytes runtime_library
) on cpu {
    ObjectStore st = unsafe_position<ObjectStore>(obj);
    u32 runtime = u32((st.has_archive != 0 && st.has_resource != 0) || st.kind == 1);
    address sec_spans = st.sections.count > 0u64 ? obj_must_alloc_bytes(st.sections.count * size_of<StackSpan>()) : address();
    u64 i = 0u64;
    while (i < st.sections.count) {
        ObjSection s = unsafe_position<ObjSection>(obj_row_ptr(st.sections.data, i, size_of<ObjSection>()));
        address rp = s.reloc_count > 0u64 ? obj_row_ptr(st.relocations.data, s.reloc_start, size_of<ObjReloc>()) : address();
        unsafe_position<StackSpan>(obj_row_ptr(sec_spans, i, size_of<StackSpan>())) = StackSpan(rp, usize(s.reloc_count), size_of<ObjReloc>());
        i += 1u64;
    }
    StackSource src = StackSource(
        StackSpan(st.frames.data, usize(st.frames.count), size_of<ObjFrame>()),
        StackSpan(st.symbols.data, usize(st.symbols.count), size_of<ObjSymbol>()),
        StackSpan(sec_spans, usize(st.sections.count), size_of<StackSpan>())
    );
    StackReport rep = StackReport(
        StackName(st.name.bytes, st.name.length), budget, 0u64, has_budget, 0, runtime, runtime_library
    );
    StackHost host = StackHost(
        c_function(stack_obj_frame), c_function(stack_obj_call), c_function(stack_obj_symbol),
        c_function(stack_obj_section), c_function(stack_obj_relocation)
    );
    StackReportOutput out = report(src, rep, host);
    free_bytes(sec_spans);
    return out;
}

extern "C" StackReportOutput object_store_selected_stack_report(
    CombineSource source, StackReport report_input
) on cpu {
    StackHost host = StackHost(
        c_function(stack_obj_frame), c_function(stack_obj_call), c_function(stack_obj_symbol),
        c_function(stack_obj_section), c_function(stack_obj_relocation)
    );
    return selected_report(source, report_input, host);
}

extern "C" SelectObject object_store_describe_select(
    address obj, u64 source_index, u32 is_borrowed, u32 stack_output
) on cpu {
    ObjectStore st = unsafe_position<ObjectStore>(obj);
    u64 skind = st.kind == 2 ? 0u64 : (st.kind == 0 ? 1u64 : 2u64);
    u64 stack_b = st.kind == 1 ? 0u64 : u64(st.stack_bytes);
    return SelectObject(
        skind, st.name,
        0u64, st.sections.count,
        0u64, st.symbols.count,
        0u64, st.imports.count,
        0u64, st.has_archive != 0 ? st.exports.count : 0u64,
        0u64, (st.has_archive != 0 && st.has_resource != 0) ? st.res_codes.count : 0u64,
        0u64, stack_output != 0 ? st.frames.count : 0u64,
        (st.has_archive != 0 && st.has_resource != 0) ? st.res_prefix : BindingBytes(address(), 0u64),
        u64(st.has_archive != 0),
        u64(st.has_archive != 0 && st.has_resource != 0),
        0u64, 0u64, 0u64, u64(is_borrowed != 0), stack_b,
        0u64, st.relocations.count, source_index
    );
}

extern "C" void object_store_write_select_rows(
    address obj, u64 index, read SelectObject row, read SelectView view, u32 discard_body
) on cpu {
    ObjectStore st = unsafe_position<ObjectStore>(obj);
    u64 rel_idx = row.relocation_start;
    u64 i = 0u64;
    while (i < st.sections.count) {
        ObjSection sec = unsafe_position<ObjSection>(obj_row_ptr(st.sections.data, i, size_of<ObjSection>()));
        address aptr = sec.assoc_count > 0u64 ? obj_row_ptr(st.associated.data, sec.assoc_start, size_of<u64>()) : address();
        address body = (sec.zero_fill != 0 || discard_body != 0) ? address() : sec.body;
        unsafe_position<SelectSection>(obj_row_ptr(view.sections, row.section_start + i, size_of<SelectSection>())) =
            SelectSection(index, u64(sec.flags), aptr, sec.assoc_count, rel_idx, sec.reloc_count, 0u64, 0u64,
                sec.name, body, sec.length, u64(sec.zero_fill));
        u64 ri = 0u64;
        while (ri < sec.reloc_count) {
            ObjReloc r = unsafe_position<ObjReloc>(obj_row_ptr(st.relocations.data, sec.reloc_start + ri, size_of<ObjReloc>()));
            unsafe_position<SelectRelocation>(obj_row_ptr(view.relocations, rel_idx, size_of<SelectRelocation>())) =
                SelectRelocation(u64(r.target_kind), r.section, r.name, r.dll, 0u64, r.offset, u64(r.kind), u64(r.value));
            rel_idx += 1u64;
            ri += 1u64;
        }
        i += 1u64;
    }
    i = 0u64;
    while (i < st.symbols.count) {
        ObjSymbol sym = unsafe_position<ObjSymbol>(obj_row_ptr(st.symbols.data, i, size_of<ObjSymbol>()));
        unsafe_position<SelectSymbol>(obj_row_ptr(view.symbols, row.symbol_start + i, size_of<SelectSymbol>())) =
            SelectSymbol(sym.name, sym.contract, index, sym.section, 0u64, u64(sym.value), u64(sym.function));
        i += 1u64;
    }
    i = 0u64;
    while (i < st.imports.count) {
        ObjImport imp = unsafe_position<ObjImport>(obj_row_ptr(st.imports.data, i, size_of<ObjImport>()));
        unsafe_position<SelectImport>(obj_row_ptr(view.imports, row.import_start + i, size_of<SelectImport>())) =
            SelectImport(imp.name, imp.contract);
        i += 1u64;
    }
    if (st.has_archive != 0) {
        u64 keep = u64(row.kind != 0u64);
        i = 0u64;
        while (i < st.exports.count) {
            BindingBytes ex = unsafe_position<BindingBytes>(obj_row_ptr(st.exports.data, i, size_of<BindingBytes>()));
            unsafe_position<SelectExport>(obj_row_ptr(view.exports, row.export_start + i, size_of<SelectExport>())) =
                SelectExport(ex, keep);
            i += 1u64;
        }
        if (st.has_resource != 0) {
            i = 0u64;
            while (i < st.res_codes.count) {
                BindingBytes rc = unsafe_position<BindingBytes>(obj_row_ptr(st.res_codes.data, i, size_of<BindingBytes>()));
                unsafe_position<BindingBytes>(obj_row_ptr(view.code, row.code_start + i, size_of<BindingBytes>())) = rc;
                i += 1u64;
            }
        }
    }
    i = 0u64;
    while (i < row.frame_count) {
        address fptr = obj_row_ptr(st.frames.data, i, size_of<ObjFrame>());
        ObjFrame f = unsafe_position<ObjFrame>(fptr);
        unsafe_position<SelectFrame>(obj_row_ptr(view.frames, row.frame_start + i, size_of<SelectFrame>())) =
            SelectFrame(f.section, u64(f.has_coff != 0), 0u64, 0u64, u64(f.start), fptr);
        i += 1u64;
    }
}

void add_import_if_absent(address obj, BindingBytes name) on cpu {
    ObjectStore st = unsafe_position<ObjectStore>(obj);
    u64 i = 0u64;
    while (i < st.imports.count) {
        ObjImport imp = unsafe_position<ObjImport>(obj_row_ptr(st.imports.data, i, size_of<ObjImport>()));
        if (bytes_compare(imp.name, name) == i32(0)) { return; }
        i += 1u64;
    }
    object_store_add_import(obj, name, BindingBytes(address(), 0u64));
}

ResourceObjectOut build_resource_object(
    address modules, u64 module_count, ResourceRoot root
) on cpu {
    GeneratedResourceObject gen = generate_object(modules, module_count, root);
    if (gen.issue.error != 0u64) {
        ResourceIssue iss = gen.issue;
        release_generated_object(gen.storage);
        return ResourceObjectOut(address(), iss);
    }
    if (gen.section_count == 0u64) {
        release_generated_object(gen.storage);
        return ResourceObjectOut(address(), ResourceIssue(0u64, BindingBytes(address(), 0u64)));
    }
    address obj = object_store_create();
    array<u8,17> rname = array<u8,17>(
        u8(64), u8(98), u8(108), u8(105), u8(110), u8(107), u8(46), u8(114),
        u8(101), u8(115), u8(111), u8(117), u8(114), u8(99), u8(101), u8(115), u8(64)
    );
    BindingBytes empty = BindingBytes(address(), 0u64);
    object_store_set_identity(obj, 2, BindingBytes(address_of(rname[0]), 17u64), 0, empty, empty, empty, empty, address(), 0u64);

    u64 sc = gen.section_count;
    address rcounts = obj_must_alloc_zeroed(sc * size_of<u64>());
    u64 i = 0u64;
    while (i < gen.relocation_count) {
        GeneratedResourceRelocation gr = unsafe_position<GeneratedResourceRelocation>(obj_row_ptr(gen.relocations, i, size_of<GeneratedResourceRelocation>()));
        unsafe_position<u64>(obj_row_ptr(rcounts, gr.section, size_of<u64>())) += 1u64;
        i += 1u64;
    }
    Rows srows = unsafe_position<ObjectStore>(obj).sections;
    obj_ensure_rows(srows, sc, size_of<ObjSection>());
    srows.count = sc;
    unsafe_position<ObjectStore>(obj).sections = srows;

    address rcurs = obj_must_alloc_zeroed(sc * size_of<u64>());
    u64 roff = 0u64;
    i = 0u64;
    while (i < sc) {
        GeneratedResourceSection gs = unsafe_position<GeneratedResourceSection>(obj_row_ptr(gen.sections, i, size_of<GeneratedResourceSection>()));
        u64 rc = unsafe_position<u64>(obj_row_ptr(rcounts, i, size_of<u64>()));
        unsafe_position<u64>(obj_row_ptr(rcurs, i, size_of<u64>())) = roff;
        BindingBytes copied_body = object_store_copy(obj, BindingBytes(gs.bytes, gs.byte_length));
        unsafe_position<ObjSection>(obj_row_ptr(srows.data, i, size_of<ObjSection>())) = ObjSection(
            object_store_copy(obj, gs.name), copied_body.bytes, copied_body.length, u32(gs.flags), 0, roff, rc, 0u64, 0u64
        );
        roff += rc;
        i += 1u64;
    }
    free_bytes(rcounts);
    if (roff > 0u64) {
        Rows rrows = unsafe_position<ObjectStore>(obj).relocations;
        obj_ensure_rows(rrows, roff, size_of<ObjReloc>());
        rrows.count = roff;
        unsafe_position<ObjectStore>(obj).relocations = rrows;
        i = 0u64;
        while (i < gen.relocation_count) {
            GeneratedResourceRelocation gr = unsafe_position<GeneratedResourceRelocation>(obj_row_ptr(gen.relocations, i, size_of<GeneratedResourceRelocation>()));
            address cp = obj_row_ptr(rcurs, gr.section, size_of<u64>());
            u64 at = unsafe_position<u64>(cp);
            unsafe_position<u64>(cp) = at + 1u64;
            u16 tk = gr.library.length == 0u64 ? u16(1) : u16(2);
            if (tk == u16(1)) { add_import_if_absent(obj, gr.name); }
            unsafe_position<ObjReloc>(obj_row_ptr(rrows.data, at, size_of<ObjReloc>())) = ObjReloc(
                gr.offset, u16(gr.kind), tk, 0, 0u64,
                object_store_copy(obj, gr.name),
                tk == u16(2) ? object_store_copy(obj, gr.library) : empty
            );
            i += 1u64;
        }
    }
    free_bytes(rcurs);

    i = 0u64;
    while (i < gen.definition_count) {
        GeneratedResourceDefinition gd = unsafe_position<GeneratedResourceDefinition>(obj_row_ptr(gen.definitions, i, size_of<GeneratedResourceDefinition>()));
        object_store_add_symbol(obj, gd.name, gd.section, gd.value, gd.function, empty);
        i += 1u64;
    }

    release_generated_object(gen.storage);
    return ResourceObjectOut(obj, ResourceIssue(0u64, empty));
}

extern "C" ResourceObjectOut object_store_bind_active_resources(
    address handles, u64 handle_count, read SelectView view, SelectResource request,
    BindingBytes abi, BindingBytes runtime_library
) on cpu {
    address modules = handle_count > 0u64 ? obj_must_alloc_bytes(handle_count * size_of<ResourceModule>()) : address();
    u64 module_count = 0u64;
    u64 i = 0u64;
    while (i < handle_count) {
        SelectObject obj_row = unsafe_position<SelectObject>(obj_row_ptr(view.objects, i, size_of<SelectObject>()));
        if (obj_row.active_archive != 0u64) {
            address handle = unsafe_position<address>(obj_row_ptr(handles, i, size_of<address>()));
            ResourceRow row = object_store_resource_row(handle);
            if (row.present != 0u64) {
                unsafe_position<ResourceModule>(obj_row_ptr(modules, module_count, size_of<ResourceModule>())) = row.module;
                module_count += 1u64;
            }
        }
        i += 1u64;
    }
    ResourceRoot root = ResourceRoot(
        request.locals, usize(request.local_count),
        request.runtime, usize(request.runtime_count),
        abi, runtime_library, request.types, request.programs
    );
    ResourceObjectOut out = build_resource_object(modules, module_count, root);
    free_bytes(modules);
    return out;
}
