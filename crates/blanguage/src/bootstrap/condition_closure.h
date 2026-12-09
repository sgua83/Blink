module bootstrap.condition_closure;
import bootstrap.condition_required_facts;
import bootstrap.output_bindings;

enum RequiredClosureResult:u32 { Impossible=0; Fixed=1; Continue=2; };
struct ClosureOutcome {
    RequiredClosureResult result;
    u32 roots_changed;
    u32 relations_dirty;
    u32 conflicts_valid;
};
void start_required_closure(address input,address output,address roots,EqualityMembers members) on cpu;
ClosureOutcome finish_required_round(address environment,address roots,RequiredEvaluation evaluation,
    address conflicts,EqualityMembers members,u32 relations_dirty,u32 conflicts_valid) on cpu;
