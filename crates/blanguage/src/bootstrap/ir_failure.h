module bootstrap.ir_failure;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;
import bootstrap.ir_call_effects;

struct LowerNode {
 u32 present; address source; address operation;
 address first; address second; Span body; usize slot;
 Word error; address error_slot;
 u32 continuation; address payload;
};
struct LowerHost {
 EffectRead effects;
 cfn<LowerNode,address> next;
 cfn<usize,address,u8> reg;
 cfn<void,address,address,address,u32> capture;
 cfn<void,address,usize> set_error;
 cfn<void,address,address> original;
 cfn<void,address,address,address> preserve;
 cfn<void,address,address,address> emit;
 cfn<void,address,address> take;
 usize blocks_bytes;
 DependencyText runtime;
 cfn<usize,address> ensures memory(read) registers;
 cfn<void,address,address> replace;
 cfn<void,address,address,usize,usize,usize> join;
};
struct CleanupError { u32 present; usize slot; usize reg; };
struct CleanupFactsHost {
 Host ir;
 cfn<CleanupError,address> ensures memory(read) error;
 cfn<void,address,usize> zero;
};
// Success facts come from the final source IR before failure lowering.
extern "C" void cleanup_success_facts(Span code,usize slot,address facts,CleanupFactsHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.error) requires nonzero(host.zero);

struct FailureBlock {
    address owner; address output; address yes; address no; address joined; address unjoined; address scratch;
};
struct FailureWalkHost {
    LowerHost lower;
    address state;
    u64 bytes;
    u64 alignment;
    cfn<FailureBlock,address,address,address> open;
    cfn<void,address,u32> close;
};
struct FailureAction { address block; address output; u32 flags; u32 existing; usize error; usize slot; };

extern "C" address start_failure_walk(address input,FailureWalkHost host) on cpu
    requires nonzero(host.open);
extern "C" FailureAction run_failure_walk(inout address cursor,FailureWalkHost host) on cpu
    requires nonzero(host.open) requires nonzero(host.close) requires nonzero(host.lower.next)
    requires nonzero(host.lower.reg) requires nonzero(host.lower.capture) requires nonzero(host.lower.set_error)
    requires nonzero(host.lower.original) requires nonzero(host.lower.preserve)
    requires nonzero(host.lower.emit) requires nonzero(host.lower.take)
    requires nonzero(host.lower.registers) requires nonzero(host.lower.replace)
    requires nonzero(host.lower.join)
    requires nonzero(host.lower.effects.ir.inspect) requires nonzero(host.lower.effects.contains);
extern "C" void release_failure_walk(address current,FailureWalkHost host) on cpu
    requires nonzero(host.close);
