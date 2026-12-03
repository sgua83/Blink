module bootstrap.spirv_file;
import bootstrap.ast_storage;
import bootstrap.host_file;
import bootstrap.spirv_reports;

extern "C" FileOutcome read_path(address path,usize units) on cpu {
    HostFileRead input = read_host_file(path,units);
    SourceBytes bytes = input.bytes;
    SpirvByteEncoding outcome = SpirvByteEncoding(Encoding(address(),0u64,0u64,EncodeStatus::FormatError),false);
    if (input.open_status == 0 && bytes.error.kind == 0) {
        outcome = encode_spirv_bytes(bytes.data,bytes.length);
    }
    if (bytes.data != address()) { release_source(bytes.data); }
    return FileOutcome(outcome.report,bytes.error,input.open_status,outcome.partial_word);
}
