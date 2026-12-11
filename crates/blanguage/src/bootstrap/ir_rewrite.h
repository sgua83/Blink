module bootstrap.ir_rewrite;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;

// Complete compaction borrows the original IR, Copy scalar records and root
// indices. The two zeroed maps have one word per original register/local slot.
// B moves or releases each typed declaration before advancing the iterator.
// Exclusive, synchronous projections of the same original IR storage.
struct RewriteNode { address data; u32 kind; };
struct RewriteSpan { address data; usize count; usize stride; };
struct RewriteView {
 u32 tag; address a; address b; address c; address d;
 RewriteSpan first; RewriteSpan second; RewriteSpan third;
 RewriteNode left; RewriteNode right; usize length;
};
struct RewriteHost { cfn<RewriteView,RewriteNode> ensures memory(read) inspect; };
extern "C" usize compact_slots(Span code,Span registers,Span inputs,Span outputs,usize local_count,
 Host ir,address context,address declaration,
 cfn<u32,address,address,address,address> next,
 cfn<void,address,address,usize> whole,
 cfn<void,address,address,usize,usize> scalar,
 cfn<void,address> release,
 RewriteHost rewrite) on cpu
 requires nonzero(ir.inspect) requires nonzero(next)
 requires nonzero(whole) requires nonzero(scalar) requires nonzero(release) requires nonzero(rewrite.inspect);
struct RewriteOffsets { usize registers; usize locals; };
struct RewriteInputMap { address context; cfn<usize,address,usize> reg; };
extern "C" void bind_reduction_arguments(RewriteSpan code,RewriteSpan result,Span right,Span projected,
 usize register_count,RewriteHost host) on cpu requires nonzero(host.inspect);
extern "C" void rewrite_operands(RewriteNode source,RewriteHost host,RewriteInputMap mapping) on cpu
 requires nonzero(host.inspect) requires nonzero(mapping.reg);

void visit_addressable_locals(View value,Host host,address context,
                               cfn<void,address,usize,usize> emit) on cpu
 requires nonzero(host.inspect) requires nonzero(emit);
address rewrite_word_at(RewriteSpan span,usize index) on cpu;
void rewrite_offsets(RewriteSpan code,RewriteHost host,RewriteOffsets offsets) on cpu requires nonzero(host.inspect);

void write_division_result(address output,u32 retained,usize quotient,usize remainder) on cpu;
extern "C" RewriteView inspect_c_mut(RewriteNode node) on cpu;

extern "C" void trim_origin_inputs(address origin,usize prefix,
 cfn<address,address,address,address> inspect,
 cfn<address,address,usize> index,
 cfn<void,address,usize,usize> move_row,
 cfn<void,address,usize> truncate,
 cfn<void,address,address> replace) on cpu
 requires nonzero(inspect) requires nonzero(index) requires nonzero(move_row)
 requires nonzero(truncate) requires nonzero(replace);

