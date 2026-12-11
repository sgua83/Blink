module bootstrap.object_link;
import blink.windows.native_rows;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.object_store;
import bootstrap.combine;
import bootstrap.host_file;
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
    address product, StackReport report_input
) on cpu {
    u32 failed = 0;
    LinkProjection projection = project_selection_handle(product, failed);
    if (failed != 0) {
        return StackReportOutput(
            HostBytes(address(), 0u64, HostReadError(0, 0)),
            CombineIssue(7u64, CombineName(address(), 0u64))
        );
    }
    StackHost host = StackHost(
        c_function(stack_obj_frame), c_function(stack_obj_call), c_function(stack_obj_symbol),
        c_function(stack_obj_section), c_function(stack_obj_relocation)
    );
    StackReportOutput out = selected_report(projection.source, report_input, host);
    release(projection.storage);
    return out;
}
