module bootstrap.task_parameters;
import codec.type_layout;
import bootstrap.type_layout;
import bootstrap.names;
import bootstrap.fact_key;
import bootstrap.ordered_tree;

struct Input { address type; usize width; };
struct Slot { usize input; usize argument; usize parent; usize component; u32 nested; };
struct TaskSlots { address data; usize capacity; };
struct PlanLayout { usize stride; usize result; };
struct PlanCounts { usize input; usize rows; };
struct PlanHost {
    FieldHost fields;
    cfn<Input,address> next;
    cfn<TaskSlots,address,usize> grow;
    cfn<u32,address,address> same_type;
    cfn<void,address,address> initialize_type;
    cfn<u32,address,usize> word;
    cfn<address,address> result;
};
extern "C" PlanCounts plan_parameters(address output,address arguments,usize start,PlanLayout layout,PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.next) requires nonzero(host.grow)
    requires nonzero(host.same_type) requires nonzero(host.initialize_type)
    requires nonzero(host.word) requires nonzero(host.result);

struct ComponentHost {
    FieldHost fields;
    cfn<u32,address,usize> word;
    cfn<TaskSlots,address,usize> grow;
};
extern "C" usize task_components(address root,address output,ComponentHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.word) requires nonzero(host.grow);

struct WaitExtent { u32 size; u32 alignment; };
struct WaitInput { address type; usize components; u32 offset; WaitExtent extent; };
struct WaitWord { u32 offset; u8 scalar; };
struct WaitHost {
    cfn<WaitInput,address> next;
    cfn<WaitWord,address,usize> word;
    cfn<void,address,WaitWord> append;
};
extern "C" WaitExtent merge_wait_layout(address inputs,address output,WaitExtent original,WaitHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.word) requires nonzero(host.append);
extern "C" usize task_return_index(address components,usize count,usize component) on cpu;

struct CompletionFields { address type; usize count; };
extern "C" usize completion_word(CompletionFields fields,WaitWord word,cfn<WaitWord,address,usize> inspect) on cpu
    requires nonzero(inspect);
extern "C" usize project_completion_slots(CompletionFields output,address slots,CompletionFields input,
    u32 base,address projected,cfn<WaitWord,address,usize> inspect) on cpu requires nonzero(inspect);
extern "C" usize completion_return_index(usize result_count,address components,
    usize count,usize component) on cpu;
struct CompletionHeader { u32 size; u32 payload; };
extern "C" void initialize_completion(address slots,u32 status,CompletionHeader header,address context,
    cfn<void,address,usize,u32> store) on cpu requires nonzero(store);
struct CompletionReadHost {
    cfn<WaitWord,address,usize> inspect;
    cfn<usize,address,u8,usize> local;
    cfn<usize,address,u8,u32> indexed;
};
extern "C" void read_completion(CompletionFields fields,address slots,address registers,address context,
    CompletionReadHost host) on cpu requires nonzero(host.inspect) requires nonzero(host.local) requires nonzero(host.indexed);

enum PacketArgumentKind:u32 { End=0; Frame=1; Value=2; Position=3; };
enum PacketFieldMode:u32 { Value=0; Read=1; OwnedPosition=2; ReadDataset=3; WriteDataset=4; InOutDataset=5; };

struct PacketArgument {
    WaitExtent extent;
    PacketArgumentKind kind;
    PacketFieldMode mode;
    u32 owns_position;
};
struct PacketField { u32 offset; PacketFieldMode mode; usize ordinal; };
struct PacketHost {
    cfn<PacketArgument,address> next;
    cfn<void,address,PacketField> append;
};
extern "C" WaitExtent pack_task_arguments(address context,PacketHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.append);

enum LaunchArgumentKind:u32 { Frame=0; Other=1; Position=2; Dataset=3; };
struct LaunchArgument {
    usize parameter;
    LaunchArgumentKind kind;
    u32 writes;
    u32 replaces;
    u32 cleanup;
};
struct LaunchGuard { usize parameter; u32 applicable; };
struct LaunchOutput { usize argument; usize field; usize guard; };
struct LaunchOutputHost {
    cfn<LaunchArgument,address,usize> argument;
    cfn<LaunchGuard,address,usize> guard;
    cfn<void,address,LaunchOutput> append;
};
extern "C" void collect_launch_outputs(usize arguments,usize guards,address context,LaunchOutputHost host) on cpu
    requires nonzero(host.argument) requires nonzero(host.guard) requires nonzero(host.append);

struct LaunchReady { usize owners; u32 present; };
struct LaunchOutputSpace { u32 tail; u32 alignment; u32 width; };
struct LaunchOutputPlace { usize index; usize marker; u32 base; u32 guarded; };
struct LaunchOutputLayoutHost {
    cfn<LaunchReady,address,usize> inspect;
    cfn<void,address,LaunchOutputPlace> append;
};
extern "C" u64 layout_launch_outputs(LaunchOutputSpace space,usize count,address context,LaunchOutputLayoutHost host) on cpu
    requires nonzero(space.alignment) requires nonzero(host.inspect) requires nonzero(host.append);

