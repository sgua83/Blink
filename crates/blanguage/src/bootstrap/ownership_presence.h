module bootstrap.ownership_presence;
import bootstrap.ownership_position;

struct Node { u32 kind; u32 operation; PositionIndex a; PositionIndex b; address first; address second; address value; };
struct EmitBranch { address value; u64 slot; u64 condition; u32 either; };
struct EmitHost {
    address layout;
    cfn<u64,address,u32,u32> constant;
    cfn<u64,address,u32,u64,u64> compare;
    cfn<u64,address,u64> invert;
    cfn<u64,address> slot;
    cfn<void,address,u64,u64> store;
    cfn<u64,address,u64> load;
    cfn<void,address,EmitBranch> scoped_branch;
    cfn<void,address,address> swap_code;
    cfn<void,address,address,u64,u64> fixed_store;
    cfn<void,address,u64,address,address> branch;
};

struct OwnershipNode { u32 kind; address presence; };
OwnershipNode read_ownership(address value,address layout) on cpu;
// Opaque nodes stay in their original Rust containers. B owns temporary
// Presence scratch slots and shared child extraction via PresenceView.
struct Host {
    address layout;
    cfn<void,address,SharedNodeKind> drop_payload;
    cfn<u32,address,address> position_equal;
    cfn<void,address,address,address,PositionIndex,PositionIndex> condition_substitute;
    cfn<u32,address,PositionIndex> input_offset;
    cfn<u32,address> condition_query;
};

extern "C" void relation(address output,Selection value,Host host) on cpu
    requires nonzero(host.drop_payload);

extern "C" i32 compare(address a,address b,Host host) on cpu;

extern "C" u32 uses_index(address value,PositionIndex wanted,Host host) on cpu;

extern "C" void from_value(address output, address value, u32 constant, address layout,
    cfn<void,address,address> capture, cfn<void,address,SharedNodeKind> drop_payload) on cpu
    requires nonzero(capture)
    requires nonzero(drop_payload);

extern "C" void combine(address left,address right,u32 any,Host host) on cpu
    requires nonzero(host.drop_payload);

extern "C" void negate(address value,Host host) on cpu
    requires nonzero(host.drop_payload);

extern "C" void selected(address output,address position,address wanted,Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.position_equal);

extern "C" void condition(address output,address value,Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.condition_substitute)
    requires nonzero(host.input_offset);

extern "C" void loop_condition(address output,address value,address inputs,Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.condition_substitute)
    requires nonzero(host.input_offset);

extern "C" void clone_presence(address output,address source,Host host) on cpu
    requires nonzero(host.drop_payload);

extern "C" u32 ownership_may_own(address value,Host host) on cpu;

extern "C" u32 ownership_available(address value,Host host) on cpu;

extern "C" void ownership_presence(address output,address value,Host host) on cpu
    requires nonzero(host.drop_payload);

extern "C" void ownership_from_presence(address output,address value,Host host) on cpu
    requires nonzero(host.drop_payload);

extern "C" void ownership_either(address output,address a,address b,address choice,u32 has_choice,Host host) on cpu
    requires nonzero(host.drop_payload);

extern "C" void ownership_restricted(address output,address value,address when,Host host) on cpu
    requires nonzero(host.drop_payload);

extern "C" u32 ownership_compatible(address a,address b,address inputs,address path,Host host) on cpu
    requires nonzero(host.drop_payload)
    requires nonzero(host.condition_substitute)
    requires nonzero(host.input_offset)
    requires nonzero(host.condition_query);

extern "C" u64 emit_presence(address context,address value,EmitHost host) on cpu
    requires nonzero(host.constant)
    requires nonzero(host.compare)
    requires nonzero(host.invert)
    requires nonzero(host.slot)
    requires nonzero(host.load)
    requires nonzero(host.scoped_branch);

extern "C" void emit_presence_branch(address context,EmitBranch work,address right,address fixed,EmitHost host) on cpu
    requires nonzero(host.constant)
    requires nonzero(host.compare)
    requires nonzero(host.invert)
    requires nonzero(host.slot)
    requires nonzero(host.store)
    requires nonzero(host.load)
    requires nonzero(host.scoped_branch)
    requires nonzero(host.swap_code)
    requires nonzero(host.fixed_store)
    requires nonzero(host.branch);

enum TaskSplit:u32 { Unchanged=0; Unresolved=1; Selected=2; };
struct TaskSourceBranches {
    address yes;
    u64 yes_count;
    address yes_result;
    address no;
    u64 no_count;
    address no_result;
};
struct TaskSourceHost {
    cfn<u32,address,u64> matches;
    cfn<address,address> next_control;
    cfn<TaskSplit,address,address,address> partition;
    cfn<void,address,address> capture;
};
extern "C" u32 task_source_select(address input,u64 count,address output,TaskSourceHost host,Host presence) on cpu
    requires nonzero(host.matches)
    requires nonzero(host.next_control)
    requires nonzero(host.partition)
    requires nonzero(presence.drop_payload);
extern "C" TaskSplit task_source_split(u64 count,address control,TaskSourceBranches branches,address output,
    TaskSourceHost host,Host presence) on cpu
    requires nonzero(host.matches)
    requires nonzero(host.next_control)
    requires nonzero(host.partition)
    requires nonzero(host.capture)
    requires nonzero(presence.drop_payload);

struct TaskControlValue { u64 register; address value; address condition; };
// The required fact tree is borrowed until the next source query.
extern "C" void task_source_controls(address active_clauses,u64 sources,address env_values,u64 env_count,
    address context,cfn<address,address,u64> required_fn,cfn<void,address,TaskControlValue> append_fn) on cpu
    requires nonzero(required_fn) requires nonzero(append_fn);

extern "C" void merge_output_guards(address values,address declared,address components,usize count,
    address when,Host host) on cpu
    requires nonzero(host.drop_payload);
extern "C" void finish_output_guards(address values,address declared,usize count,Host host) on cpu
    requires nonzero(host.drop_payload);

extern "C" u32 same_presence(address a,address b,address layout) on cpu;
extern "C" u32 uses_index_direct(address value,PositionIndex wanted,address layout) on cpu;
extern "C" u32 same_ownership(address a,address b,address layout) on cpu;

extern "C" address resolve_position(address value, address initial_presence, address initial_condition,
    address builder, bootstrap.ownership_position::Host positions, cfn<void,address> release_position,
    cfn<u32,address,address,address> condition_truth, Host presence) on cpu
    requires nonzero(positions.equal)
    requires nonzero(positions.transfer)
    requires nonzero(positions.clone_position)
    requires nonzero(release_position)
    requires nonzero(condition_truth)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset);

struct InitializationFilter { u32 kind; u32 indexed; u64 owner; u64 member; u64 word; };
extern "C" u32 visit_initialization_effects(address initialized, address root_condition, address context,
    InitializationFilter filter, bootstrap.ownership_position::Host host,
    cfn<u32,address,address,address> effect, Host presence) on cpu
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(effect)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query);

extern "C" u32 cover_field_set(address initialized, address root_condition, address remaining_slot,
    PositionIndex wanted, InitializationFilter filter, bootstrap.ownership_position::Host host,
    Host presence) on cpu
    requires nonzero(host.iterate)
    requires nonzero(host.next)
    requires nonzero(host.drop_iterator)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query);

extern "C" u32 cover_field_position(address position, address root_condition, address remaining_slot,
    PositionIndex wanted, InitializationFilter filter, PositionView view,
    Host presence) on cpu
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset)
    requires nonzero(presence.condition_query);
