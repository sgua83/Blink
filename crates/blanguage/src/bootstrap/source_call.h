module bootstrap.source_call;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.names;
import bootstrap.ownership_projection;
import bootstrap.generic_bindings;
import bootstrap.clause_storage;

// Read-only offsets still refer to the original sealed source owner.
enum CallForm:u32 {Other=0;Named=1;Explicit=2;Indirect=3;};
enum CallName:u32 { Ordinary=0; UnsafeFunction=1; UnsafePosition=2; View=3; Ok=4; Err=5; Array=6; Owned=7; SizeOf=8; AlignOf=9; Dataset=10; StartTask=11; WaitTask=12; Try=13; Resize=14; TakeLast=15; Own=16; IntoInner=17; };
struct CallSyntax {CallForm form;Text name;Optional<Slice> types;Slice arguments;ExprRef callee;CallName name_class;u32 selection;};
struct SourceCallCursor {u32 phase;};
struct BoundArguments {address data;u64 count;};
struct CallFacts {u32 present;u32 continuing;u32 owned;};
struct CallHost {cfn<u32,address,u64> ensures memory(read) is_type;};
enum SpecializedNeed:u32 {Bind=0;UnsafeFunction=1;UnsafePosition=2;ReadPosition=3;View=4;VariantType=5;VariantValue=6;Result=7;RecordName=8;Record=9;FunctionName=10;Call=11;LayoutType=14;LayoutSize=15;LayoutAlign=16;InvalidLayout=17;Unknown=18;Flow=19;Value=20;Empty=21;VariantOwned=22;};
extern "C" CallSyntax inspect(SignatureNode source) on cpu;
extern "C" SpecializedNeed advance_specialized(
    inout SourceCallCursor cursor, CallSyntax syntax, BoundArguments arguments, inout CallFacts facts,
    CallHost host, address context, cfn<void,address,SpecializedNeed,inout<CallFacts>> apply)
    on cpu requires nonzero(host.is_type) requires nonzero(apply);

struct ExpectedFacts {u32 present;u32 result;u32 owned;};
enum ExpectedNeed:u32 {Bind=0;VariantType=1;VariantValue=2;ResultOk=3;ResultErr=4;MissingResult=5;Specialized=6;Expression=7;Selection=8;VariantOwned=9;Named=10;};
extern "C" ExpectedNeed advance_expected(inout SourceCallCursor cursor,CallSyntax syntax,ExpectedFacts facts) on cpu;

struct ReturnedFacts {u32 present;u32 kind;u32 expected;};
enum ReturnedNeed:u32 {Other=0;Task=1;TypeCall=2;AliasBuiltin=3;AliasType=4;Environment=5;Indirect=6;LocalFunction=7;Bind=8;VariantType=9;VariantValue=10;Dataset=11;ExpectedOwns=12;ExpectedOwnedResult=13;ResultType=14;OwnedResult=15;RecordName=16;RecordType=17;OwnedRecord=18;FunctionName=19;Call=20;Ambiguous=23;Specialized=25;ExpectedResult=26;MissingResult=27;Resize=28;TakeLast=29;Own=30;IntoInner=31;Builtin=32;Propagate=33;VariantOwned=34;TaskType=35;RecordValue=36;};
extern "C" ReturnedNeed advance_returned(
    inout SourceCallCursor cursor, CallSyntax syntax, inout ReturnedFacts facts,
    address context, cfn<void,address,ReturnedNeed,inout<ReturnedFacts>> apply)
    on cpu requires nonzero(apply);

enum TargetStartNeed:u32 {InvalidEntry=0;InvalidSyntax=1;Cpu=2;Resolve=3;};
struct TargetStart {TargetStartNeed need;CallSyntax syntax;};
enum TargetDeclaration:u32 {Missing=0;Ordinary=1;Domain=2;};
enum TargetNeed:u32 {Unknown=0;InvalidDomain=1;Call=2;};
extern "C" TargetStart target_start(SignatureNode source,u32 entry,u32 target) on cpu;
extern "C" TargetNeed target_declaration(TargetDeclaration declaration) on cpu;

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

enum EffectElementNeed:u32 { Missing=0; Dataset=1; View=2; Array=3; Scalar=4; };
extern "C" EffectElementNeed effect_element(u32 dataset,u32 view,u32 array,u32 component) on cpu;

