module bootstrap.call_proof;
import bootstrap.call_domain;

extern "C" void project_proof_body(
    address source,
    address components,
    usize component_count,
    address output,
    address context,
    cfn<CallInputBinding,address,address> lookup
) on cpu requires nonzero(lookup);
