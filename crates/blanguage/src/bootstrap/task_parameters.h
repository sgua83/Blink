module bootstrap.task_parameters;
import codec.type_layout;
import bootstrap.type_layout;

struct Input { address type; usize width; };
struct Slot { usize input; usize argument; usize parent; usize component; u32 nested; };
struct PlanHost {
    FieldHost fields;
    cfn<Input,address> next;
    cfn<usize,address> length;
    cfn<Slot,address,usize> slot;
    cfn<u32,address,usize,address> same_type;
    cfn<usize,address,Slot,address> append;
    cfn<u32,address,usize> word;
    cfn<address,address> result;
};
extern "C" usize plan_parameters(address rows,address arguments,usize start,PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.next) requires nonzero(host.length)
    requires nonzero(host.slot) requires nonzero(host.same_type) requires nonzero(host.append)
    requires nonzero(host.word) requires nonzero(host.result);

struct ComponentSlots { address data; usize capacity; };
struct ComponentHost {
    FieldHost fields;
    cfn<u32,address,usize> word;
    cfn<ComponentSlots,address,usize> grow;
};
extern "C" usize task_components(address root,address output,ComponentHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.word) requires nonzero(host.grow);
