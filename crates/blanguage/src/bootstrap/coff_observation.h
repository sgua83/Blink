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
    cfn<CoffObservationLayout,address,u64,address,address,address> layout;
    cfn<void,address,address> encode_sources;
    ArtifactSink output;
};
enum CoffPdataStatus:u32 { Ready=0; Incomplete=1; Multiple=2; Target=3; Outside=4; Reversed=5; Name=6; };
enum CoffQueryKind:u32 { CodeSections=0; Section=1; Function=2; };
enum CoffReportStatus:u32 {
    Ready=0; Outside=1; Missing=2; Ambiguous=3; Undefined=4; Typed=5; Layout=6;
    Physical=7; Primary=8; Memory=9; Pdata=10; Utf8=11; ReversedRange=12;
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

enum CoffReportIssue:u32 { Ready=0; Message=1; Physical=2; Instruction=3; Source=4; Utf8=5; };
struct CoffReportError { SavedSourceError source; u32 format; CoffReportIssue issue; };

extern "C" CoffReportError write_coff_observations(address plan,CoffObservationWriter writer,
    cfn<EncodedBytes,address,u64,address> reference,ArtifactSink diagnostic) on cpu
    requires nonzero(writer.layout) requires nonzero(reference) requires nonzero(writer.encode_sources)
    requires nonzero(writer.output.append) requires nonzero(diagnostic.append);
extern "C" CoffReportError write_coff_report(CoffQuerySource source,CoffQueryRange range,CoffQueryTarget target,
    ArtifactSink sink,ArtifactSink diagnostic) on cpu
    requires nonzero(sink.append) requires nonzero(source.decode) requires nonzero(diagnostic.append);
