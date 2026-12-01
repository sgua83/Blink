module bootstrap.spirv_file;
import bootstrap.ast_storage;
import bootstrap.host_sdk;
import bootstrap.spirv_observation;

extern "C" FileOutcome read_path(address path,usize units,Host host) on cpu requires nonzero(host.append) {
    HostFileRead input = read_host_file(path,units);
    SourceBytes bytes = input.bytes;
    BytesOutcome outcome = BytesOutcome(ReadOutcome(0u64,false),false);
    if (input.open_status == 0 && bytes.error.kind == 0) {
        outcome = read_bytes(bytes.data,bytes.length,host);
    }
    if (bytes.data != address()) { release_source(bytes.data); }
    return FileOutcome(outcome.decoded,bytes.error,input.open_status,outcome.partial_word);
}
