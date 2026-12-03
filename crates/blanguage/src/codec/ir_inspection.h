module codec.ir_inspection;

enum ValueKind:u32 { Missing=0; Null=1; Boolean=2; Number=3; Hex=4; Text=5; Label=6; Record=7; List=8; Raw=9; Position=10; IntervalOrder=11; };
struct IrValue { address data; u64 word; u64 detail; ValueKind kind; u32 role; };
struct IrFields { array<IrValue,21> values; u32 shape; u32 used; };
struct IrText { address data; u64 bytes; };

struct IrHost {
    cfn<IrFields,IrValue> project;
    cfn<u32,IrValue,address,IrText,u32> visit;
    cfn<void,IrValue,address> raw;
    cfn<void,address,IrText> text;
    cfn<void,address,IrText> string;
    cfn<void,address,u64> number;
};

// The original typed values and collections stay with their current owners.
// Callbacks project borrowed data synchronously and never retain the consumer.
extern "C" void write_report(IrValue value,address out,IrHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number);

extern "C" u32 write_named_report(IrValue functions,IrText name,address out,IrHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number);

extern "C" void write_report_item(IrValue value,u64 ordinal,address out,IrHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number);
extern "C" u32 write_named_item(IrValue value,IrText name,address out,IrHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number);
