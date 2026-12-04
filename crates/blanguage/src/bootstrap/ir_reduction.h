module bootstrap.ir_reduction;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;

// One prepared reduction retains its entry and the three separate value bodies.
// Rust owns the original instruction and source types; B controls preparation.
// An open partition is held by B until its compacted prefix is returned.
struct ReductionInput { Node source; u32 project; u32 identity; };
struct ReductionHeader { usize registers; usize locals; };
struct ReductionHost {
 Host ir; address context;
 cfn<ReductionHeader,address> ensures memory(read) header;
 cfn<RewriteSpan,address,usize,Node,usize> clone;
 RewriteHost rewrite;
 cfn<void,address,usize,usize> push_root;
 cfn<Span,address,usize> open_part;
 cfn<void,address,usize,address,u32,usize> hoist;
 cfn<void,address,address> move_instruction;
 cfn<void,address,usize,usize> close_part;
 cfn<void,address> value_flow;
};

extern "C" void reduction_prefix_definitions(Span code,Host ir,address definitions) on cpu
 requires nonzero(ir.inspect);
extern "C" void reduction_kernel(ReductionInput input,ReductionHost host) on cpu requires nonzero(host.ir.inspect) requires nonzero(host.header) requires nonzero(host.clone) requires nonzero(host.rewrite.inspect) requires nonzero(host.push_root) requires nonzero(host.open_part) requires nonzero(host.hoist) requires nonzero(host.move_instruction) requires nonzero(host.close_part) requires nonzero(host.value_flow);
