module bootstrap.condition_query_plan;
import bootstrap.condition_index;
import bootstrap.ordered_tree;

// Borrows the compacted node rows from the original graph owner.
struct EquivalenceQuery { ConditionNodes nodes; usize first; usize second; usize shared; u32 directions; };
extern "C" EquivalenceQuery prepare_equivalence_query(inout OrderedTree nodes,usize first,usize second) on cpu;
