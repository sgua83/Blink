module bootstrap.clause_storage;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.output_bindings;

enum StoredClauseKind : u32 {
    Impossible=0;
    Facts=1;
    Both=2;
    Either=3;
    Branch=4;
    Condition=5;
};

struct StoredClause { StoredClauseKind kind; u32 truth; };

struct SourceNode { u32 kind; address left; address right; address no; u32 truth; u32 empty; address condition; };
SourceNode clause_source(address clause) on cpu;

extern "C" address clause_impossible() on cpu;
extern "C" address clause_facts(address facts) on cpu;
extern "C" address clause_pair(StoredClauseKind kind, u32 truth, address first, address second) on cpu;
extern "C" void clause_retain(address payload) on cpu;
extern "C" void clause_retain_identity(address payload) on cpu;
extern "C" void clause_release_identity(address payload) on cpu;
extern "C" void clause_release(address payload) on cpu;
u64 clause_strong_count(address payload) on cpu;

extern "C" address query_facts_read(address owner) on cpu;
extern "C" address query_facts_unique(address owner) on cpu;
extern "C" void query_facts_take(address owner,address output) on cpu;

extern "C" address checked_clause_facts(address facts) on cpu;
extern "C" address combine_clause_both(address left,address right) on cpu;
extern "C" address combine_clause_either(address left,address right) on cpu;
enum PathTruth:u32 { Unknown=0; False=1; True=2; };

extern "C" u32 clause_possible(address value,cfn<u32,address> query) on cpu
    requires nonzero(query);
extern "C" PathTruth condition_truth_in(address value,address path,cfn<u32,address> query) on cpu
    requires nonzero(query);

struct RequiredResult { OrderedTree facts; OrderedTree roots; };
enum RequiredCacheHit : u32 { Miss=0; Impossible=1; Possible=2; };
struct RequiredCachePeek { RequiredCacheHit hit; address result; };
RequiredCachePeek required_cache_peek_empty(address cache,address source) on cpu;
extern "C" RequiredCacheHit required_cache_lookup(address cache,address source,address environment,address output) on cpu;
extern "C" void required_cache_store(address cache,address source,address environment,address value,u32 keep) on cpu;
extern "C" void required_cache_clear(address cache) on cpu;
extern "C" u32 clause_possible_conjunction(address cache,address source_slot,address environment,u32 shared,
    cfn<u32,address,address,address,address> evaluate) on cpu requires nonzero(evaluate);

extern "C" address combine_clause_branch(address parent,address condition,u32 truth) on cpu;

struct TraversalStack { address records; u64 length; u64 capacity; };

extern "C" void grow_traversal_stack(inout TraversalStack stack,u64 stride) on cpu
    requires nonzero(stride);
extern "C" void clause_postorder_push(inout TraversalStack stack,address root) on cpu;
extern "C" void clause_postorder_start(inout TraversalStack stack,address context,cfn<address,address> next) on cpu
    requires nonzero(next);
extern "C" address clause_postorder_next(inout TraversalStack stack,address context,
    cfn<u32,address,address> completed) on cpu requires nonzero(completed);
address stack_slot(address records,u64 index,u64 stride) on cpu;
address traversal_append(inout TraversalStack stack,u64 stride) on cpu requires nonzero(stride);
address traversal_pop(inout TraversalStack stack,u64 stride) on cpu;
extern "C" void traversal_stack_drop(inout TraversalStack stack) on cpu;

extern "C" void clause_walk_drop(address owner) on cpu;
extern "C" void clause_fact_walk_start(address owner,address context,cfn<address,address> next) on cpu
    requires nonzero(next);
extern "C" address clause_fact_walk_next(address owner) on cpu;
extern "C" u32 clause_input_identities(address owner,address context,u32 nested_domains,cfn<u32,address,address> accept) on cpu
    requires nonzero(accept);

address condition_slot_at(address owner,usize index) on cpu;
extern "C" void condition_slots_push(address owner,address payload) on cpu;
extern "C" void condition_slots_resize(address owner,usize width) on cpu;
extern "C" void condition_slots_clear(address owner) on cpu;
extern "C" void condition_slots_copy(address original,address result) on cpu;
extern "C" void condition_slots_set(address owner,usize index,address payload) on cpu;
extern "C" void condition_slots_replace_field(address output,usize index,address original,usize source) on cpu;
extern "C" void condition_slots_move_field(address output,usize index,address original,usize source) on cpu;
extern "C" address condition_slots_take(address owner,usize index) on cpu;
