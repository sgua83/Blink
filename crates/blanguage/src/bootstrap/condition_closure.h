module bootstrap.condition_closure;
import bootstrap.condition_required_facts;

enum RequiredClosureResult:u32 { Impossible=0; Fixed=1; Continue=2; };
void start_required_closure(address input,address output,address roots) on cpu;
RequiredClosureResult finish_required_round(address environment,address roots,RequiredEvaluation evaluation) on cpu;
