module bootstrap.task_sources;
import bootstrap.scalar_fold;
import codec.scalar_ranges;
import codec.ir_dataflow;

extern "C" u32 task_return_sources(address root,address identity,address output) on cpu;

struct TaskReturnSource {
    RangeRecords ranges;
    u32 active;
};
struct TaskReturnHost {
    cfn<void, address, usize> begin;
    cfn<void, address, usize, u32> restrict;
    cfn<void, address> publish;
};
extern "C" u32 select_task_return_groups(address sources, usize count, address context, usize origin,
    TaskReturnHost host, NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit)
    requires nonzero(host.begin) requires nonzero(host.restrict) requires nonzero(host.publish);

struct TaskCompletionParent { address output; usize component; };
struct NestedTaskHost {
    cfn<TaskCompletionParent,address> parent;
    cfn<void,address,address> root;
    cfn<void,address,TaskCompletionParent> project;
};
// Every output and its source are borrowed until this synchronous replay returns.
extern "C" void replay_nested_task(address output,address context,NestedTaskHost host) on cpu
    requires nonzero(host.parent) requires nonzero(host.root) requires nonzero(host.project);
