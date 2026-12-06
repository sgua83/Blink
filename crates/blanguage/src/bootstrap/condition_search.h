module bootstrap.condition_search;
import bootstrap.condition_index;

const usize NO_SHARED_CONDITION=0xffffffffffffffffu64;

// Both counterexample directions use the same positively established shared root.
extern "C" u32 search_numbered_conditions(ConditionNodes nodes,usize first,usize second,u32 right_truth,
    u32 directions,usize shared) on cpu;
