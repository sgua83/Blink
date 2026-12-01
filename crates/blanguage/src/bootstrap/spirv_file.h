module bootstrap.spirv_file;
import bootstrap.ast_storage;
import bootstrap.spirv_observation;

struct FileOutcome {
    ReadOutcome decoded;
    StorageError read_error;
    u32 open_status;
    bool partial_word;
};
extern "C" FileOutcome read_path(address path,usize units,Host host) on cpu requires nonzero(host.append);
