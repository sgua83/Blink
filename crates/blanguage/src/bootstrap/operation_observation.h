module bootstrap.operation_observation;
import bootstrap.artifact_encoding;
import codec.ir_inspection;

enum OperationNode:u32 {
    Word=0; Wide=1; Flag=2; Text=3; Bits=4;
    Origin=5; Generated=6; Range=7; ForBound=8; ForIteration=9;
    ReuseInput=10; LocalRead=11; IndexedRead=12; InputRead=13; ReductionInput=14;
    Interval=15; Anchor=16; Eliminated=17; Definition=18; Declaration=19;
    Site=20; Span=21; Scalar=22; Unary=23; Reuse=24;
    Role=25; Division=26; Partition=27; Uniform=28; Basis=29;
};
struct OperationHost {
    IrHost ir;
    cfn<void,address,ArtifactSink> span;
};
struct OriginalOperationRange { u64 start; u64 end; address origin; u32 nested; };
struct OperationRanges { address context; u64 count; cfn<OriginalOperationRange,address,u64> range; };
struct OperationSelection { u64 start; u64 end; u32 enabled; };
extern "C" void write_operation_origin(address origin,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw) requires nonzero(host.span) requires nonzero(sink.append);
extern "C" void write_operation_range(OriginalOperationRange range,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw) requires nonzero(host.span) requires nonzero(sink.append);
extern "C" void report_original_operations(OperationRanges ranges,OperationSelection selection,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(ranges.range)
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw)
    requires nonzero(host.ir.ir.inspect) requires nonzero(host.ir.instruction)
    requires nonzero(sink.append);
extern "C" bool selects_operation(u64 start,u64 end,OperationSelection selection) on cpu;
extern "C" void operation_range_prefix(u64 start,u64 end,bool nested,ArtifactSink sink) on cpu requires nonzero(sink.append);

enum Cardinality:u32 { One=0; Maybe=1; Many=2; MaybeMany=3; };
enum OperationMember:u32 {
    SourceSite=0; GeneratedOrigin=1; Reason=2; Trigger=3; Start=4;
    End=5; IncludesNestedOperations=6; Origin=7; Expression=8; Value=9;
    Evaluation=10; Index=11; Returned=12; Stages=13; Calls=14;
    Expansion=15; Result=16; PairedInput=17; ResultIndex=18; ResultCount=19;
    Store=20; Read=21; InputIndex=22; Reads=23; Role=24;
    ComponentIndex=25; LowerBits=26; UpperBits=27; Site=28; Sample=29;
    Definition=30; Instance=31; Quotient=32; Remainder=33; Retained=34;
    Reused=35; Inputs=36; Operations=37; InputResults=38; OutputResults=39;
    Partition=40; Operation=41; UniformOperandCount=42; Scalar=43; InputBits=44;
    ResultBits=45; ComponentCount=46; ResultScalar=47; LeftBits=48; RightBits=49;
    LeftComponentIndex=50; LeftComponentCount=51; RightComponentIndex=52; RightComponentCount=53; SourceScalar=54;
    TargetScalar=55; Bits=56; LeftRanges=57; RightRanges=58; LeftConstantPresent=59;
    RightConstantPresent=60; SameValue=61; Basis=62; FalsePossible=63; TruePossible=64;
    Constant=65; Condition=66; Statement=67; Counter=68; First=69;
    Last=70; Iterations=71; Context=72; Reference=73; Call=74;
    Declaration=75; Span=76; ResultTypes=77; IntegerDivisionResults=78; IndexType=79;
    ByteOffset=80;
};
struct OperationColumn { OperationNode kind; Cardinality count; OperationMember member; };
struct OperationLayout { array<OperationColumn,18> fields; u32 count; };
extern "C" OperationLayout operation_layout(OperationNode kind,u32 variant) on cpu;

struct AnchorLocation {
    address site;
    address anchor_site;
    address definition;
    address instance_data;
    u64 instance_len;
    u32 has_instance;
};
extern "C" AnchorLocation anchor_location(address anchor,OperationHost host) on cpu
    requires nonzero(host.ir.project);

