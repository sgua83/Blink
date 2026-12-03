module bootstrap.return_exit;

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
extern "C" void write_exit_slots(address context,usize slots,usize registers,cfn<void,address,usize> store) on cpu
    requires nonzero(store);

struct ExitRows {address data;usize first;usize count;usize capacity;};
extern "C" void exit_push(inout ExitRows rows,address source,usize stride) on cpu requires nonzero(stride);
extern "C" void exit_select(inout ExitRows rows,usize first,usize yes_end,u32 truth,usize stride,cfn<void,address> drop_row) on cpu
    requires nonzero(drop_row);
extern "C" u32 exit_take(inout ExitRows rows,address target,usize stride) on cpu;
extern "C" void exit_release(inout ExitRows rows,usize stride,cfn<void,address> drop_row) on cpu
    requires nonzero(drop_row);
