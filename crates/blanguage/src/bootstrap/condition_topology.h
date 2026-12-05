module bootstrap.condition_topology;

// These descriptors borrow the original Clause query and its physical buffers.
// They are private native fields, not a stored condition or public graph format.
struct Span { address data; usize count; };
// Both queries borrow the original conditions for numbering and proof.
extern "C" u32 overlap(address left,address right,u32 right_truth) on cpu;
extern "C" u32 equivalent(address left,address right) on cpu;

// The borrow of the original topology covers every borrowed leaf value.
extern "C" void missing_call_bounds(address source,address candidates,address missing) on cpu;
extern "C" usize number_condition_root(address graph,address source,u32 keep_pairs) on cpu;

