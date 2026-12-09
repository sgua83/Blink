module bootstrap.ownership_payload;
import bootstrap.contract_codec;
import bootstrap.ownership_position;
import bootstrap.ownership_presence;
struct Info {u64 count;u32 flags;};
struct Item {address node;u32 kind;};
extern "C" Item returned_item(address value) on cpu;
struct Field {address ty;u32 offset;u32 owns;};
struct Indices {address values;u64 count;};
struct Count {u32 known;u32 value;};
enum PayloadState:u32 { Moved=0; Owned=1; Borrowed=2; Conditional=3; };
enum JoinStorage:u32 { Current=0; Stored=1; Element=2; };
struct Host {
    cfn<Info,address> inspect;
    cfn<address,address> value;
    cfn<address,address> ownership;
    cfn<address,address,u64> child;
    cfn<Field,address,u64> field;
    cfn<u64,address> aggregate_count;
    cfn<u64,address> component_count;
    cfn<u32,address,u64> component_word;
    cfn<u64,address,u32> component_index;
    address state_context;
    cfn<PayloadState,address,address> state;
    cfn<void,address,address,address> proof_join_stored;
    cfn<void,address,address,address> proof_join_common;
    cfn<u32,address> uniform;
    cfn<void,address,u32> set_uniform;
    cfn<u32,address,address> constant_equal;
    cfn<void,address> clear_constant;
    cfn<void,address> proof_borrow;
    cfn<void,address> proof_clear;
    cfn<void,address,Indices> proof_assign;
    cfn<void,address,u32> length_constant;
    cfn<u32,address> view_empty;
    cfn<void,address> install_source;
    cfn<void,address,address,u64> move_child;
    cfn<address,address> data_root;
    cfn<address,address> data_length;
    cfn<address,address> data_ownership;
    cfn<Count,address> data_count;
    cfn<void,address> data_read;
    cfn<void,address> data_clear_residency;
    cfn<u32,address,address> data_identity;
};

extern "C" void visit_values(Item item,address context,cfn<void,address,address> visit,Host host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.value) requires nonzero(host.child)
 requires nonzero(host.data_length) requires nonzero(visit);

extern "C" u32 available(address value,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.field)
    requires nonzero(host.state)
    requires nonzero(host.data_ownership);
extern "C" u32 all_available(address value,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.field)
    requires nonzero(host.state)
    requires nonzero(host.data_ownership);
extern "C" void borrow(address value,Host host,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.view_empty)
    requires nonzero(host.install_source)
    requires nonzero(host.data_root)
    requires nonzero(host.data_ownership)
    requires nonzero(host.data_read)
    requires nonzero(presence.drop_payload);
extern "C" u32 incomplete(address value,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.child)
    requires nonzero(host.field)
    requires nonzero(host.state)
    requires nonzero(host.data_ownership);
enum InitialWrite:u32 { Ready=0; IncompleteShape=1; Unavailable=2; };
extern "C" InitialWrite initial_write(Item item,u32 shape,Host host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.ownership) requires nonzero(host.child)
    requires nonzero(host.field) requires nonzero(host.state) requires nonzero(host.data_ownership);
extern "C" u32 initial_root_incomplete(Item item,Host host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.ownership) requires nonzero(host.child)
    requires nonzero(host.field) requires nonzero(host.state) requires nonzero(host.data_ownership);