enum EffectLocalKind:u32 { Typed=0; Initialized=1; Range=2; Element=3; NamedElement=4; Payload=5; };
struct StatementBinding {
    EffectLocalKind kind;
    Text name;
    Text label;
    Optional<TypeRef> annotation;
    ExprRef value;
    Slice after;
};
struct EffectBindingTable { StorageView storage; address rows; usize count; };
struct EffectLocalSource { StorageView storage; address row; };
EffectLocalSource effect_binding_source(EffectBindingTable table,usize index) on cpu;
extern "C" Optional<NameBytes> effect_named_element(EffectLocalSource source) on cpu;
extern "C" Optional<ExprRef> effect_inferred_initializer(EffectLocalSource source) on cpu;
extern "C" usize effect_binding(EffectBindingTable table,NameBytes name) on cpu;
enum EffectLocalNeed:u32 { Declaration=0; Initializer=1; Range=2; Element=3; NamedElement=4; Payload=5; };
struct EffectLocalRead { EffectLocalNeed need; u64 offset; NameBytes label; };
struct EffectLocalSlot { usize index; u32 direct; NameBytes name; EffectLocalRead read; };
extern "C" Optional<EffectLocalSlot> effect_local_write(EffectBindingTable table,bootstrap.ownership_projection::Source place,
    BindingView bindings) on cpu;


enum EffectActuals:u32 { Implicit=0; OneType=1; Explicit=2; };
enum EffectResolution:u32 { Missing=0; Unique=1; Ambiguous=2; };
bool intrinsic_effect_type(NameBytes name) on cpu;
struct EffectDeclarationHost {
    cfn<u32,address,NameBytes> declared_type;
    cfn<EffectResolution,address,NameBytes,address> function;
};

enum EffectNameSource:u32 { GenericValue=0; Current=1; SourceParameter=2; BoundParameter=3; Constant=4; Missing=5; };
struct EffectBoundParameters { address records; usize count; };
struct EffectParameterBorrow { NameBytes name; address parameter; };
enum EffectParameterTable:u32 { Function(SignatureNode)=0; Bound(EffectBoundParameters)=1; };
struct EffectSourceHost {
    cfn<address,address,NameBytes> current;
    cfn<EffectParameterTable,address> parameters;
    cfn<EffectParameterBorrow,address,usize> ensures memory(read) bound_parameter;
    cfn<address,address,NameBytes,address> constant;
};
enum EffectValueNeed:u32 {
    Missing=0; Name=1; Number=2; U32=3; Bool=4; Call=5; Declaration=6;
    Local=7; Alias=8; Dataset=9; View=10; Address=11; Callback=12; Parameter=13; TryValue=14;
    Construct=15; FunctionResult=16; Layout=17; Own=18; Resize=19;
};
enum EffectProjectionNeed:u32 { Missing=0; Field=1; U32=2; Element=3; Invoke=4; Value=5; Payload=6; };
struct EffectProjection { EffectProjectionNeed need; Span span; NameBytes member; };
struct EffectNamedRoot { NameBytes name; Span span; u32 constants; };
struct EffectLexicalRoot { EffectLocalRead read; Span span; };
enum EffectTypeRoot:u32 { Expression(SignatureNode)=0; Name(EffectNamedRoot)=1; Local(EffectLexicalRoot)=2; };
struct EffectTypeScope { EffectBindingTable locals; BindingView generics; address context; };
struct EffectTypedName { EffectNameSource kind; usize index; address value; };
struct EffectValueSource {
    EffectValueNeed need;
    EffectCallKind call;
    Span span;
    Text text;
    Optional<Slice> types;
    Slice arguments;
    TypeRef declaration;
    EffectTypedName named;
    address alias;
    usize limit;
    u32 lexical;
};
enum EffectProjectionBase:u32 { Value=0; Tile=1; Texture=2; CountedTexture=3; };
extern "C" EffectValueSource effect_value_source(read EffectTypeRoot source,read EffectTypeScope scope,EffectSourceHost host,
    inout TraversalStack projections) on cpu
    requires nonzero(host.current) requires nonzero(host.parameters)
    requires nonzero(host.bound_parameter) requires nonzero(host.constant);
extern "C" void advance_effect_call(inout EffectValueSource state,EffectActuals actuals,NameBytes name,BindingView bindings,
    address context,EffectDeclarationHost host) on cpu requires nonzero(host.declared_type) requires nonzero(host.function);
extern "C" Optional<EffectProjection> effect_next_projection(inout TraversalStack projections,EffectProjectionBase base) on cpu;
