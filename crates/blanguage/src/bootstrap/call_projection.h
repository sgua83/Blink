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
extern "C" address create_call_projection_scope() on cpu;
extern "C" void drop_call_projection_scope(address scope) on cpu;
extern "C" void project_call_in_scope(address scope,ProjectionRoots roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.leaf) requires nonzero(host.numeric)
    requires nonzero(host.supplement) requires nonzero(host.emit);
extern "C" void project_call_graph(ProjectionRoots roots,address context,u32 shared,CallProjectionHost host) on cpu
    requires nonzero(host.leaf) requires nonzero(host.numeric)
    requires nonzero(host.supplement) requires nonzero(host.emit);
extern "C" address create_call_write_cache() on cpu;
extern "C" address retain_call_write_cache(address cache) on cpu;
extern "C" void release_call_write_cache(address cache, cfn<void,address> drop_condition, cfn<void,address> drop_borrow) on cpu
    requires nonzero(drop_condition) requires nonzero(drop_borrow);
extern "C" void call_write_cache_get(
    address cache, usize call_index, usize access_index, u32 kind, usize value_size,
    address context, address output,
    cfn<void,address,address> compute, cfn<void,address,address> clone_value
) on cpu requires nonzero(compute) requires nonzero(clone_value);
