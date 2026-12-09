module bootstrap.operator_types_values;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.scalar_fold;
import bootstrap.operator_types_core;

enum ConstructFact:u32 { CFunction=0; Address=1; Handle=2; Variants=3; Enumeration=4; Array=5; Matrix=6; Views=7; Fields=8; Width=9; };
enum ConstructStatus:u32 {
    Valid=0; CFunctionTarget=1; CFunctionInput=2; AddressTarget=3; AddressInput=4;
    HandleTarget=5; HandleInput=6; Variants=7; Enumeration=8; Array=9; Matrix=10;
    Views=11; MatrixInput=12; Components=13; MatrixComponents=14;
};
struct ConstructQueries {
    address context;
    cfn<usize,address,usize,ConstructFact> ensures memory(read) fact;
    cfn<u32,address,usize> ensures memory(read) same;
    cfn<u32,address> ensures memory(read) scalar_identity;
};
enum ConstructArgument:u32 { Append=0; ReplaceProof=1; Matrix=2; Diagonal=3; };
enum ConstructComponent:u32 { Project=0; Diagonal=1; Zero=2; };
struct ConstructEmitter {
    address context;
    cfn<usize,address,u32,ConstructArgument> argument;
    cfn<void,address,ConstructComponent,usize,u32> component;
    cfn<void,address,usize> splat;
};
enum ConstructControl:u32 {Zero=0;Identity=1;Enumeration=2;Begin=3;};
struct ConstructHost {
    ConstructQueries queries;
    ConstructEmitter emitter;
    cfn<u32,address,usize> ensures memory(read) uniform;
    cfn<void,address,ConstructControl,usize,u32> action;
};
ConstructStatus impl_construct_value(Operand target,usize count,ConstructHost host) on cpu
    requires nonzero(host.queries.fact) requires nonzero(host.queries.same) requires nonzero(host.queries.scalar_identity)
    requires nonzero(host.emitter.argument) requires nonzero(host.emitter.component) requires nonzero(host.emitter.splat)
    requires nonzero(host.uniform) requires nonzero(host.action);
struct BitcastSignature { u32 present; u32 source; u32 target; usize maximum; };
enum BitcastStatus:u32 { Valid=0; Arity=1; Type=2; };
struct BitcastPlan { BitcastStatus status; u32 source; u32 target; usize width; };
BitcastSignature impl_source_bitcast(address bytes,usize length) on cpu;
BitcastPlan impl_bitcast_plan(BitcastSignature signature,usize count,address context,
    cfn<usize,address> ensures memory(read) width,
    cfn<u32,address,u32,usize> ensures memory(read) builtin) on cpu requires nonzero(width) requires nonzero(builtin);
enum ConversionMode:u32 { Numeric=0; Bitcast=1; };
enum ConversionSource:u32 { Type=0; Register=1; };
enum ConversionAction:u32 {
    DiscardConstants=0; CastProof=1; BitcastProof=2; ConstantValue=3;
    CastOrigin=4; BitcastOrigin=5; Reuse=6; Cast=7; Bitcast=8; ConstantBitcast=9; BeginConstants=10;
};
enum ConversionOutcome:u32 { Registers=0; Constant=1; };
struct ConversionInput {
    ConversionMode mode; u32 target; usize types; usize registers;
    address constants; usize constant_count; u32 constant_present;
};
struct ConversionEmitter {
    address context;
    cfn<u32,address,usize,ConversionSource> ensures memory(read) source;
    cfn<void,address,u64> constant;
    cfn<usize,address,ConversionAction,usize> action;
};
ConversionOutcome impl_convert_value(ConversionInput input,ConversionEmitter emitter) on cpu
    requires nonzero(emitter.source) requires nonzero(emitter.constant) requires nonzero(emitter.action);
enum MathPath:u32 { Floating=0; Minimum=1; Maximum=2; };
enum MathPreparationStatus:u32 {Valid=0;Arity=1;Type=2;};
struct MathPreparation { MathPreparationStatus status; MathPath path; u32 pair; };
MathPreparation impl_prepare_math(usize arity,u32 extremum,usize count,MathQueries queries) on cpu
    requires nonzero(queries.numeric) requires nonzero(queries.scalar);
MathShape impl_math_shape(MathPath path,usize count,MathQueries queries) on cpu
    requires nonzero(queries.scalar) requires nonzero(queries.width);
enum MathAction:u32 {
    IntegerProof=0; IntegerConstant=1; KnownOrigin=2; CompareMinimum=3; CompareMaximum=4;
    Select=5; FloatBegin=6; FloatInput=7; FloatEnd=8; FloatingProof=9; InputPreserve=10; ResultPreserve=11;
};
struct MathValueFacts { usize width; u32 literal; u32 uniform; };
struct MathStep { MathAction action; usize component; usize left; usize right; u32 float_preserve; };
struct MathEmitter {
    address context;
    cfn<MathValueFacts,address,usize> ensures memory(read) value;
    cfn<usize,address,MathStep> action;
};
struct MathOutcome { u32 constant; u32 literal; u32 uniform; };
MathOutcome impl_expand_math(MathPath path,u32 operation,usize count,usize width,MathEmitter emitter) on cpu
    requires nonzero(emitter.value) requires nonzero(emitter.action);
enum ValueUnaryAction:u32 { BeginConstants=0; Proof=1; ConstantValue=2; Origin=3; Emit=4; };
enum ValueUnaryOutcome:u32 { Registers=0; Constant=1; };
struct ValueUnaryInput { u32 operation; u32 scalar; usize registers; address constants; usize constant_count; u32 constant_present; };
struct ValueUnaryEmitter {
    address context;
    cfn<void,address,u64> constant;
    cfn<usize,address,ValueUnaryAction,usize> action;
};
ValueUnaryOutcome impl_expand_unary_value(ValueUnaryInput input,ValueUnaryEmitter emitter) on cpu
    requires nonzero(emitter.constant) requires nonzero(emitter.action);
