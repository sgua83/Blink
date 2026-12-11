module bootstrap.return_exit;
import codec.ir_dataflow;

enum Statement:u32 {NoContext=0;VoidValue=1;EmptyValue=2;BadNever=3;Finish=4;Value=5;Dataset=6;Never=7;};
enum Evaluation:u32 {Complete=0;Check=1;MissingValue=2;MissingDataset=3;BadNever=4;};
enum ReturnedKind:u32 {Unit=0;Value=1;Dataset=2;Owned=3;End=4;};
extern "C" Statement statement_form(u32 context,u32 expected,u32 expression) on cpu;
extern "C" Evaluation statement_evaluation(Statement form,u32 continuing,u32 present,u32 kind) on cpu;

enum OutputKind:u32 {End=0;Dataset=1;GuardedDataset=2;Element=3;GuardedValue=4;Value=5;};
struct ParameterFacts {u32 dataset;u32 tile;u32 writable;u32 write;u32 binding;u32 declared;};
struct OutputSelection {OutputKind kind;u32 guarded;};
extern "C" OutputSelection classify_output(ParameterFacts facts) on cpu;
extern "C" u32 check_element_guards(address context,usize count,
    cfn<u32,address> advance,cfn<u32,address> initialized,cfn<u32,address> defer) on cpu
    requires nonzero(advance) requires nonzero(initialized) requires nonzero(defer);

enum CheckPass:u32 {Own=0;View=1;};
extern "C" u32 output_selected(CheckPass phase,ReturnedKind kind) on cpu;
extern "C" u32 project_initialization(u32 dataset,u32 write,u32 application) on cpu;
extern "C" u32 keep_temporary(u32 temporary,u32 owner,u32 may_own) on cpu;
extern "C" u32 hold_return(u32 kind) on cpu;
extern "C" void write_function_exit(NativeEmitter code,Span slots,Span registers) on cpu requires nonzero(code.emit);


struct ExitRows {address data;usize first;usize count;usize capacity;};
extern "C" void exit_push(inout ExitRows rows,address source,usize stride) on cpu requires nonzero(stride);
extern "C" void exit_select(inout ExitRows rows,usize first,usize yes_end,u32 truth,usize stride,cfn<void,address> drop_row) on cpu
    requires nonzero(drop_row);
extern "C" u32 exit_take(inout ExitRows rows,address target,usize stride) on cpu;
extern "C" void exit_release(inout ExitRows rows,usize stride,cfn<void,address> drop_row) on cpu
    requires nonzero(drop_row);

enum BodyCodeAction:u32 {Append=0;AppendTrim=1;Scope=2;};
extern "C" BodyCodeAction body_code_action(Span body,Host ir,u32 scoped) on cpu
    requires nonzero(ir.inspect);
extern "C" usize load_exit_slot(NativeEmitter code,u8 scalar,usize slot) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);

enum SelectionOutcome:u32 { KnownYes=0; KnownNo=1; Empty=2; OnlyYes=3; OnlyNo=4; Both=5; };
struct SelectionResultPlan { SelectionOutcome outcome; u32 uniform; };
extern "C" SelectionResultPlan selection_result_plan(u32 truth, u32 uniform,
    u32 yes, u32 no, u32 yes_uniform, u32 no_uniform) on cpu;
extern "C" void selection_emit_branch(usize condition, NativeEmitter code, NativeBlocks blocks,
    Span slots, Span yes_regs, Span no_regs, Span components, address results,
    address append_context, cfn<void,address,u32,address> append) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(blocks.take)
    requires nonzero(append);

struct TaskOriginRow { u32 active; usize input; usize origin; };
struct TaskOriginGuard { u32 present; usize register; };
extern "C" usize task_origin_index(NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);
extern "C" usize task_return_origin(NativeEmitter code, usize register, usize active, u32 open,
    u32 all_params, address rows, usize count, address context,
    cfn<TaskOriginGuard,address,usize> guard_fn) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(guard_fn);