struct LoopOwnerHost {
    cfn<u32,address,address,address,address,bootstrap.ownership_presence::Host> compatible;
    cfn<u32,address,address,address> active_path;
};
struct LoopCursor {address before;address after;u64 count;u64 index;};
struct LoopNeed {u32 kind;u32 value;address before;address after;};
// kind=0 is the actual final value; kind=3/4 asks for the original Data/Owned child.
extern "C" LoopNeed loop_start(address state,address before,address after,address inputs,address context,
    address path,Host host,LoopOwnerHost owner,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(owner.compatible)
    requires nonzero(owner.active_path);
extern "C" LoopNeed loop_step(address state,u32 compatible,Host host) on cpu
    requires nonzero(host.child);
enum LoopDatasetNeed:u32 { Mismatch=0; Inactive=1; Residency=2; Elements=3; };
extern "C" LoopDatasetNeed loop_dataset_start(address before,address after,address inputs,address context,
    address path,u32 before_modeled,u32 after_modeled,LoopOwnerHost owner,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(owner.compatible) requires nonzero(owner.active_path);
extern "C" LoopNeed loop_dataset_child(Item before,Item after) on cpu;
extern "C" void invalidate(address value,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.value)
    requires nonzero(host.child)
    requires nonzero(host.set_uniform)
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear)
    requires nonzero(host.length_constant)
    requires nonzero(host.data_root)
    requires nonzero(host.data_length)
    requires nonzero(host.data_count);
extern "C" void invalidate_components(address value,Indices components,address borrowed,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.value)
    requires nonzero(host.child)
    requires nonzero(host.field)
    requires nonzero(host.aggregate_count)
    requires nonzero(host.component_count)
    requires nonzero(host.component_word)
    requires nonzero(host.component_index)
    requires nonzero(host.set_uniform)
    requires nonzero(host.clear_constant)
    requires nonzero(host.proof_borrow)
    requires nonzero(host.proof_clear)
    requires nonzero(host.proof_assign)
    requires nonzero(host.length_constant)
    requires nonzero(host.data_root)
    requires nonzero(host.data_length)
    requires nonzero(host.data_count)
    requires nonzero(host.data_identity);
extern "C" void mark_moved(address value,Host host,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.data_ownership)
    requires nonzero(host.data_clear_residency)
    requires nonzero(presence.drop_payload);
extern "C" void handles(address value,address context,cfn<u32,address,address> visit,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.state)
    requires nonzero(visit);
struct DataPathHost {
    cfn<address,address,u64> child;
    cfn<address,address> ownership;
    cfn<address,address> data_ownership;
};
extern "C" address data_at(address value, Indices path, u32 live, DataPathHost host) on cpu
    requires nonzero(host.child)
    requires nonzero(host.ownership)
    requires nonzero(host.data_ownership);

extern "C" u32 resources(Item item,address context,cfn<u32,address,address> visit,Host host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.ownership)
    requires nonzero(host.child)
    requires nonzero(host.state)
    requires nonzero(visit);

struct Alternative { address owner; address choice; address when; };
struct SelectionHost {
    cfn<Alternative,address,u64> alternative;
    cfn<address,address> ownership;
    cfn<address,address> data_ownership;
    cfn<void,address,address,bootstrap.ownership_presence::Host> ownership_presence;
    cfn<void,address,address,bootstrap.ownership_presence::Host> ownership_from_presence;
    cfn<void,address,address,bootstrap.ownership_presence::Host> clone_presence;
    cfn<void,address,address,u32,bootstrap.ownership_presence::Host> combine;
    cfn<void,Item> reset_residency;
    cfn<void,Item,Alternative> join_residency;
    cfn<void,address,Alternative> push_proof;
    cfn<void,Item,address> finish_proofs;
    cfn<Info,address> inspect;
    cfn<address,address,u64> mutable_child;
    cfn<void,Item,address,u64> select_child;
};

struct LivePathHost {
    cfn<Info,address> inspect;
    cfn<address,address,u64> child;
    cfn<address,address> ownership;
    cfn<address,address> data_ownership;
    cfn<u32,address,address,u32,Indices> visit;
};

extern "C" u32 resource_paths(Item item, u32 live, u32 independent, address context, LivePathHost host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.child)
    requires nonzero(host.ownership)
    requires nonzero(host.data_ownership)
    requires nonzero(host.visit);

extern "C" void select_presence(Item target,address inputs,u64 count,SelectionHost host,
    bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(host.alternative)
    requires nonzero(host.ownership)
    requires nonzero(host.data_ownership)
    requires nonzero(host.ownership_presence)
    requires nonzero(host.ownership_from_presence)
    requires nonzero(host.clone_presence)
    requires nonzero(host.combine)
    requires nonzero(host.reset_residency)
    requires nonzero(host.join_residency)
    requires nonzero(host.push_proof)
    requires nonzero(host.finish_proofs)
    requires nonzero(host.inspect)
    requires nonzero(host.mutable_child)
    requires nonzero(host.select_child)
    requires nonzero(presence.drop_payload);

struct PayloadLeaf {
    address ty;
    address payload;
    usize depth;
    u32 offset;
    u32 available;
};
struct PayloadPathHost {
    cfn<Info,address> inspect;
    cfn<Field,address,u64> field;
    cfn<address,address,u64> child;
    cfn<u32,address,address,address,u32,usize> enter;
};
extern "C" PayloadLeaf payload_leaf(address root,address ty,Indices path,address context,PayloadPathHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.field) requires nonzero(host.child)
    requires nonzero(host.enter);

struct LookupNode { Item item; address place; address payload; address ty; u32 offset; u32 projected; };
enum LookupMode:u32 { Collect=0; TaskWrite=1; };
struct LookupHost {
    cfn<u32,address,address> matches_place;
    cfn<void,address,LookupNode> capture;
    cfn<Info,address> inspect;
    cfn<Field,address,u64> field;
    cfn<u32,address,LookupNode,u64,Field,u32,LookupMode> visit_child;
};

extern "C" u32 collect_owned_places(address context,LookupNode node,LookupMode mode,LookupHost host) on cpu
    requires nonzero(host.matches_place)
    requires nonzero(host.capture)
    requires nonzero(host.inspect)
    requires nonzero(host.field)
    requires nonzero(host.visit_child);
extern "C" void find_task_owned_place(address context,usize count,cfn<LookupNode,address,usize> owner,
    LookupHost host) on cpu
    requires nonzero(owner) requires nonzero(host.matches_place) requires nonzero(host.capture)
    requires nonzero(host.inspect) requires nonzero(host.field) requires nonzero(host.visit_child);

struct PayloadPair { Item left; Item right; };
enum DataInitial:u32 {Left=0;Right=1;Selected=2;};
enum DataJoin:u32 {Left=0;Right=1;Selected=2;Common=3;};
struct DataPresenceHost {
    cfn<address,address> ownership_slot;
    cfn<void,address,address,address,address,u32,bootstrap.ownership_presence::Host> ownership_either;
    cfn<void,address,address,DataInitial,address,u32> initialization;
    cfn<void,address,address,DataJoin,address,u32> residency;
};
struct ReturnedHost {
    address context;Host values;DataPresenceHost data;
    cfn<void,address,address,address> save;
    cfn<void,address,address,address> restore;
    cfn<u32,address> maximum;
    cfn<void,address,address,DataJoin,address,address,JoinStorage> elements;
    cfn<void,address,address,address> prefixes;
};
extern "C" void join_returned(Item left,Item right,JoinStorage stored,address choice,address presence,
    u32 merge_metadata,ReturnedHost host,bootstrap.ownership_presence::Host presence_host) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.values.value)
    requires nonzero(host.values.ownership) requires nonzero(host.values.child)
    requires nonzero(host.values.proof_join_stored) requires nonzero(host.values.proof_join_common)
    requires nonzero(host.values.uniform) requires nonzero(host.values.set_uniform)
    requires nonzero(host.values.constant_equal) requires nonzero(host.values.clear_constant)
    requires nonzero(host.values.move_child)
    requires nonzero(host.values.data_root) requires nonzero(host.values.data_length) requires nonzero(host.values.data_ownership)
    requires nonzero(host.data.ownership_slot)
    requires nonzero(host.data.ownership_either)
    requires nonzero(host.data.initialization) requires nonzero(host.data.residency)
    requires nonzero(host.save) requires nonzero(host.restore) requires nonzero(host.maximum)
    requires nonzero(host.elements) requires nonzero(host.prefixes)
    requires nonzero(presence_host.drop_payload) requires nonzero(presence_host.clone_input);
struct RetainedHost {
    cfn<Info,address> inspect;
    cfn<address,address,u64> child;
    cfn<address,address> ownership_slot;
    cfn<PayloadPair,PayloadPair> dataset;
    DataPresenceHost data;
};

extern "C" void retain_presence(PayloadPair pair,address presence,u32 take_right,RetainedHost host,
    bootstrap.ownership_presence::Host presence_host) on cpu
    requires nonzero(host.inspect)
    requires nonzero(host.child)
    requires nonzero(host.ownership_slot)
    requires nonzero(host.dataset)
    requires nonzero(host.data.ownership_slot)
    requires nonzero(host.data.ownership_either)
    requires nonzero(host.data.initialization) requires nonzero(host.data.residency)
    requires nonzero(presence_host.drop_payload) requires nonzero(presence_host.clone_input);

struct PlaceChoiceHost {
    cfn<u32,address,u64> condition;
    cfn<void,address,u64,u32> merge;
};
extern "C" void join_place_candidates(address context,u64 count,PlaceChoiceHost host) on cpu
    requires nonzero(host.condition)
    requires nonzero(host.merge);

enum TaskCompletionMode:u32 { Complete=0; Direct=1; Conditional=2; };
struct TaskCompletion { usize index; TaskCompletionMode mode; };
extern "C" TaskCompletion next_task_completion(address inputs,usize count,usize first,u32 closed,
    cfn<bool,address,usize> task) on cpu requires nonzero(task);
