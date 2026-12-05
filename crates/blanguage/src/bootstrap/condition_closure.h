module bootstrap.condition_closure;
import bootstrap.condition_required_facts;
import bootstrap.output_bindings;

enum RequiredClosureResult:u32 { Impossible=0; Fixed=1; Continue=2; };
struct RequiredRound { EqualityMembers members; RequiredClosureResult result; };

RequiredInput start_required_closure(address input,address output,address roots) on cpu;
RequiredRound finish_required_round(RequiredInput input,RequiredEvaluation evaluation) on cpu;
