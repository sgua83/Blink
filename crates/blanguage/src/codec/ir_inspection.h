module codec.ir_inspection;
import codec.ir_dataflow;

enum ValueKind:u32 { Missing=0; Null=1; Boolean=2; Number=3; Hex=4; Text=5; Label=6; Record=7; List=8; Raw=9; Position=10; IntervalOrder=11; Instruction=12; InstructionList=13; RegisterList=14; RecordList=15; ComponentList=16; AtomicOperation=17; Prefix=18; RayResult=19; RawList=20; LabelList=21; };
struct IrValue { address data; u64 word; u64 detail; ValueKind kind; u32 role; };
struct IrFields { array<IrValue,18> values; u32 shape; u32 used; };
struct IrText { address data; u64 bytes; };

struct IrSink {
    address context;
    cfn<void,address,address,u64> append;
};

struct InstructionDetails { IrValue source; IrValue generated; IrValue detail; };

struct IrHost {
    cfn<IrFields,IrValue> project;
    Host ir;
    cfn<InstructionDetails,address> instruction;
    cfn<void,IrValue,address> visit;
    cfn<void,IrValue,address> raw;
};

// The original typed values and collections stay with their current owners.
// Callbacks project borrowed data synchronously and never retain the consumer.
extern "C" void write_report(IrValue value,IrSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction);

extern "C" u32 write_named_report(IrValue functions,IrText name,IrSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction);

extern "C" void write_report_item(IrValue value,u64 ordinal,IrSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction);
extern "C" void write_generation_reason_wire(u32 reason,IrSink sink) on cpu requires nonzero(sink.append);
struct TileSummary { u32 tag; usize binding; u32 word; address ty; u32 width; };
TileSummary inspect_tile(address tile) on cpu;
IrFields project_native_record(IrValue value,cfn<IrFields,IrValue> project) on cpu requires nonzero(project);
