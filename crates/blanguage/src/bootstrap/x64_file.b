module bootstrap.x64_file;
import bootstrap.cli;
import bootstrap.artifact_encoding;
import bootstrap.ast_storage;
import bootstrap.host_sdk;
import blink.windows.path_core;

const u32 NO_MEMORY = 8;
const u32 FILE_TOO_LARGE = 223;
const u32 SOURCE_READ_ERROR = 4;

X64FileOutcome argument_error(CompileError error,u64 index) on cpu {
    return X64FileOutcome(index,error,X64FileStatus::Argument,0);
}

X64FileOutcome system_error(u32 status) on cpu {
    return X64FileOutcome(0u64,CompileError::None,X64FileStatus::System,status);
}

X64FileOutcome observe_bytes(NativePath path,X64CommandLine options,EncodedBytes bytes,X64FileHost host) on cpu
    requires nonzero(host.decode) requires nonzero(host.report) {
    X64Range range = resolve_x64_range(options,bytes.length);
    if (range.error != CompileError::None) { return argument_error(range.error,options.error_index); }
    address first = unsafe_address(address_bits(bytes.data) + options.offset);
    EncodedBytes selected = EncodedBytes(first,range.end - options.offset);
    X64Report encoded = encode_x64_report(path.name,path.units,options.ip,options.offset,range.start_ip,
        selected,host.context,host.decode);
    if (encoded.status == X64Encoding::DecodeFailed) {
        return X64FileOutcome(0u64,CompileError::None,X64FileStatus::DecodeFailed,0);
    }
    if (encoded.status == X64Encoding::NoMemory) { return system_error(NO_MEMORY); }
    host.report(host.context,encoded.bytes);
    release_artifact_bytes(encoded.bytes.data);
    return X64FileOutcome(0u64,CompileError::None,X64FileStatus::Ready,0);
}

X64FileOutcome observe_path(NativePath path,address arguments,u64 count,X64FileHost host) on cpu
    requires nonzero(host.decode) requires nonzero(host.report) {
    X64CommandLine options = parse_x64_arguments(arguments,count);
    if (options.error != CompileError::None) { return argument_error(options.error,options.error_index); }
    HostFileRead input = read_host_file(path.name,path.units);
    if (input.open_status != 0) { return system_error(input.open_status); }
    SourceBytes bytes = input.bytes;
    X64FileOutcome outcome;
    if (bytes.error.kind == 0) {
        outcome = observe_bytes(path,options,EncodedBytes(bytes.data,bytes.length),host);
    } else {
        u32 status = bytes.error.kind == SOURCE_READ_ERROR ? bytes.error.native_code :
            (bytes.error.kind == 1 ? FILE_TOO_LARGE : NO_MEMORY);
        outcome = system_error(status);
    }
    if (bytes.data != address()) { release_source(bytes.data); }
    return outcome;
}

extern "C" X64FileOutcome run_x64_file(address path,u64 units,address arguments,u64 count,X64FileHost host) on cpu
    requires nonzero(host.decode) requires nonzero(host.report) {
    array<u16,512> scratch;
    NativePath canonical = canonicalize_path(path,units,address_of(scratch[0]),512);
    if (canonical.status != 0) { return system_error(canonical.status); }
    X64FileOutcome outcome = observe_path(canonical,arguments,count,host);
    release_native_path(canonical);
    return outcome;
}
