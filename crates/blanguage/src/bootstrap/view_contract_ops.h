module bootstrap.view_contract_ops;
import bootstrap.relation_graph;
import bootstrap.condition_evaluation;
import bootstrap.view_call_topology;

struct CallTopology {
    usize count;
    usize groups;
    usize dep_count;
    address ranges;
    address readers;
    address components;
    address dependencies;
    address recursive_ranges;
    address recursive_members;
};

extern "C" CallTopology create_call_topology(usize count, address context,
    cfn<usize,address,usize> call_count, cfn<usize,address,usize,usize> call_callee,
    u32 with_deps) on cpu
    requires nonzero(call_count) requires nonzero(call_callee);
extern "C" void drop_call_topology(address topo) on cpu;
extern "C" void propagate_call_contracts(address topo, address flags) on cpu;

struct ExitPathEntry {
    address path;
    EvaluatedCondition exit;
};

extern "C" EvaluatedCondition normalize_condition(address cond_ptr) on cpu;
extern "C" EvaluatedCondition collect_exit_guarantee(WalkSlice exits, address failure_ptr,
    cfn<u32,address> query) on cpu requires nonzero(query);
