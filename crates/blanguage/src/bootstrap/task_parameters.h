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
