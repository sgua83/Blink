module bootstrap.call_proof;
import bootstrap.call_domain;

extern "C" void project_proof_body(
    address source,
    address components,
    usize component_count,
    address output,
    address context,
    cfn<CallInputBinding,address,address> lookup,
    cfn<void,address,usize,address> check_zero_cases
) on cpu requires nonzero(lookup) requires nonzero(check_zero_cases);
