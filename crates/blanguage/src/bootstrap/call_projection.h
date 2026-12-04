module bootstrap.call_projection;
import bootstrap.clause_storage;
import bootstrap.proof_facts;

struct ProjectionRoots { address data; usize count; };
struct CallProjected { address clause; u32 private_numeric; };
struct CallProjectionHost {
    cfn<CallProjected,address,address> leaf;
    cfn<u32,address,address> numeric;
    cfn<void,address,address,address> supplement;
    cfn<void,address,address> emit;
};
extern "C" void project_call_graph(ProjectionRoots roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.leaf) requires nonzero(host.numeric)
    requires nonzero(host.supplement) requires nonzero(host.emit);
