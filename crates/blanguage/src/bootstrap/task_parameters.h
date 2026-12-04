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
