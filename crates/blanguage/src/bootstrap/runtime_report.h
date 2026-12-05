module bootstrap.runtime_report;

struct ReportPart { address data; usize bytes; };

// The linker lends the UTF-8 system link inputs for this call only.
extern "C" void visit_runtime_libraries(ReportPart report,address context,cfn<void,address,ReportPart> library) on cpu
    requires nonzero(library);
