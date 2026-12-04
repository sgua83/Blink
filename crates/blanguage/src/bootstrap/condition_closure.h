module bootstrap.condition_closure;
import bootstrap.condition_required_facts;

struct RequiredClosure { RequiredInput input; address output; };
enum RequiredClosureResult:u32 { Impossible=0; Fixed=1; Continue=2; };

extern "C" RequiredClosure start_required_closure(address input,address output,address roots) on cpu;
extern "C" RequiredClosureResult finish_required_round(address closure,RequiredEvaluation evaluation,
    cfn<u32,address,address,address> numeric) on cpu requires nonzero(numeric);
extern "C" void drop_required_closure(address closure) on cpu;
