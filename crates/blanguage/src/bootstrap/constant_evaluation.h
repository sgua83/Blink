module bootstrap.constant_evaluation;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ast_storage;
import bootstrap.c_function;
import bootstrap.signatures;
import bootstrap.names;
import bootstrap.generic_bindings;

// Each active dependency borrows the original name or source shape until it leaves evaluation.
struct DependencyKey { NameBytes name; address shape; };
struct ShapeDependency { NameBytes path; u64 offset; BindingView bindings; };
struct DependencyPath { address rows; u64 count; u64 capacity; };
enum DependencyStatus:u32 { Entered=0; Recursive=1; Allocation=2; Overflow=3; };
struct DependencyEntry { DependencyStatus status; u64 bytes; };
extern "C" DependencyEntry enter_dependency(address path, DependencyKey key,
    cfn<u32,address,address> equal_type) on cpu requires nonzero(equal_type);
extern "C" void leave_dependency(address path) on cpu;
extern "C" void release_dependencies(address path) on cpu;

extern "C" void emit_constant_components(Node ty, codec.ir_dataflow::Span bits, address output,
    cfn<void,address,u32,u64> emit, Host ir) on cpu requires nonzero(emit) requires nonzero(ir.inspect);

// Borrowed original names and generated-source identities, not another syntax
// tree or source registry. All fields live through this synchronous operation.
struct Name {address data;usize count;};
struct Origin {u32 present;address source;address generated;};
struct OriginHost {
 cfn<Origin,address> ensures memory(read) inspect;
 cfn<void,address,address> append;
};
extern "C" u32 declaration_type(Name name,u32 wrappers) on cpu;
extern "C" u32 constant_result(u32 facts,codec.ir_dataflow::Span code,Host ir) on cpu
 requires nonzero(ir.inspect);
extern "C" void source_operations(codec.ir_dataflow::Span code,usize first,codec.ir_dataflow::Span used,address output,OriginHost origin,Host ir) on cpu
 requires nonzero(origin.inspect) requires nonzero(origin.append) requires nonzero(ir.inspect);

extern "C" Optional<u64> module_initializer(SignatureNode source, Name result, u32 wrappers) on cpu;

enum ExpressionKind:u32 {Number=0;StaticU32=1;Bool=2;Name=3;Member=4;Index=5;Call=6;Invoke=7;Construct=8;Specialize=9;FunctionRef=10;Cooperate=11;Target=12;Unary=13;Binary=14;Select=15;};
struct ExpressionView {
 ExpressionKind kind;Name text;address first;address second;address third;address ty;
 address types;usize type_count;address args;usize arg_count;u64 bits;
};
struct ExpressionHost {cfn<ExpressionView,address> ensures memory(read) inspect;};
enum SyntaxNeed:u32 {Number=0;StaticU32=1;Bool=2;Name=3;First=4;Second=5;Member=6;Index=8;InvalidIndex=9;Negative=10;Unary=11;Binary=12;ShortCircuit=13;Select=14;Type=15;Construct=16;Call=17;FunctionRef=18;Cooperate=19;Target=20;Invoke=21;Empty=22;};
struct SyntaxCursor {u32 phase;};
extern "C" SyntaxCursor syntax_start() on cpu;
extern "C" SyntaxNeed syntax_step(inout SyntaxCursor cursor,ExpressionView expression,u32 present,
 address first_type,ExpressionHost host,NumericHost types) on cpu
 requires nonzero(host.inspect) requires nonzero(types.types.inspect) requires nonzero(types.types.child)
 requires nonzero(types.inspect) requires nonzero(types.scalar);
enum ValueNeed:u32 {Expected=0;Read=1;Validate=2;Reject=3;Sources=4;Literal=5;Reference=6;};
struct ValueCursor {u32 phase;u32 flags;};
extern "C" ValueCursor value_start(u32 flags) on cpu;
extern "C" ValueNeed value_step(inout ValueCursor cursor,u32 facts,codec.ir_dataflow::Span code,Host ir) on cpu
 requires nonzero(ir.inspect);

