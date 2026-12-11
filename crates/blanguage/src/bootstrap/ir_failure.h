module bootstrap.ir_failure;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;
import bootstrap.ir_call_effects;

struct LowerNode {
    u32 present; address source; address operation;
    address first; address second; Span body; usize slot;
    u32 error_present; usize error_value; address error_slot;
    u32 continuation; address payload;
};

struct LowerHost {
    address known;
    Host ir;
    cfn<u32,address,DependencyText> contains;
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
extern "C" void cleanup_success_facts(Span code, usize slot, address facts, CleanupFactsHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.error) requires nonzero(host.zero);

struct FailureBlock {
    address owner; address output; address yes; address no; address joined; address unjoined; address scratch;
};

struct FailureAction { address block; address output; u32 flags; u32 existing; usize error; usize slot; };

extern "C" FailureAction run_failure_walk(inout address cursor, address input, LowerHost lower,
    address state, u64 bytes, u64 alignment,
    cfn<FailureBlock,address,address,address> open, cfn<void,address,u32> close) on cpu
    requires nonzero(open) requires nonzero(close) requires nonzero(lower.next)
    requires nonzero(lower.reg) requires nonzero(lower.capture) requires nonzero(lower.set_error)
    requires nonzero(lower.original) requires nonzero(lower.preserve)
    requires nonzero(lower.emit) requires nonzero(lower.take)
    requires nonzero(lower.registers) requires nonzero(lower.replace)
    requires nonzero(lower.join)
    requires nonzero(lower.ir.inspect) requires nonzero(lower.contains);

extern "C" void release_failure_walk(address current, cfn<void,address,u32> close) on cpu
    requires nonzero(close);

