module bootstrap.source_writes_core;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.c_function;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.condition_evaluation;
import bootstrap.source_call;

enum WritePath:u32 { Direct=0; WhenTrue=1; WhenFalse=2; Unknown=3; TrueMoves=4; FalseMoves=5; Range=6; Elements=7; Loop=8; };
enum Truth:u32 { Absent=0; Conditional=1; False=2; True=3; };
enum Capture:u32 { Discard=0; Control=1; Right=2; };
enum ExpressionAction:u32 { Finish=0; Visit=1; Name=2; Comparison=3; Call=4; Resource=5; Move=6; };
struct ExpressionCursor {
    u32 phase; u64 argument; Capture capture;
    EvaluatedCondition control; EvaluatedCondition right;
};
struct ExpressionStep {
    ExpressionAction action;
    ExprRef child;
    Access access;
    WritePath path;
    EvaluatedCondition condition;
};
struct ExpressionBindings { address uses; cfn<u32,address,NameBytes> ensures memory(read) mutable_name; };
struct LoopStorage { address data; usize count; usize capacity; };

extern "C" void impl_drop_loop_storage(inout LoopStorage storage) on cpu;
void reserve_loop_rows(inout LoopStorage storage, usize count, usize width) on cpu requires nonzero(width);
address append_loop_row(inout LoopStorage storage, usize width) on cpu requires nonzero(width);
void push_effect_binding(inout LoopStorage rows,StatementBinding row) on cpu;
Optional<ExprRef> immutable_effect_initializer(EffectBindingTable locals,usize index,NameBytes name,
    ExpressionBindings uses) on cpu requires nonzero(uses.mutable_name);
address at(address base, u64 offset) on cpu;
u64 member(StorageView storage, Slice list, u64 index) on cpu;
NameBytes source_text(StorageView storage, bootstrap.ast_storage::Text text) on cpu;
ExpressionStep expression_result(ExpressionAction kind) on cpu;
ExpressionStep action(inout ExpressionCursor cursor,u32 phase,ExpressionAction kind) on cpu;
ExpressionStep visit(inout ExpressionCursor cursor,u32 phase,ExprRef child,Access access,WritePath path) on cpu;
address empty_write_clause() on cpu;
EvaluatedCondition literal_write_condition(bool truth) on cpu;
EvaluatedCondition retained_write_condition(address predicate) on cpu;
EvaluatedCondition combine_write_conditions(EvaluatedCondition a, EvaluatedCondition b, bool any) on cpu;
StatementBinding parallel_scope_binding(bootstrap.ast_storage::Text name, bootstrap.ast_storage::Text dataset) on cpu;
extern "C" bool impl_numeric_loop_control(StorageView storage, Slice body, u32 seek) on cpu;
extern "C" void impl_release_write_condition(read EvaluatedCondition value) on cpu;
