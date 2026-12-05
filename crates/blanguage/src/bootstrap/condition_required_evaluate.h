module bootstrap.condition_required_evaluate;
import bootstrap.condition_required_facts;
import bootstrap.condition_index;

enum RequiredDeviceOutcome:u32 { Host=0; Impossible=1; Facts=2; Failed=3; };
struct RequiredDeviceRound {
    ConditionNodes nodes;
    usize root;
    address environment;
    address roots;
    address records;
};
struct RequiredDeviceHost {
    address context;
    cfn<RequiredDeviceOutcome,address,RequiredDeviceRound,address> run;
};
RequiredEvaluation required_evaluate(address query,RequiredInput input) on cpu;

enum RequiredAnswer:u32 { Impossible=0; Possible=1; Failed=2; };
extern "C" RequiredAnswer clause_required_result(address cache,address source_slot,address environment,
    address output,RequiredDeviceHost device) on cpu;
extern "C" u32 numbered_clause_possible(address cache,address source_slot,address query,usize root) on cpu;
