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
extern "C" u32 required_fact_closure(address query,address input,address output,address roots,
    cfn<u32,address,address,address> numeric,RequiredDeviceHost device) on cpu requires nonzero(numeric);