struct PlaceHost {
 cfn<ExpressionView,address> ensures memory(read) inspect;
 cfn<u32,address,Name> ensures memory(read) binding;
};
extern "C" u32 is_place(address expression,address context,PlaceHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.binding);
enum PlaceNeed:u32 {Name=0;External=1;Parent=2;Member=3;BaseValue=5;Materialize=8;ArrayIndex=10;ReadPlace=11;ViewAt=12;Empty=13;Invalid=14;};
struct PlaceCursor {u32 phase;};
extern "C" PlaceCursor place_start() on cpu;
extern "C" PlaceNeed place_step(inout PlaceCursor cursor,ExpressionView expression,address base_type,
 address context,PlaceHost host,NumericHost types) on cpu
 requires nonzero(host.inspect) requires nonzero(host.binding) requires nonzero(types.types.inspect) requires nonzero(types.types.child)
 requires nonzero(types.inspect) requires nonzero(types.scalar);
enum ArgumentNeed:u32 {Place=1;AtomicPlace=2;MutablePlace=3;Expected=4;Read=5;MutableReturned=7;AtomicError=8;Resource=9;Empty=10;};
struct ArgumentCursor {u32 phase;Access access;};
extern "C" ArgumentNeed argument_step(inout ArgumentCursor cursor,address expression,address context,
 PlaceHost host,u32 present) on cpu requires nonzero(host.inspect) requires nonzero(host.binding);
extern "C" Optional<usize> next_argument(inout usize index,usize count) on cpu;

enum ShapeNeed:u32 { Value=0; Name=1; Expression=2; };
struct ShapeRequest { ShapeNeed need; u32 value; NameBytes name; u64 expression; };
extern "C" ShapeRequest source_shape(SignatureNode source, BindingView bindings) on cpu;
extern "C" Optional<u32> integer_result(codec.ir_dataflow::Span words, codec.ir_dataflow::Span code, Host ir) on cpu
    requires nonzero(ir.inspect);

struct CallInput {Name name;u32 explicit;address types;usize type_count;usize arg_count;u32 expected_result;};
struct CallFacts {u32 present;u32 owns;};
enum CallResolution:u32 { Missing()=0; Unique(SignatureNode)=1; Ambiguous()=2; };
struct CallHost {
    address context;
    cfn<u32,address,usize> ensures memory(read) type_argument;
    cfn<u32,address,Name> declared_type;
    cfn<CallResolution,address,Name> function;
};
enum CallNeed:u32 {VariantLookup=0;Owns=1;Variant=2;ResourceError=3;ResultType=4;ExpectedResult=5;InvalidResultTypes=6;MissingResultContext=7;FunctionFrom=8;PositionFrom=9;ReadPosition=10;Empty=11;InvalidConst=12;ExplicitType=14;CheckType=15;Arguments=18;Instance=19;Invoke=20;Ambiguous=21;InvalidArgumentCount=22;LayoutType=23;LayoutSize=24;LayoutAlign=25;InvalidLayoutArguments=26;UnknownGeneric=27;CFunction=28;Println=29;Subgroup=30;SubgroupValue=31;ReadView=32;UnsafeRead=33;InvalidReadArguments=34;FinalType=35;Construct=36;IndexContext=37;OrdinalContext=38;Builtin=39;CheckOwns=40;};
struct CallCursor {u32 phase;u32 type_known;u32 type_visible;usize variant;};
extern "C" CallCursor call_start() on cpu;
extern "C" CallNeed call_step(inout CallCursor cursor,CallInput input,CallFacts facts,CallHost host) on cpu
 requires nonzero(host.type_argument) requires nonzero(host.declared_type) requires nonzero(host.function);
enum CReferenceNeed:u32 {Count=0;Name=1;FunctionRef=2;Invalid=3;};
extern "C" CReferenceNeed c_reference(codec.ir_dataflow::Span args,ExpressionHost host) on cpu requires nonzero(host.inspect);
