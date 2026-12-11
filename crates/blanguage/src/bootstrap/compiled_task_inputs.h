module bootstrap.compiled_task_inputs;
import bootstrap.names;
import bootstrap.fact_key;
import bootstrap.ordered_tree;

struct SnapshotOperand { OperandKey value; u32 present; };
struct TaskSnapshotRow { NameBytes name; address type; address words; usize count; };
struct TaskSnapshotInput { NameBytes key; address value; address type; usize components; u32 literal; };
extern "C" void capture_task_snapshots(address snapshots,usize clauses,address context,
    cfn<void,address,usize,address,cfn<void,address,NameBytes>> roots_callback,
    cfn<TaskSnapshotInput,address> next,cfn<SnapshotOperand,address,usize,u32> word,
    cfn<address,address> keep_type,cfn<void,address> drop_type) on cpu
    requires nonzero(roots_callback) requires nonzero(next) requires nonzero(word)
    requires nonzero(keep_type) requires nonzero(drop_type);
extern "C" void insert_task_snapshot(address snapshots,TaskSnapshotRow row,cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type);
extern "C" void clone_task_snapshots(address snapshots,address copy,cfn<address,address> retain_type) on cpu
    requires nonzero(retain_type);
extern "C" void clear_task_snapshots(address snapshots,cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type);
extern "C" FactCursor task_snapshot_cursor(address snapshots) on cpu;
extern "C" address next_task_snapshot(address snapshots,address cursor) on cpu;
extern "C" void write_task_snapshots(address snapshots,address output,
    cfn<void,address,address> write_ty,cfn<void,address,address> write_operand,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_ty) requires nonzero(write_operand) requires nonzero(append);

address task_snapshot_word(address row,usize index) on cpu;

extern "C" usize worker_parameter_start(u32 frame, NameBytes first) on cpu;
