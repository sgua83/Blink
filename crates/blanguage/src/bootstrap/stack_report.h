module bootstrap.stack_report;
import bootstrap.combine;
import bootstrap.bindings;
import bootstrap.coff;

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
    BindingBytes runtime_library;
};
struct StackSpan { address data; usize count; usize stride; };
struct StackSource { StackSpan frames; StackSpan symbols; StackSpan sections; };
struct StackSink { address context; cfn<void,address,address,u64> append; };
struct StackHost {
    cfn<StackFrame,address> frame;
    cfn<StackCall,address,u64> call;
    cfn<BindingDefinition,address> symbol;
    cfn<StackSpan,address> section;
    cfn<BindingRelocation,address,usize> relocation;
};

// Both consumers lend the original physical records until the report ends.
extern "C" void report(StackSource source,StackReport input,StackSink sink,StackHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.symbol)
    requires nonzero(host.section) requires nonzero(host.relocation) requires nonzero(sink.append);

extern "C" CombineIssue combined_report(CombineSource source,StackReport input,StackSink sink,StackHost host) on cpu
    requires nonzero(source.object) requires nonzero(source.relocation_count)
    requires nonzero(source.section) requires nonzero(source.symbol)
    requires nonzero(source.relocation) requires nonzero(source.frame)
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.symbol)
    requires nonzero(host.section) requires nonzero(host.relocation) requires nonzero(sink.append);
