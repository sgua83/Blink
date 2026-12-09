module bootstrap.condition_required;
import bootstrap.condition_index;
import bootstrap.condition_required_facts;
import bootstrap.output_bindings;

enum RequiredState:u32 { Pending=0; Impossible=1; Ready=2; };
struct RequiredSlot { usize users; usize remaining; RequiredState state; RequiredState additions; RequiredValue value; };
struct RequiredWork {
    ConditionNodes nodes;
    address slots;
    address pending;
    usize prepared;
    usize root;
    address records;
};

struct RequiredDeviceRound {
    ConditionNodes nodes;
    usize root;
    address environment;
    address roots;
    address records;
};

extern "C" address required_create(ConditionNodes nodes) on cpu;
extern "C" void required_drop(address query) on cpu;
extern "C" void required_prepare(address query,usize root) on cpu;
RequiredWork required_work(address query) on cpu;
RequiredWork required_start(address query) on cpu;
void required_begin_closure(address query) on cpu;
EqualityMembers required_sync_members(address query,address roots) on cpu;
address required_closure_conflicts(address query) on cpu;
u32 required_relations_dirty(address query) on cpu;
u32 required_conflicts_valid(address query) on cpu;
void required_apply_closure_state(address query,u32 roots_changed,u32 relations_dirty,u32 conflicts_valid) on cpu;
NodeFields required_node(ConditionNodes nodes,usize index) on compute;
address required_slot(address slots,usize index) on compute;
address required_pending(address pending,usize index) on compute;
