module bootstrap.condition_search;
import bootstrap.condition_index;

extern "C" u32 search_numbered_conditions(ConditionNodes nodes,usize first,usize second,u32 right_truth,u32 directions) on cpu;
