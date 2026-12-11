module bootstrap.object_link;
import bootstrap.bindings;
import bootstrap.combine;
import bootstrap.stack_report;

extern "C" StackReportOutput object_store_stack_report(
    address obj, u64 budget, u32 has_budget, BindingBytes runtime_library
) on cpu;

extern "C" StackReportOutput object_store_selected_stack_report(
    CombineSource source, StackReport report_input
) on cpu;