struct BinaryWords { address constants; usize constant_count; usize registers; u32 constant_present; };
struct ValueBinaryInput {
    usize count; u32 scalar; u32 operation; u32 comparison; u32 remainder;
    BinaryWords left; BinaryWords right; usize divisor_count; u32 divisors_present;
};
struct ValueDivisor { u32 constant; u64 bits; };
enum ValueBinaryAction:u32 {
    BeginConstants=0; DiscardConstants=1; ArithmeticProof=2; ComparisonProof=3;
    KnownComparison=4; FoldConstantValue=5; KnownConstantValue=6;
    ConstantOrigin=7; KnownOrigin=8; Binary=9; Quotient=10; Remainder=11;
    Negate=12; Zero=13; PreserveFloat=14; FinishRegisters=15; ObserveInteger=16;
};
enum ValueBinaryOutcome:u32 { Registers=0; Constant=1; };
struct ValueBinaryStep { ValueBinaryAction action; usize component; usize left; usize right; usize divisor; };
struct ValueBinaryEmitter {
    address context;
    cfn<ValueDivisor,address,usize> ensures memory(read) divisor;
    cfn<void,address,u64> constant;
    cfn<usize,address,ValueBinaryStep> action;
};
ValueBinaryOutcome impl_expand_binary_value(ValueBinaryInput input,ValueBinaryEmitter emitter) on cpu
    requires nonzero(emitter.divisor)
    requires nonzero(emitter.constant) requires nonzero(emitter.action);
enum SourceBinaryAction:u32 {
    Identity=0; Handle=1; HandleLeft=2; HandleRight=3; DifferenceWithZero=4; Matrix=5;
    CastLeft=6; CastRight=7; IntegerDivisors=8; PendingDivisors=9;
    DeferredDivisors=10; MissingDivisors=11; Numeric=12;
};
enum SourceBinaryToken:u32 { Original=0; Xor=1; Or=2; };
struct SourceBinaryInput { Plan plan; u32 division; u32 left_literal; u32 right_literal; };
struct SourceBinaryEmitter {
    address context;
    cfn<u32,address,SourceBinaryAction,u32> action;
    cfn<u32,address,SourceBinaryToken> reenter;
};
u32 impl_lower_source_binary(SourceBinaryInput input,SourceBinaryEmitter emitter) on cpu
    requires nonzero(emitter.action) requires nonzero(emitter.reenter);
struct WordComponent { u32 scalar; u32 offset; };
struct WordConstants { u64 left; u64 right; u32 left_present; u32 right_present; };
struct WordInput { usize components; u32 offset; u32 target; };
enum WordOperation:u32 { ShiftRight=0; And=1; ShiftLeft=2; Or=3; };
enum WordAction:u32 {
    BeginComponent=0; Bitcast=1; Cast=2; CastKeepProof=3; Project=4; RightConstant=5;
    TakeJoined=6; Emit=7; Accumulate=8; TakeAccumulated=9; Zero=10; FinalComponent=11;
    NonzeroBytes=12; MarkNonzero=13;
};
struct WordStep { WordAction action; usize index; u32 scalar; WordOperation operation; u32 present; u64 bits; };
struct WordEmitter {
    address context;
    cfn<WordComponent,address,usize> ensures memory(read) component;
    cfn<WordConstants,address> ensures memory(read) known;
    cfn<u32,address,WordStep> action;
};
void impl_lower_variant_component(u32 source,u32 target,usize index,WordEmitter emitter) on cpu
    requires nonzero(emitter.action);
void impl_lower_variant_word(WordInput input,WordEmitter emitter) on cpu
    requires nonzero(emitter.component) requires nonzero(emitter.known) requires nonzero(emitter.action);
struct VariantInput { usize components; u32 offset; u32 payload; u32 unit; u32 scalar; u64 discriminant; };
enum VariantSide:u32 { Storage=0; Payload=1; Selected=2; };
struct VariantField { u32 scalar; u32 offset; };
struct VariantWord { u64 bits; u32 constant; };
struct VariantView { usize component; u32 present; };
enum VariantAction:u32 {
    InitializeBuild=0; Tag=1; StoreBuild=2; PayloadFacts=3; RetainBuild=4; StartActive=5;
    AddActive=6; Inactive=7; EndActive=8; InitializeRead=9; StoreRead=10; Borrow=11;
    FinishRead=12; ExpectedTag=13; CompareTag=14; ZeroBuild=15;
};
struct VariantStep { VariantAction action; usize component; usize other; u32 scalar; u32 offset; u32 known; u64 bits; };
struct VariantEmitter {
    address context;
    cfn<VariantField,address,VariantSide,usize> ensures memory(read) field;
    cfn<VariantWord,address,u32,u32> load;
    cfn<void,address,VariantSide> views;
    cfn<VariantView,address> next;
    cfn<u32,address,usize> ensures memory(read) active;
    cfn<void,address,VariantStep> action;
};
void impl_build_variant_value(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.field) requires nonzero(emitter.load) requires nonzero(emitter.views)
    requires nonzero(emitter.next) requires nonzero(emitter.active) requires nonzero(emitter.action);
void impl_read_variant_payload(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.field) requires nonzero(emitter.load) requires nonzero(emitter.views)
    requires nonzero(emitter.next) requires nonzero(emitter.action);
void impl_test_variant_tag(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.load) requires nonzero(emitter.action);
