module bootstrap.object_link;
import bootstrap.bindings;
import bootstrap.native_select;
import bootstrap.native_resources;
import bootstrap.combine;
import bootstrap.stack_report;

struct ResourceObjectOut {
    address object;
    ResourceIssue issue;
};

extern "C" StackReportOutput object_store_stack_report(
    address obj, u64 budget, u32 has_budget, BindingBytes runtime_library
) on cpu;

extern "C" StackReportOutput object_store_selected_stack_report(
    CombineSource source, StackReport report_input
) on cpu;

extern "C" SelectObject object_store_describe_select(
    address obj, u64 source_index, u32 is_borrowed, u32 stack_output
) on cpu;

extern "C" void object_store_write_select_rows(
    address obj, u64 index, read SelectObject row, read SelectView view, u32 discard_body
) on cpu;

extern "C" ResourceObjectOut object_store_bind_active_resources(
    address handles, u64 handle_count, read SelectView view, SelectResource request,
    BindingBytes abi, BindingBytes runtime_library
) on cpu;
