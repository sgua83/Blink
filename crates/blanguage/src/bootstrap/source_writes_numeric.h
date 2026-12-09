module bootstrap.source_writes_numeric;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.c_function;
import bootstrap.integer_ranges;
import bootstrap.names;
import bootstrap.condition_evaluation;
import bootstrap.source_call;
import bootstrap.numeric_literal;
import bootstrap.source_writes_core;

enum NumericKind:u32 { Missing=0; Unknown=1; Ordered=2; Assign=3; Reflect=4; Shift=5; };
struct NumericTransfer {
    NumericKind kind;
    u32 flags;
    bootstrap.integer_ranges::IntegerWide low;
    bootstrap.integer_ranges::IntegerWide high;
    bootstrap.integer_ranges::IntegerWide least;
    bootstrap.integer_ranges::IntegerWide most;
};
enum NumericProofAction:u32 { None=0; Left=1; Right=2; Join=3; Retain=4; Shift=5; Reflect=6; };
struct NumericCombination { NumericTransfer effect; NumericProofAction proof; };
struct NumericRange { u32 lower; u32 upper; };
struct NumericIterations { u32 present; u64 count; };
struct NumericRanges { u32 present; NumericRange body; NumericRange header; };
struct NumericRetention { u32 flags; NumericProofAction proof; };
struct NumericBounds { NumericRanges ranges; NumericRetention retention; };
enum NumericLimitUse:u32 { Repeat=0; Write=1; };
enum NumericCandidateKind:u32 { Finish=0; Local=1; Ambient=2; };
struct NumericCandidate {
    NumericCandidateKind kind;
    usize index;
    NameBytes name;
    address owner;
    ExprRef initializer;
    Slice prefix;
};
struct NumericAmbient { u32 present; NameBytes name; address owner; u32 ordinal; u32 located; };
struct NumericCandidateHost {
    EffectBindingTable locals;
    address environment;
    cfn<NumericAmbient,address> ambient;
};
struct NumericWriteBound { NameBytes name; NumericTransfer transfer; NumericRange input; };
struct NumericWriteSet { LoopStorage rows; NumericIterations limit; };
enum NumericPreparationNeed:u32 { Next=0; Type=1; Initializer=2; Entry=3; Before=4; Guard=5; Body=6; Complete=7; };
struct NumericPreparation {
    usize next;
    NumericPreparationNeed need;
    NumericCandidate candidate;
    NumericRange input;
    NumericRange guard;
};
struct NumericPreparationResult { u32 present; NumericTransfer transfer; NumericRange range; };
NumericPreparationNeed impl_prepare_numeric_write(inout NumericPreparation cursor,inout NumericWriteSet writes,
    read NumericPreparationResult result,u32 ambient_live,NumericCandidateHost host) on cpu
    requires nonzero(host.ambient);
enum NumericWriteSelectionKind:u32 { None=0; Never=1; Guard=2; Range=3; };
struct NumericWriteSelection { NumericWriteSelectionKind kind; NumericRange range; };
NumericTransfer impl_numeric_shift(u32 amount, u32 subtract) on cpu;
bool impl_numeric_identity(NumericTransfer effect) on cpu;
bool impl_numeric_zero_delta(NumericTransfer effect) on cpu;
NumericCombination impl_numeric_then(NumericTransfer left, NumericTransfer right) on cpu;
NumericCombination impl_numeric_join(NumericTransfer left, NumericTransfer right) on cpu;
NumericTransfer impl_numeric_nested_order(NumericTransfer effect, NumericRange guard, NumericRange assigned) on cpu;
NumericIterations impl_numeric_loop_limit(NumericIterations limit, NumericTransfer effect,
    NumericRange input, NumericRange guard, NumericLimitUse consumer) on cpu;
NumericBounds impl_numeric_loop_bounds(NumericTransfer effect, NumericRange input,
    NumericRange guard, NumericIterations limit) on cpu;
NumericWriteSelection impl_numeric_write_selection(read NumericWriteSet writes,
    bootstrap.c_function::Text name, address guard) on cpu;
EvaluatedCondition impl_numeric_write_condition(NumericWriteSelection selection, address guard,
    NumericTransfer observed) on cpu;
bool impl_numeric_contains_expression(SignatureNode root, SignatureNode selected) on cpu;
bool impl_numeric_contains_statement(SignatureNode root, SignatureNode selected) on cpu;
enum NumericPathAction:u32 { Next=0; Stop=1; Expression=2; Target=3; Assignment=4; Condition=5;
    Yes=6; No=7; Arm=8; Reenter=9; Nested=10; NestedPoint=11; ObserveLoop=12; Finish=13; };
struct NumericPathCursor { u64 index; u64 arm; u32 phase; u32 child_binding; };
struct NumericPathStep {
    NumericPathCursor cursor;
    NumericPathAction action;
    StmtRef statement;
    ExprRef value;
    Slice body;
    u32 observe;
};
NumericPathStep impl_numeric_path_step(StorageView storage, Slice block, NumericPathCursor cursor,
    Truth truth, u32 reaches, Optional<SignatureNode> point,inout LoopStorage locals,usize outer) on cpu;
enum NumericRhsAction:u32 { Unknown=0; Preserve=1; Relative=2; Shift=3; Subtract=4; Reflect=5; Value=6; Resize=7; Length=8; };
struct NumericRhsStep { u32 phase; NumericRhsAction action; ExprRef value; };
NumericRhsStep impl_numeric_rhs_step(SignatureNode source, u32 phase, u32 accepted, u32 length, u32 same_name) on cpu;
