module bootstrap.coff_observation;
import bootstrap.artifact_encoding;
import bootstrap.abi_observation_read;

enum CoffMaterialStatus:u32 {
    Ready=0; Unsupported=1; Truncated=2; Extra=3; Count=4; Identity=5;
    MissingLayout=6; MissingMain=7; AmbiguousMain=8; Tail=9; Coverage=10; Source=11;
};
enum CoffLayoutKind:u32 { Function=0; Startup=1; Print=2; ImportThunk=3; ResourceFactory=4; Missing=5; };
struct CoffObservationLayout { EncodedBytes tails; CoffLayoutKind kind; };
struct CoffObservationWriter {
    address context;
    cfn<CoffObservationLayout,address,u64> layout;
    cfn<void,address,u64> encode;
    ArtifactSink output;
};
enum CoffPdataStatus:u32 { Ready=0; Incomplete=1; Multiple=2; Target=3; Outside=4; Reversed=5; Name=6; };
enum CoffQueryKind:u32 { CodeSections=0; Section=1; Function=2; };
enum CoffReportStatus:u32 {
    Ready=0; Outside=1; Missing=2; Ambiguous=3; Undefined=4; Typed=5; Layout=6;
    Physical=7; Primary=8; Memory=9; Pdata=10; Utf8=11;
};
struct CoffQueryTarget { EncodedBytes name; u64 number; CoffQueryKind kind; };
struct CoffQueryRange { u64 start; u64 end; u32 source; };
struct CoffQuerySource {
    EncodedBytes artifact;
    EncodedBytes material;
    address context;
    cfn<bool,address,u64,u64,EncodedBytes,ArtifactSink> decode;
};
struct CoffReportResult {
    SavedSourceError source;
    CoffReportStatus status;
    CoffMaterialStatus layout;
    u32 format;
    CoffPdataStatus pdata;
};

extern "C" CoffReportResult write_coff_observations(address plan,CoffObservationWriter writer) on cpu
    requires nonzero(writer.layout) requires nonzero(writer.encode) requires nonzero(writer.output.append);
extern "C" CoffReportResult write_coff_report(CoffQuerySource source,CoffQueryRange range,CoffQueryTarget target,
    ArtifactSink sink) on cpu requires nonzero(sink.append) requires nonzero(source.decode);
