module bootstrap.operator_types_values;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.scalar_fold;
import bootstrap.operator_types_core;

enum ConstructStatus:u32 {
    Valid=0; CFunctionTarget=1; CFunctionInput=2; AddressTarget=3; AddressInput=4;
    HandleTarget=5; HandleInput=6; Variants=7; Enumeration=8; Array=9; Matrix=10;
    Views=11; MatrixInput=12; Components=13; MatrixComponents=14;
};
struct ConstructArg { Operand operand; usize width; u32 same; u32 scalar_identity; u32 uniform; };
enum ConstructArgument:u32 { Append=0; ReplaceProof=1; Matrix=2; Diagonal=3; };
enum ConstructComponent:u32 { Project=0; Diagonal=1; Zero=2; };
enum ConstructControl:u32 { Zero=0; Identity=1; Enumeration=2; Begin=3; Argument=4; Component=5; Splat=6; };
struct ConstructStep { usize size; ConstructControl control; u32 value; u32 mode; };
ConstructStatus impl_construct_value(Operand target,address args,usize count,address context,
    cfn<usize,address,ConstructStep> step) on cpu requires nonzero(step);

struct BitcastSignature { u32 present; u32 source; u32 target; usize maximum; };
enum BitcastStatus:u32 { Valid=0; Arity=1; Type=2; };
struct BitcastPlan { BitcastStatus status; u32 source; u32 target; usize width; };
BitcastSignature impl_source_bitcast(address bytes,usize length) on cpu;
BitcastPlan impl_bitcast_plan(BitcastSignature signature,usize count,Operand input,usize width) on cpu;

enum ConversionMode:u32 { Numeric=0; Bitcast=1; };
enum ConversionAction:u32 {
    DiscardConstants=0; CastProof=1; BitcastProof=2; ConstantValue=3;
    CastOrigin=4; BitcastOrigin=5; Reuse=6; Cast=7; Bitcast=8; ConstantBitcast=9;
    BeginConstants=10; PushConstant=11;
};
enum ConversionOutcome:u32 { Registers=0; Constant=1; };
struct ConversionInput {
    ConversionMode mode; u32 target; ComponentSlice components; address register_scalars;
    usize registers; address constants; usize constant_count; u32 constant_present;
};
ConversionOutcome impl_convert_value(ConversionInput input,address context,
    cfn<usize,address,ConversionAction,usize,u64> action) on cpu requires nonzero(action);

enum MathPath:u32 { Floating=0; Minimum=1; Maximum=2; };
enum MathPreparationStatus:u32 {Valid=0;Arity=1;Type=2;};
struct MathPreparation { MathPreparationStatus status; MathPath path; u32 pair; };
MathPreparation impl_prepare_math(usize arity,u32 extremum,address args,usize count) on cpu;
MathShape impl_math_shape(MathPath path,address args,usize count) on cpu;
enum MathAction:u32 {
    IntegerProof=0; IntegerConstant=1; KnownOrigin=2; CompareMinimum=3; CompareMaximum=4;
    Select=5; FloatBegin=6; FloatInput=7; FloatEnd=8; FloatingProof=9; InputPreserve=10; ResultPreserve=11;
};
struct MathStep { MathAction action; usize component; usize left; usize right; u32 float_preserve; };
struct MathOutcome { u32 constant; u32 literal; u32 uniform; };
MathOutcome impl_expand_math(MathPath path,u32 operation,address args,usize count,usize width,
    address context,cfn<usize,address,MathStep> action) on cpu requires nonzero(action);

enum ValueUnaryAction:u32 { BeginConstants=0; Proof=1; ConstantValue=2; Origin=3; Emit=4; PushConstant=5; };
enum ValueUnaryOutcome:u32 { Registers=0; Constant=1; };
struct ValueUnaryInput { u32 operation; u32 scalar; usize registers; address constants; usize constant_count; u32 constant_present; };
ValueUnaryOutcome impl_expand_unary_value(ValueUnaryInput input,address context,
    cfn<usize,address,ValueUnaryAction,usize,u64> action) on cpu requires nonzero(action);

