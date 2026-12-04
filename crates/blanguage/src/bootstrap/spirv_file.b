module bootstrap.spirv_file;
import bootstrap.ast_storage;
import bootstrap.host_file;
import bootstrap.spirv_reports;

extern "C" FileOutcome read_path(address path,usize units) on cpu {
    HostFileRead input = read_host_file(path,units);
    SourceBytes bytes = input.bytes;
    let result = input.open_status != 0 ? FileResult::OpenError
        : (bytes.error.kind != 0 ? FileResult::ReadError : FileResult::Report);
    SpirvByteEncoding report = SpirvByteEncoding(Encoding(address(),0u64,0u64,EncodeStatus::FormatError),ByteResult::Standard);
    if (result == FileResult::Report) {
        report = encode_spirv_bytes(bytes.data,bytes.length);
    }
    if (bytes.data != address()) { release_source(bytes.data); }
    return FileOutcome(report,bytes.error,input.open_status,result);
}
