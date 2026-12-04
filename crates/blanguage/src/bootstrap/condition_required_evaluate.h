module bootstrap.condition_required_evaluate;
import bootstrap.condition_required_facts;

RequiredEvaluation required_evaluate(address query,RequiredInput input) on cpu;
extern "C" u32 required_fact_closure(address query,address input,address output,address roots,
    cfn<u32,address,address,address> numeric) on cpu requires nonzero(numeric);
