module bootstrap.coff_observation;
import bootstrap.artifact_encoding;

enum CoffMaterialStatus:u32 {
    Ready=0; Unsupported=1; Truncated=2; Extra=3; Count=4; Identity=5;
    MissingLayout=6; MissingMain=7; AmbiguousMain=8; Tail=9; Coverage=10; Typed=11;
};
struct CoffObservationSpan { u64 section; u64 start; u64 end; u64 pdata_section; u64 record_offset; };
struct CoffObservationRelocation { u64 offset; u64 symbol; u64 kind; u32 error; };
struct CoffObservationSymbol { EncodedBytes name; i64 section; u64 value; };
struct CoffObservationSection {
    EncodedBytes name;
    EncodedBytes bytes;
    u64 length;
    u64 flags;
    EncodedBytes relocations;
    EncodedBytes spans;
};
enum CoffLayoutKind:u32 { Function=0; Startup=1; Print=2; ImportThunk=3; ResourceFactory=4; Missing=5; };
struct CoffObservationLayout { EncodedBytes tails; CoffLayoutKind kind; };
struct CoffObservationInput {
    address context;
    u64 count;
    cfn<CoffObservationSection,address,u64> section;
    cfn<CoffObservationSymbol,address,u64> symbol;
};
struct CoffObservationWriter {
    address context;
    cfn<CoffObservationLayout,address,u64> layout;
    cfn<void,address,u64> encode;
    ArtifactSink output;
};
struct CoffSavedLayout { u64 section; address identity; CoffObservationLayout layout; };
struct CoffObservationReader {
    address context;
    cfn<bool,address,u64,address,EncodedBytes,address> decode;
    cfn<CoffSavedLayout,address,u64> row;
    cfn<bool,address,u64,u64,EncodedBytes> verify;
};
struct CoffLayoutRanges { u64 main_end; CoffMaterialStatus status; };
extern "C" CoffLayoutRanges coff_layout_ranges(CoffObservationLayout layout,u64 length,EncodedBytes spans) on cpu;

extern "C" CoffMaterialStatus write_coff_observations(CoffObservationInput input,CoffObservationWriter writer) on cpu
    requires nonzero(input.section) requires nonzero(input.symbol) requires nonzero(writer.layout)
    requires nonzero(writer.encode) requires nonzero(writer.output.append);
extern "C" CoffMaterialStatus read_coff_observations(EncodedBytes bytes,CoffObservationInput input,CoffObservationReader reader) on cpu
    requires nonzero(input.section) requires nonzero(input.symbol) requires nonzero(reader.decode)
    requires nonzero(reader.row) requires nonzero(reader.verify);

enum CoffPdataStatus:u32 { Ready=0; Incomplete=1; Multiple=2; Target=3; Outside=4; Reversed=5; Name=6; };
enum CoffPdataAddressKind:u32 { NoRelocation=0; RelocationType=1; SectionRelative=2; Resolved=3; };
enum CoffPdataRangeKind:u32 { Unresolved=0; CrossSection=1; Resolved=2; };
struct CoffPdataAddress {
    EncodedBytes name;
    u64 section;
    u64 offset;
    u64 relocation;
    u32 addend;
    CoffPdataAddressKind kind;
};
struct CoffPdataConsumer {
    address context;
    cfn<bool,address,EncodedBytes> name;
    cfn<void,address,u64,u64,address,CoffPdataRangeKind> record;
};
extern "C" CoffPdataStatus coff_pdata(CoffObservationInput input,CoffPdataConsumer consumer) on cpu
    requires nonzero(input.section) requires nonzero(input.symbol)
    requires nonzero(consumer.name) requires nonzero(consumer.record);

enum CoffQueryKind:u32 { CodeSections=0; Section=1; Function=2; };
enum CoffReportStatus:u32 { Ready=0; Outside=1; Missing=2; Ambiguous=3; Undefined=4; Typed=5; Layout=6; };
struct CoffQueryTarget { EncodedBytes name; u64 number; CoffQueryKind kind; };
struct CoffQuerySelection { u64 number; u64 symbol; u64 value; CoffReportStatus status; };
struct CoffQuerySymbol {
    EncodedBytes name; i64 section; u64 value; u64 storage; u64 function; u64 auxiliary; u64 next;
};
struct CoffQuerySection { u64 relocation_offset; u64 zero_fill; };
struct CoffQueryLayout { CoffObservationLayout view; EncodedBytes scalar; EncodedBytes references; u32 has_references; };
struct CoffQueryRange { u64 start; u64 end; u32 source; };
struct CoffQueryInput {
    CoffObservationInput physical;
    EncodedBytes artifact;
    EncodedBytes headers;
    EncodedBytes strings;
    EncodedBytes records;
    u64 symbols_offset;
    u64 symbol_count;
    u32 material;
    address context;
    cfn<CoffQuerySymbol,address,u64> symbol;
    cfn<CoffQuerySection,address,u64> section;
    cfn<CoffQueryLayout,address,u64> layout;
    cfn<NativeTailReference,address,u64> reference;
    cfn<bool,address,EncodedBytes> name;
    cfn<bool,address,u64,u64,EncodedBytes,ArtifactSink> decode;
    cfn<void,address,u64,CoffQueryRange,u32,ArtifactSink> origin;
};
struct CoffReportResult { CoffReportStatus status; CoffMaterialStatus layout; };

extern "C" CoffQuerySelection select_coff_report(CoffQueryTarget target,u64 sections,u64 symbols,address context,
    cfn<CoffQuerySymbol,address,u64> symbol) on cpu requires nonzero(symbol);
extern "C" void write_coff_pdata_row(CoffObservationInput physical,ArtifactSink sink,u64 section,u64 offset,
    address addresses,CoffPdataRangeKind kind) on cpu
    requires nonzero(sink.append) requires nonzero(physical.section) requires nonzero(physical.symbol);
extern "C" CoffReportResult write_coff_report(CoffQueryInput input,CoffQueryRange range,CoffQueryTarget target,
    CoffQuerySelection selected,ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(input.physical.section) requires nonzero(input.physical.symbol)
    requires nonzero(input.symbol) requires nonzero(input.section) requires nonzero(input.layout) requires nonzero(input.reference)
    requires nonzero(input.name) requires nonzero(input.decode) requires nonzero(input.origin);
