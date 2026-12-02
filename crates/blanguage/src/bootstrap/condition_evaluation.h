module bootstrap.condition_evaluation;
import bootstrap.fact_key;

struct EvaluatedCondition { address no; address yes; };
extern "C" FactView ordered_fact_equal(FactView value,i32 order) on cpu;
extern "C" FactView complement_fact(FactView value,address unsigned32,i32 order) on cpu;
address negate_evaluation_facts(address source) on cpu;
extern "C" address negate_graph(address root) on cpu;
extern "C" EvaluatedCondition execution_condition(address root) on cpu;
