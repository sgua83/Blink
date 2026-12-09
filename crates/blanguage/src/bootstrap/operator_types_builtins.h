module bootstrap.operator_types_builtins;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.c_function;
import bootstrap.operator_types_core;

enum AtomicSourceKind:u32 {
    Unknown=0; Load=1; Store=2; Add=3; Sub=4; Exchange=5; CompareExchange=6;
    Min=7; Max=8; And=9; Or=10; Xor=11;
};
struct AtomicBuiltin { AtomicSourceKind kind; Access access; u32 arity; u32 order_index; };
AtomicBuiltin impl_source_atomic(address bytes, usize length, bool statement) on cpu;
AtomicBuiltin impl_source_atomic_name(address bytes, usize length, bool statement) on cpu;
u32 impl_source_custom_reduce(address bytes, usize length) on cpu;
bool impl_atomic_order_allowed(AtomicSourceKind kind, u32 order, u32 failure) on cpu;
enum SubgroupRule:u32 { Unknown=0; Index=1; Elect=2; Vote=3; VoteCount=4; Transfer=5; Arithmetic=6; Bits=7; };
struct SubgroupBuiltin { SubgroupOperation operation; u32 arity; SubgroupRule rule; };
enum SubgroupFact:u32 { Shape=0; Numeric=1; Integer=2; };
enum SubgroupResult:u32 {
    U32=0; Bool=1; PredicateU32=2; PredicateBool=3; Operand=4; BadShape=5; BadBits=6;
};
SubgroupBuiltin impl_source_subgroup(address bytes, usize length) on cpu;
SubgroupResult impl_subgroup_result(SubgroupRule rule, address ty, cfn<u32,address,SubgroupFact> fact) on cpu
    requires nonzero(fact);
enum CollectiveForm:u32 { Unknown=0; TileReduce=1; TileScan=2; Reduce=3; SegmentedReduce=4; Scan=5; SegmentedScan=6; };
enum CollectiveOperator:u32 { Sum=0; Min=1; Max=2; BitAnd=3; BitOr=4; BitXor=5; };
struct CollectiveBuiltin { CollectiveForm form; CollectiveOperator operation; };
CollectiveBuiltin impl_source_collective(address bytes, usize length) on cpu;
bool impl_collective_accepts(CollectiveOperator operation, bool numeric, bool integer) on cpu;
enum BuiltinValueKind:u32 {Other=0;FunctionAddress=1;UnsafeHandle=2;UnsafeAddress=3;AddressBits=4;Type=5;Bitcast=6;Math=7;Matrix=8;Geometry=9;Clamp=10;};
struct BuiltinValueCursor {u32 phase;BuiltinValueKind kind;};
struct BuiltinValueFacts {u32 present;u32 cpu;u64 count;u32 function;u32 low_known;u32 high_known;u32 low_uniform;u32 high_uniform;};
enum BuiltinValueNeed:u32 {Type=0;Bitcast=1;Math=2;Matrix=3;Geometry=4;Values=5;Empty=6;Unknown=7;Constructor=8;InvokeBitcast=9;InvokeMath=10;InvokeMatrix=11;InvokeGeometry=12;BadFunctionTarget=13;BadAddressTarget=14;BadFunctionCount=15;BadHandleCount=16;BadAddressCount=17;BadClampCount=18;Pop=19;FunctionKind=20;BadFunctionKind=21;FunctionToAddress=22;RequireU64=23;HandleLow=24;HandleHigh=25;HandlePackage=26;RequireAddress=27;RawToAddress=28;AddressToBits=29;ClampMax=30;ClampMin=31;Complete=32;};
struct BuiltinValueStep {BuiltinValueCursor cursor;BuiltinValueNeed need;u32 flags;};
BuiltinValueCursor impl_builtin_value_start(address bytes,u64 length) on cpu;
BuiltinValueStep impl_builtin_value_step(BuiltinValueCursor cursor,BuiltinValueFacts facts,address bytes,u64 length) on cpu;
struct FunctionFromAddressCursor {u32 phase;};
struct FunctionFromAddressFacts {u32 cpu;u32 explicit_type;u64 count;u32 function;u32 present;};
enum FunctionFromAddressNeed:u32 {BadTarget=0;BadArguments=1;Type=2;BadSignature=3;Argument=4;Empty=5;RequireAddress=6;Retype=7;Complete=8;};
struct FunctionFromAddressStep {FunctionFromAddressCursor cursor;FunctionFromAddressNeed need;};
FunctionFromAddressStep impl_function_from_address_step(FunctionFromAddressCursor cursor,FunctionFromAddressFacts facts) on cpu;
struct BuiltinCallCursor {u32 phase;CollectiveForm collective;usize index;};
struct BuiltinCallFacts {u32 present;u32 record;u32 in_function;usize count;};
enum BuiltinCallNeed:u32 {CFunction=0;ResultContext=1;Transfer=2;Println=3;TextureSample=4;Append=5;TileCollective=6;TilePublish=7;TileInput=8;Subgroup=9;SubgroupResult=10;RayQueryAny=11;UnsafeRead=12;Ordinal=13;IndexScope=14;Index=15;Unsupported=16;AtomicStore=17;Atomic=18;TileBarrier=19;RecordValues=20;RecordLookup=21;RecordExpression=22;AddressOf=23;Values=24;Argument=25;ArgumentValue=26;Empty=27;ArgumentsComplete=28;RayQueryClosest=29;};
struct BuiltinCallStep {BuiltinCallCursor cursor;BuiltinCallNeed need;AtomicBuiltin atomic;};
BuiltinCallStep impl_builtin_call_step(BuiltinCallCursor cursor,BuiltinCallFacts facts,address bytes,usize length) on cpu;
enum AtomicLocation:u32 {Invalid=0;Parameter=1;Data=2;Tile=3;Array=4;Reference=5;Application=6;};
struct AtomicTargetPlan {AtomicLocation location;u32 reference_effect;};
AtomicTargetPlan impl_atomic_target(u32 kind,u32 access,u32 indexed) on cpu;
bool impl_atomic_scalar_supported(u32 scalar) on cpu;
enum AtomicArity:u32 {Valid=0;Store=1;Other=2;};
enum AtomicInputs:u32 {Load=0;Store=1;Update=2;Compare=3;};
struct AtomicOperationPlan {AtomicArity arity;AtomicInputs inputs;u32 proof_value;u32 result;};
AtomicOperationPlan impl_atomic_operation_plan(AtomicBuiltin builtin,usize count) on cpu;
SubgroupBuiltin impl_source_subgroup_name(address bytes,usize length) on cpu;
enum SubgroupInput:u32 { None=0; Operand=1; Pair=2; BadTarget=3; BadArity=4; };
SubgroupInput impl_subgroup_input(SubgroupBuiltin builtin,usize count,bool gpu) on cpu;
void impl_subgroup_emit(address operands,usize count,address context,
    cfn<void,address,usize,usize,bool> emit) on cpu requires nonzero(emit);