struct SnapshotOperand { OperandKey value; u32 present; };
struct TaskSnapshotRow { NameBytes name; address type; address words; usize count; };
struct TaskSnapshotInput { NameBytes key; address value; address type; usize components; u32 literal; };
struct TaskSnapshotHost {
    cfn<void,address,usize,address,cfn<void,address,NameBytes>> roots;
    cfn<TaskSnapshotInput,address> next;
    cfn<SnapshotOperand,address,usize,u32> word;
    cfn<address,address> keep_type;
    cfn<void,address> drop_type;
};
extern "C" void capture_task_snapshots(address snapshots,usize clauses,address context,TaskSnapshotHost host) on cpu
    requires nonzero(host.roots) requires nonzero(host.next) requires nonzero(host.word)
    requires nonzero(host.keep_type) requires nonzero(host.drop_type);
extern "C" void insert_task_snapshot(address snapshots,TaskSnapshotRow row,cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type);
extern "C" void clone_task_snapshots(address snapshots,address copy,cfn<address,address> retain_type) on cpu
    requires nonzero(retain_type);
extern "C" void clear_task_snapshots(address snapshots,cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type);
extern "C" FactCursor task_snapshot_cursor(address snapshots) on cpu;
extern "C" address next_task_snapshot(address snapshots,address cursor) on cpu;
enum TaskSnapshotNames:u32 { Output=0; Parameter=1; };
extern "C" void bind_task_snapshot_names(address snapshots,address bindings,TaskSnapshotNames role) on cpu;

struct TaskSnapshotArgument {
    IdentityKey identity;
    address ranges;
    usize count;
    u32 exists;
    u32 symbolic;
};
extern "C" void bind_task_snapshot_arguments(address snapshots,address context,u32 preserve_unbound,
    cfn<TaskSnapshotArgument,address,address> find) on cpu requires nonzero(find);

enum TaskWordKind:u32 { Missing=0; Register=1; Constant=2; };
struct TaskWord { u64 value; TaskWordKind kind; u8 scalar; };
struct TaskWordHost {
    cfn<TaskWord,address,usize> word;
    cfn<usize,address,u8,u64> constant;
    cfn<void,address,usize> append;
};
struct TaskConditionWords {
    cfn<TaskWord,address,SnapshotOperand> word;
    cfn<usize,address,u8,u64> constant;
    cfn<void,address,usize> append;
    cfn<void,address,NameBytes,address> finish;
};
extern "C" u32 materialize_task_conditions(address snapshots,address context,TaskConditionWords host) on cpu
    requires nonzero(host.word) requires nonzero(host.constant) requires nonzero(host.append)
    requires nonzero(host.finish);
extern "C" u32 materialize_task_result(usize count,usize available,address context,TaskWordHost host) on cpu
    requires nonzero(host.word) requires nonzero(host.constant) requires nonzero(host.append);

struct TaskBindingExtent { address result; usize count; usize output_words; usize model_words; };
struct TaskModelRegisters { usize model; usize actual; u32 has_symbolic; };
struct TaskBindingHost {
    cfn<void,address,usize,usize> result;
    cfn<TaskModelRegisters,address,usize> model;
    cfn<void,address,usize,usize> physical;
    cfn<void,address,usize> symbolic;
};
extern "C" void bind_task_written_model(TaskBindingExtent extent,address context,TaskBindingHost host) on cpu
    requires nonzero(host.result) requires nonzero(host.model)
    requires nonzero(host.physical) requires nonzero(host.symbolic);

enum ReplaySourceKind:u32 { Unknown=0; Input=1; Returned=2; };
struct ReplaySource { usize input; usize component; ReplaySourceKind kind; };
struct ReplaySlot { ReplaySource source; usize input; u32 read; u32 covered; };
struct ReplayGuard { ReplaySource source; address words; usize count; };
struct ReplayWord { usize input; u32 local; };
extern "C" void plan_call_replays(address slots,usize slot_count,address guards,usize guard_count,
    address selected,cfn<ReplayWord,address,usize> word) on cpu requires nonzero(word);

struct CompletionAddress { usize low; usize high; };
enum DestinationCandidateKind:u32 { End=0; Ready=1; Unavailable=2; };
enum DestinationKind:u32 { Missing=0; Single=1; Selected=2; };
struct DestinationCandidate { ReplaySource source; CompletionAddress location; DestinationCandidateKind kind; };
struct CompletionDestination { CompletionAddress location; DestinationKind kind; };
struct CompletionDestinationHost {
    cfn<DestinationCandidate,address> next;
    cfn<CompletionAddress,address,usize,CompletionAddress,CompletionAddress> select;
};
extern "C" CompletionDestination choose_task_completion(address context,CompletionDestinationHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.select);
