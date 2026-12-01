module bootstrap.x64_file;
import bootstrap.cli;
import bootstrap.artifact_encoding;

enum X64FileStatus:u32 { Ready=0; Argument=1; System=2; DecodeFailed=3; };
struct X64FileOutcome { u64 argument; CompileError error; X64FileStatus status; u32 native; };
struct X64FileHost {
    address context;
    cfn<u32,address,EncodedBytes,u64,ArtifactSink> decode;
    cfn<void,address,EncodedBytes> report;
};

// Path and arguments are borrowed through this call. The file and report
// remain owned by their B producers until their synchronous consumers finish.
extern "C" X64FileOutcome run_x64_file(address path,u64 units,address arguments,u64 count,X64FileHost host) on cpu
    requires nonzero(host.decode) requires nonzero(host.report);
