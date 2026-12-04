module bootstrap.condition_evaluation;

struct EvaluatedCondition { address no; address yes; };
address negate_evaluation_facts(address source) on cpu;
extern "C" address negate_graph(address root) on cpu;
extern "C" EvaluatedCondition execution_condition(address root) on cpu;
