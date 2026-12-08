module bootstrap.return_exit;
import codec.ir_dataflow;

enum Statement:u32 {NoContext=0;VoidValue=1;EmptyValue=2;BadNever=3;Finish=4;Value=5;Dataset=6;Never=7;};
enum Evaluation:u32 {Complete=0;Check=1;MissingValue=2;MissingDataset=3;BadNever=4;};
enum ReturnedKind:u32 {Unit=0;Value=1;Dataset=2;Owned=3;End=4;};
extern "C" Statement statement_form(u32 context,u32 expected,u32 expression) on cpu;
extern "C" Evaluation statement_evaluation(Statement form,u32 continuing,u32 present,u32 kind) on cpu;

enum OutputKind:u32 {End=0;Dataset=1;GuardedDataset=2;Element=3;GuardedValue=4;Value=5;};
struct ParameterFacts {u32 dataset;u32 tile;u32 writable;u32 write;u32 binding;u32 declared;};
struct OutputSelection {usize index;OutputKind kind;u32 guarded;};
extern "C" OutputSelection select_output(address context,usize index,usize count,cfn<ParameterFacts,address,usize> describe) on cpu
    requires nonzero(describe);
struct GuardHost {cfn<u32,address> advance;cfn<u32,address> initialized;cfn<u32,address> defer;};
extern "C" u32 check_element_guards(address context,usize count,GuardHost host) on cpu
    requires nonzero(host.advance) requires nonzero(host.initialized) requires nonzero(host.defer);

enum CheckPass:u32 {Own=0;View=1;};
extern "C" u32 check_outputs(address context,CheckPass phase,cfn<ReturnedKind,address> next,cfn<u32,address,ReturnedKind> visit) on cpu
    requires nonzero(next) requires nonzero(visit);
extern "C" u32 project_initialization(u32 dataset,u32 write,u32 application) on cpu;
extern "C" u32 keep_temporary(u32 temporary,u32 owner,u32 may_own) on cpu;
extern "C" u32 hold_return(u32 kind) on cpu;
extern "C" void write_function_exit(address context,address scratch,Span slots,usize registers,address value,
    cfn<void,address,address> emit,cfn<usize,address,usize> reg) on cpu requires nonzero(emit) requires nonzero(reg);


struct ExitRows {address data;usize first;usize count;usize capacity;};
extern "C" void exit_push(inout ExitRows rows,address source,usize stride) on cpu requires nonzero(stride);
extern "C" void exit_select(inout ExitRows rows,usize first,usize yes_end,u32 truth,usize stride,cfn<void,address> drop_row) on cpu
    requires nonzero(drop_row);
extern "C" u32 exit_take(inout ExitRows rows,address target,usize stride) on cpu;
extern "C" void exit_release(inout ExitRows rows,usize stride,cfn<void,address> drop_row) on cpu
    requires nonzero(drop_row);

struct BodyCode {
    NativeEmitter code;
    Span body;
    address storage;
    Host ir;
    cfn<void,address,address> take;
    cfn<void,address,address,u32> append;
};
extern "C" void publish_body_code(BodyCode body,u32 scoped) on cpu
    requires nonzero(body.ir.inspect) requires nonzero(body.code.emit)
    requires nonzero(body.take) requires nonzero(body.append);
extern "C" usize load_exit_slot(NativeEmitter code,u8 scalar,usize slot) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);

struct SelectionResultInput { u32 truth; u32 uniform; usize condition; };
struct SelectionStorage {
    u32 yes; u32 no; usize yes_regs; usize no_regs; u32 yes_uniform; u32 no_uniform;
};
struct SelectionLayout { Span slots; usize components; };
enum SelectionAction:u32 {
    Known=0; BeginPaths=1; Aliases=2; Path=3; CommonProof=4; CaptureProof=5; Join=6; Take=7; Finish=8;
};
struct SelectionHost {
    address context; NativeEmitter code; NativeBlocks blocks;
    cfn<SelectionStorage,address> storage;
    cfn<SelectionLayout,address> layout;
    cfn<usize,address,u32,usize> operand;
    cfn<u8,address,usize> scalar;
    cfn<void,address,u32,address> append;
    cfn<void,address,usize> result;
    cfn<void,address,SelectionAction,u32> action;
};
extern "C" void selection_result(SelectionResultInput input, SelectionHost host) on cpu
    requires nonzero(host.code.reg) requires nonzero(host.code.emit) requires nonzero(host.blocks.take)
    requires nonzero(host.storage) requires nonzero(host.layout) requires nonzero(host.operand)
    requires nonzero(host.scalar) requires nonzero(host.append) requires nonzero(host.result)
    requires nonzero(host.action);

struct TaskOriginInput { usize register; usize index; usize slot; usize active; u32 open; };
struct TaskOriginSource { address source; address path; u32 active; usize input; };
struct TaskOriginGuard { u32 present; usize register; };
struct TaskOriginHost {
    address context;
    cfn<u32,address,usize> input;
    cfn<TaskOriginSource,address,u32> next;
    cfn<TaskOriginGuard,address,address> guard;
    cfn<void,address,address,address,usize> bind;
    cfn<void,address,usize,u32,usize> store;
};
extern "C" usize task_origin_index(NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);
extern "C" void task_return_origin(NativeEmitter code, TaskOriginInput input, TaskOriginHost host) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(host.input)
    requires nonzero(host.next) requires nonzero(host.guard) requires nonzero(host.bind)
    requires nonzero(host.store);
