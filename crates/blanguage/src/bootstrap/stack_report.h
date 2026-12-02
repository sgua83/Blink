module bootstrap.stack_report;
import bootstrap.combine;

struct StackName {
    address data;
    u64 length;
};
struct StackPosition {
    u64 section;
    u32 start;
    u32 present;
};
struct StackFrame {
    StackName name;
    StackPosition position;
    u64 calls;
    u32 local;
};
struct StackSymbol {
    StackName name;
    StackPosition position;
};
enum StackCallKind:u32 { Reference=0; Tail=1; Indirect=2; Unreported=3; };
enum StackTarget:u32 { Section=0; Symbol=1; Import=2; };
struct StackCall {
    StackName name;
    StackName dll;
    u64 section;
    u32 start;
    StackCallKind kind;
    StackTarget target;
    u64 relocation;
};
struct StackMap { address frames; address relocations; };
struct StackReport {
    StackName name;
    u64 budget;
    u64 reserve;
    u32 has_budget;
    u32 has_reserve;
    u32 runtime;
    StackMap map;
};
struct StackHost {
    cfn<StackFrame,address,u64> frame;
    cfn<StackCall,address,u64,u64> call;
    cfn<StackSymbol,address,u64> symbol;
    cfn<address,address,u64,u64> resize;
    cfn<void,address,address,u64> append;
};

// The query owns all graph storage and borrows Code through this call.
extern "C" void report(address context,u64 frames,u64 symbols,StackReport input,
    address output,StackHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.symbol)
    requires nonzero(host.resize) requires nonzero(host.append);

extern "C" CombineIssue combined_report(CombineSource source,StackReport input,address output,StackHost host) on cpu
    requires nonzero(source.object) requires nonzero(source.relocation_count)
    requires nonzero(source.section) requires nonzero(source.symbol)
    requires nonzero(source.relocation) requires nonzero(source.frame)
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.symbol)
    requires nonzero(host.resize) requires nonzero(host.append);
