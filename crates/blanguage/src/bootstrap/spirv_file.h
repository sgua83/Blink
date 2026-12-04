module bootstrap.spirv_file;
import bootstrap.ast_storage;
import bootstrap.spirv_reports;

enum FileResult : u32 { Report = 0; OpenError = 1; ReadError = 2; };
struct FileOutcome {
    SpirvByteEncoding report;
    StorageError read_error;
    u32 open_status;
    FileResult result;
};
extern "C" FileOutcome read_path(address path,usize units) on cpu;
