module bootstrap.task_parameters;
import codec.type_layout;
import bootstrap.type_layout;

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
