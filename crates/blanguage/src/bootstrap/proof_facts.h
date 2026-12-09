module bootstrap.proof_facts;
import bootstrap.ordered_tree;

struct FactBound { address key; u32 exclusive; };
struct FactSlice { address keys; u64 count; u64 capacity; };

extern "C" void fact_tree_copy(address original, address output) on cpu;
address fact_tree_prepare_key(address owner) on cpu;
extern "C" u32 fact_tree_insert(address owner, address key) on cpu;
extern "C" u32 fact_tree_remove(address owner, address key) on cpu;
extern "C" u32 fact_tree_contains(address owner, address key) on cpu;
u32 fact_tree_contains_view(address owner,address key) on cpu;
bool fact_tree_range_contains_view(address owner,FactBound start,FactBound end) on cpu;
extern "C" void fact_tree_retain(address owner, address context, cfn<u32,address,address> keep) on cpu
    requires nonzero(keep);

extern "C" FactCursor fact_tree_cursor(address owner) on cpu;
extern "C" FactCursor fact_tree_range(address owner, FactBound start, FactBound end) on cpu;
FactCursor fact_tree_range_view(address owner,FactBound start,FactBound end) on cpu;
FactCursor fact_tree_kind_range(address owner,u32 first_kind,u32 last_kind) on cpu;
extern "C" address fact_tree_next(address owner, address cursor, u32 reverse) on cpu;

extern "C" void alias_facts_build(address owner,address changed,address facts,address roots,
    cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup);
extern "C" u32 alias_facts_insert(address owner,address fact,address roots,cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup);
extern "C" void alias_facts_remove(address owner,address fact,address roots,cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup);
FactCursor conflict_fact_cursor(address owner,u32 aliases) on cpu;
address conflict_fact_next(address owner,address cursor,u32 aliases) on cpu;
address conflict_fact_select(address owner,address view,u32 preceding,u32 aliases) on cpu;
bool conflict_fact_contains(address owner,address view,u32 aliases) on cpu;

extern "C" address fact_tree_merge(address left, address right, address cursors, u32 operation) on cpu;
void fact_tree_append_sorted(address output,address key) on cpu;
void fact_tree_finish_sorted(address output) on cpu;
extern "C" void fact_tree_collect_merge(address left,address right,address cursors,u32 operation,address output) on cpu;
extern "C" i32 fact_tree_compare(address left, address right) on cpu;
extern "C" u64 fact_tree_union_count(address left,address right) on cpu;
extern "C" void fact_tree_reserve(address owner,u64 count) on cpu;
extern "C" void fact_tree_extend_ordered(address output,address source,u64 count) on cpu;
extern "C" u32 fact_tree_relation(address left, address right, u32 subset) on cpu;

extern "C" void fact_slice_push(address owner,address key) on cpu;
extern "C" void fact_slice_sort_unique(address owner) on cpu;
extern "C" void fact_slice_clear(address owner) on cpu;
extern "C" void fact_tree_from_sorted_slice(address slice_owner,address output) on cpu;
extern "C" void fact_tree_merge_sorted_slice(address owner,address incoming_owner) on cpu;

extern "C" void domain_tree_copy(address original,address output) on cpu;
extern "C" address domain_tree_key_slot(address owner) on cpu;
extern "C" u32 domain_tree_insert(address owner,address key) on cpu;
extern "C" u32 domain_tree_contains(address owner,address key) on cpu;
extern "C" u32 domain_tree_contains_range(address owner,address start,address end) on cpu;
extern "C" void domain_tree_append(address owner,address incoming) on cpu;
extern "C" void domain_tree_retain(address owner,address context,cfn<u32,address,address> keep) on cpu
    requires nonzero(keep);
extern "C" FactCursor domain_tree_cursor(address owner) on cpu;
extern "C" address domain_tree_next(address owner,address cursor,u32 reverse) on cpu;
extern "C" address domain_tree_merge(address left,address right,address left_cursor,address right_cursor,u32 operation) on cpu;
extern "C" i32 domain_tree_compare(address left,address right) on cpu;