struct BinaryWords { address constants; usize constant_count; usize registers; u32 constant_present; };
struct ValueBinaryInput {
    usize count; u32 scalar; u32 operation; u32 comparison; u32 remainder;
    BinaryWords left; BinaryWords right; address divisors; usize divisor_count; u32 divisors_present;
};
enum ValueBinaryAction:u32 {
    BeginConstants=0; DiscardConstants=1; ArithmeticProof=2; ComparisonProof=3;
    KnownComparison=4; FoldConstantValue=5; KnownConstantValue=6;
    ConstantOrigin=7; KnownOrigin=8; Binary=9; Quotient=10; Remainder=11;
    Negate=12; Zero=13; PreserveFloat=14; FinishRegisters=15; ObserveInteger=16;
    PushConstant=17;
};
enum ValueBinaryOutcome:u32 { Registers=0; Constant=1; };
struct ValueBinaryStep { ValueBinaryAction action; usize component; usize left; usize right; usize divisor; u64 bits; };
ValueBinaryOutcome impl_expand_binary_value(ValueBinaryInput input,address context,
    cfn<usize,address,ValueBinaryStep> action) on cpu requires nonzero(action);

enum SourceBinaryAction:u32 {
    Identity=0; Handle=1; HandleLeft=2; HandleRight=3; DifferenceWithZero=4; Matrix=5;
    CastLeft=6; CastRight=7; IntegerDivisors=8; PendingDivisors=9;
    DeferredDivisors=10; MissingDivisors=11; Numeric=12; Reenter=13;
};
struct SourceBinaryInput { Plan plan; u32 division; u32 left_literal; u32 right_literal; };
u32 impl_lower_source_binary(SourceBinaryInput input,address context,
    cfn<u32,address,SourceBinaryAction,u32> action) on cpu requires nonzero(action);

struct WordConstants { u64 left; u64 right; u32 left_present; u32 right_present; };
struct WordInput { ComponentSlice components; u32 offset; u32 target; };
enum WordOperation:u32 { ShiftRight=0; And=1; ShiftLeft=2; Or=3; };
enum WordAction:u32 {
    BeginComponent=0; Bitcast=1; Cast=2; CastKeepProof=3; Project=4; RightConstant=5;
    TakeJoined=6; Emit=7; Accumulate=8; TakeAccumulated=9; Zero=10; FinalComponent=11;
    NonzeroBytes=12; MarkNonzero=13;
};
struct WordStep { WordAction action; usize index; u32 scalar; WordOperation operation; u32 present; u64 bits; };
void impl_lower_variant_component(u32 source,u32 target,usize index,address context,
    cfn<u32,address,WordStep> action) on cpu requires nonzero(action);
void impl_lower_variant_word(WordInput input,address context,
    cfn<WordConstants,address> ensures memory(read) known,
    cfn<u32,address,WordStep> action) on cpu requires nonzero(known) requires nonzero(action);

struct VariantInput {
    ComponentSlice storage; ComponentSlice payload; ComponentSlice selected;
    UsizeSlice storage_views; UsizeSlice payload_views; UsizeSlice selected_views;
    u32 offset; u32 has_payload; u32 unit; u32 scalar; u64 discriminant;
};
struct VariantWord { u64 bits; u32 constant; };
enum VariantAction:u32 {
    InitializeBuild=0; Tag=1; StoreBuild=2; PayloadFacts=3; RetainBuild=4; Inactive=5;
    InitializeRead=6; StoreRead=7; Borrow=8; FinishRead=9; ExpectedTag=10; CompareTag=11; ZeroBuild=12;
};
struct VariantStep { VariantAction action; usize component; usize other; u32 scalar; u32 offset; u32 known; u64 bits; };
void impl_build_variant_value(VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action);
void impl_read_variant_payload(VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action);
void impl_test_variant_tag(VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action);
