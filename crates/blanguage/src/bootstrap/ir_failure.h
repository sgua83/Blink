module bootstrap.ir_failure;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;
import bootstrap.ir_call_effects;

struct LowerNode {
 u32 present; u32 kind; address source;
 address first; address second; Span body; usize slot;
 Word error; address error_slot;
 u32 continuation; address payload;
};
struct LowerBranch { u32 kind; usize error; usize slot; u32 existing; usize previous; usize joined; };
struct LowerHost {
 EffectRead effects;
 cfn<LowerNode,address> next;
 cfn<usize,address,u32> reg;
 cfn<void,address,address,address,u32> capture;
 cfn<void,address,usize> set_error;
 cfn<void,address,address> original;
 cfn<void,address,address,address> cleanup_body;
 cfn<void,address,address,address> cleanup_scope;
 cfn<void,address,usize> fold;
 cfn<void,address,address,usize,u64> constant;
 cfn<void,address,address,usize,usize> load;
 cfn<void,address,address,usize,usize> store;
 cfn<void,address,address,usize,usize,usize> compare;
 cfn<void,address,address,usize> raise;
 cfn<void,address,address,usize,usize,usize> join;
 cfn<void,address,address,usize,address,address> finish_if;
};
struct FoldHost {
 address reads; DependencyText runtime; Host ir;
 cfn<void,address,usize> insert;
 cfn<u32,address,usize> ensures memory(read) contains;
 cfn<void,address,usize,u32> replace;
};
struct LowerCursor {LowerNode node;u32 flags;u32 phase;};
struct LowerNeed {u32 kind;u32 flags;address child;Word test;LowerBranch branch;};
struct FailureBranchNeed {u32 kind;Word test;LowerBranch branch;};
struct CleanupError { u32 present; usize slot; usize reg; };
struct CleanupFactsHost {
 Host ir;
 cfn<CleanupError,address> ensures memory(read) error;
 cfn<void,address,usize> zero;
};
// Success facts come from the final source IR before failure lowering.
extern "C" void cleanup_success_facts(Span code,usize slot,address facts,CleanupFactsHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.error) requires nonzero(host.zero);

extern "C" LowerNeed lower_failure_start(address state,address block,address output,LowerHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.reg) requires nonzero(host.capture) requires nonzero(host.set_error) requires nonzero(host.original) requires nonzero(host.cleanup_body) requires nonzero(host.cleanup_scope) requires nonzero(host.fold) requires nonzero(host.constant) requires nonzero(host.load) requires nonzero(host.store) requires nonzero(host.compare)
 requires nonzero(host.effects.ir.inspect) requires nonzero(host.effects.contains);
extern "C" LowerNeed lower_failure_child(address state,address block,address output,u32 nested,LowerHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.reg) requires nonzero(host.capture) requires nonzero(host.set_error) requires nonzero(host.original) requires nonzero(host.cleanup_body) requires nonzero(host.cleanup_scope) requires nonzero(host.fold) requires nonzero(host.constant) requires nonzero(host.load) requires nonzero(host.store) requires nonzero(host.compare)
 requires nonzero(host.effects.ir.inspect) requires nonzero(host.effects.contains);
extern "C" LowerNeed lower_failure_branch(address state,address block,address output,LowerHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.reg) requires nonzero(host.capture) requires nonzero(host.set_error) requires nonzero(host.original) requires nonzero(host.cleanup_body) requires nonzero(host.cleanup_scope) requires nonzero(host.fold) requires nonzero(host.constant) requires nonzero(host.load) requires nonzero(host.store) requires nonzero(host.compare)
 requires nonzero(host.effects.ir.inspect) requires nonzero(host.effects.contains);
extern "C" FailureBranchNeed failure_branch_prepare(address block,address yes,LowerBranch branch,LowerHost host) on cpu
 requires nonzero(host.reg) requires nonzero(host.raise) requires nonzero(host.load) requires nonzero(host.constant) requires nonzero(host.compare) requires nonzero(host.join) requires nonzero(host.store);
extern "C" void failure_branch_finish(address block,address output,address yes,address no,Word test,LowerBranch branch,LowerHost host) on cpu
 requires nonzero(host.reg) requires nonzero(host.constant) requires nonzero(host.compare) requires nonzero(host.store) requires nonzero(host.finish_if);
extern "C" void fold_empty_status(Span code,usize slot,FoldHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.insert) requires nonzero(host.contains) requires nonzero(host.replace);
