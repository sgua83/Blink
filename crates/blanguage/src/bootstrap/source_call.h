module bootstrap.source_call;
import bootstrap.ast_storage;
import bootstrap.signatures;

// Read-only offsets still refer to the original sealed source owner.
enum CallForm:u32 {Other=0;Named=1;Explicit=2;Indirect=3;};
enum CallName:u32 { Ordinary=0; UnsafeFunction=1; UnsafePosition=2; View=3; Ok=4; Err=5; Array=6; Owned=7; SizeOf=8; AlignOf=9; Dataset=10; StartTask=11; WaitTask=12; Try=13; Resize=14; TakeLast=15; Own=16; IntoInner=17; };
struct CallSyntax {CallForm form;Text name;Optional<Slice> types;Slice arguments;ExprRef callee;CallName name_class;u32 selection;};
struct SourceCallCursor {u32 phase;};
struct BoundArguments {address data;u64 count;};
struct CallFacts {u32 present;u32 continuing;u32 owned;};
struct CallHost {cfn<u32,address,u64> ensures memory(read) is_type;};
enum SpecializedNeed:u32 {Bind=0;UnsafeFunction=1;UnsafePosition=2;ReadPosition=3;View=4;VariantType=5;VariantValue=6;Result=7;RecordName=8;Record=9;FunctionName=10;Arguments=11;Instance=12;Invoke=13;LayoutType=14;LayoutSize=15;LayoutAlign=16;InvalidLayout=17;Unknown=18;Flow=19;Value=20;Empty=21;VariantOwned=22;};
extern "C" CallSyntax inspect(SignatureNode source) on cpu;
extern "C" SpecializedNeed advance_specialized(
    inout SourceCallCursor cursor, CallSyntax syntax, BoundArguments arguments, inout CallFacts facts,
    CallHost host, address context, cfn<void,address,SpecializedNeed,inout<CallFacts>> apply)
    on cpu requires nonzero(host.is_type) requires nonzero(apply);

struct ExpectedFacts {u32 present;u32 result;u32 owned;};
enum ExpectedNeed:u32 {Bind=0;VariantType=1;VariantValue=2;ResultOk=3;ResultErr=4;MissingResult=5;Specialized=6;Expression=7;Selection=8;VariantOwned=9;Named=10;};
extern "C" ExpectedNeed advance_expected(inout SourceCallCursor cursor,CallSyntax syntax,ExpectedFacts facts) on cpu;

struct ReturnedFacts {u32 present;u32 kind;u32 expected;};
enum ReturnedNeed:u32 {Other=0;Task=1;TypeCall=2;AliasBuiltin=3;AliasType=4;Environment=5;Indirect=6;LocalFunction=7;Bind=8;VariantType=9;VariantValue=10;Dataset=11;ExpectedOwns=12;ExpectedOwnedResult=13;ResultType=14;OwnedResult=15;RecordName=16;RecordType=17;OwnedRecord=18;FunctionName=19;Arguments=20;Instance=21;Invoke=22;Ambiguous=23;Empty=24;Specialized=25;ExpectedResult=26;MissingResult=27;Resize=28;TakeLast=29;Own=30;IntoInner=31;Builtin=32;Propagate=33;VariantOwned=34;TaskType=35;RecordValue=36;};
extern "C" ReturnedNeed advance_returned(
    inout SourceCallCursor cursor, CallSyntax syntax, inout ReturnedFacts facts,
    address context, cfn<void,address,ReturnedNeed,inout<ReturnedFacts>> apply)
    on cpu requires nonzero(apply);

enum TargetStartNeed:u32 {InvalidEntry=0;InvalidSyntax=1;Cpu=2;Resolve=3;};
struct TargetStart {TargetStartNeed need;CallSyntax syntax;};
enum TargetDeclaration:u32 {Missing=0;Ordinary=1;Domain=2;};
enum TargetNeed:u32 {Unknown=0;InvalidDomain=1;Arguments=2;Empty=3;Explicit=4;Specialize=5;Execute=6;};
extern "C" TargetStart target_start(SignatureNode source,u32 entry,u32 target) on cpu;
extern "C" TargetNeed advance_target(inout SourceCallCursor cursor, CallSyntax syntax, u32 present,
    address context,cfn<TargetDeclaration,address> resolve) on cpu requires nonzero(resolve);

enum EffectExprKind:u32 {
    Missing=0; Name=1; Number=2; U32=3; Bool=4; Member=5; Element=6; Call=7;
    Invoke=8; Construct=9; Selected=10; Binary=11;
};
enum EffectOperator:u32 { Other=0; And=1; Or=2; Below=3; AtMost=4; Above=5; AtLeast=6; Equal=7; Distinct=8; };
enum EffectCallKind:u32 { Ordinary=0; Dataset=1; View=2; Address=3; Callback=4; Position=5; Layout=6; Try=7; Construct=8; Own=9; Resize=10; Function=11; };
struct EffectExpr {
    EffectExprKind kind;
    EffectOperator operation;
    EffectCallKind call;
    u32 value;
    ExprRef left;
    ExprRef right;
    ExprRef selected;
    Text text;
    Optional<Slice> types;
    Slice arguments;
};
extern "C" EffectExpr effect_expression(SignatureNode source) on cpu;
