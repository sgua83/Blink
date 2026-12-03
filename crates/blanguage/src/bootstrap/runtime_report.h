module bootstrap.runtime_report;
import bootstrap.ast_storage;

struct ReportPart { address data; usize bytes; };

enum RuntimeArchiveStatus:u32 { Ready=0; InvalidJson=1; Filenames=2; Multiple=3; Missing=4; };
struct RuntimeArchiveReport { SourceBytes archive; RuntimeArchiveStatus status; };

// Reports and manifest text borrow validated UTF-8. The archive transfers its decoded buffer.
extern "C" RuntimeArchiveReport runtime_cargo_archive(ReportPart stdout) on cpu;
extern "C" ReportPart runtime_native_libraries(ReportPart stderr) on cpu;
extern "C" void collect_runtime_libraries(ReportPart first, ReportPart list, address context,
    cfn<void,address,ReportPart> emit, address identity) on cpu requires nonzero(emit);
