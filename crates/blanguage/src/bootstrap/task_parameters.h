module bootstrap.task_parameters;
import codec.type_layout;
import codec.ir_dataflow;
import bootstrap.call_execution;
import bootstrap.type_layout;
import bootstrap.names;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.compiled_task_inputs;

struct Input { address type; usize width; };
struct Slot { usize input; usize argument; usize parent; usize component; u32 nested; };
struct TaskSlots { address data; usize capacity; };
struct PlanLayout { usize stride; usize result; };
struct PlanCounts { usize input; usize rows; };
struct PlanHost {
    FieldHost fields;
    cfn<TaskSlots,address,usize> grow;
    cfn<u32,address,address> same_type;
    cfn<void,address,address> initialize_type;
    cfn<u32,address,usize> word;
    cfn<address,address> result;
};
extern "C" PlanCounts plan_parameters(address output,address arguments,usize start,PlanLayout layout,PlanHost host,
    cfn<Input,address> next) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(next) requires nonzero(host.grow)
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
struct WaitInput { Node type; u32 offset; };
struct WaitWord { u32 offset; u8 scalar; };
struct WaitHost {
    Host ir;
    cfn<WaitInput,address> next;
    cfn<void,address,WaitWord> append;
};
extern "C" WaitExtent merge_wait_layout(address inputs,address output,WaitExtent original,WaitHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.next) requires nonzero(host.append);
extern "C" usize task_return_index(address components,usize count,usize component) on cpu;

extern "C" usize completion_word(Node layout,WaitWord word,Host ir) on cpu
    requires nonzero(ir.inspect);
extern "C" usize project_completion_slots(Node containing,address slots,Node nested,
    u32 base,address projected,Host ir) on cpu requires nonzero(ir.inspect);
extern "C" usize completion_return_index(usize result_count,address components,
    usize count,usize component) on cpu;
struct CompletionHeader { u32 size; u32 payload; };
extern "C" void initialize_completion(address slots,u32 status,CompletionHeader header,address context,
    cfn<void,address,usize,u32> store) on cpu requires nonzero(store);
struct CompletionReadHost {
    Host ir;
    cfn<usize,address,u8,usize> local;
    cfn<usize,address,u8,u32> indexed;
};
extern "C" void read_completion(Node layout,usize count,address slots,address registers,address context,
    CompletionReadHost host) on cpu requires nonzero(host.ir.inspect) requires nonzero(host.local) requires nonzero(host.indexed);

enum PacketFieldMode:u32 { Value=0; Read=1; OwnedPosition=2; ReadDataset=3; WriteDataset=4; InOutDataset=5; };
struct PacketArgument {
    Node value;
    address element;
    CallAccess dataset_access;
    u32 borrowed;
    usize parameter;
};
struct PacketNames {
    NameBytes read; NameBytes owned_position; NameBytes dataset; NameBytes frame;
    Node reference;
};
struct PacketPlacement { u32 offset; u32 cleanup; usize field; usize guard; };
struct PacketField { PacketPlacement placement; u32 dataset; NameBytes prefix; NameBytes access; NameBytes ordinal; };
struct LaunchGuard { usize parameter; u32 applicable; };
struct PacketHost {
    Host ir;
    cfn<PacketArgument,address> next;
    cfn<LaunchGuard,address,usize> guard;
    cfn<void,address,PacketField> append;
};
struct PackedArguments { WaitExtent extent; PlanCounts completions; };
extern "C" PackedArguments pack_task_arguments(address context,usize guards,PacketNames names,PacketHost host,
    address output,PlanLayout layout,PlanHost planning) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.next) requires nonzero(host.guard) requires nonzero(host.append)
    requires nonzero(planning.fields.types.inspect) requires nonzero(planning.fields.types.child)
    requires nonzero(planning.fields.part) requires nonzero(planning.grow)
    requires nonzero(planning.same_type) requires nonzero(planning.initialize_type)
    requires nonzero(planning.word) requires nonzero(planning.result);

struct LaunchReady { usize owners; u32 present; };
struct LaunchOutputSpace { u32 tail; u32 alignment; u32 width; };
struct LaunchOutputPlace { usize index; u32 base; u32 guarded; };
struct LaunchOutputLayoutHost {
    cfn<LaunchReady,address,usize> inspect;
    cfn<void,address,LaunchOutputPlace> append;
};
extern "C" u64 layout_launch_outputs(LaunchOutputSpace space,usize count,address context,LaunchOutputLayoutHost host) on cpu
    requires nonzero(space.alignment) requires nonzero(host.inspect) requires nonzero(host.append);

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
struct ReplayHost {
    cfn<ReplayGuard,address> next;
    cfn<ReplayWord,address,usize> word;
    cfn<void,address,usize> select;
};
extern "C" void plan_call_replays(address slots,usize slot_count,address context,ReplayHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.word) requires nonzero(host.select);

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
