module bootstrap.condition_order;

struct ConditionOrderRoots { address when_false; address when_true; };
extern "C" bool equal_condition_structure(ConditionOrderRoots left, ConditionOrderRoots right) on cpu;
extern "C" i32 compare_proof_condition(ConditionOrderRoots left, ConditionOrderRoots right) on cpu;
extern "C" i32 compare_clause_order(address left, address right) on cpu;
extern "C" bool equal_relation_paths(ConditionOrderRoots left, ConditionOrderRoots right) on cpu;
extern "C" i32 compare_relation_path_order(ConditionOrderRoots left, ConditionOrderRoots right) on cpu;

extern "C" bool equal_condition_slots(address left,address right) on cpu;
