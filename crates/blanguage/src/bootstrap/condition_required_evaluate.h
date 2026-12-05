module bootstrap.condition_required_evaluate;
import bootstrap.condition_required_facts;
import bootstrap.condition_index;
import bootstrap.condition_closure;

enum RequiredDeviceOutcome:u32 { Host=0; Impossible=1; Facts=2; };
struct RequiredDeviceRound {
    ConditionNodes nodes;
    usize root;
    address environment;
    address roots;
    address records;
};
RequiredEvaluation required_evaluate(address query,RequiredInput input) on cpu;

enum RequiredAnswer:u32 { Impossible=0; Possible=1; };
extern "C" RequiredAnswer clause_required_result(address cache,address source_slot,address environment,
    address output) on cpu;
extern "C" u32 numbered_clause_possible(address cache,address source_slot,address query,usize root) on cpu;

extern "C" address open_required_device_clause(address source,address environment,address output,address roots) on cpu;
extern "C" bool required_device_clause_round(address owner,address output) on cpu;
extern "C" RequiredClosureResult advance_required_device_clause(address owner,RequiredDeviceOutcome outcome,address facts) on cpu;
extern "C" void close_required_device_clause(address owner) on cpu;
