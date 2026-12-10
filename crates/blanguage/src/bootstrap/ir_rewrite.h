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
struct CompactInput {
 Span code; Span registers; Span inputs; Span outputs;
 usize local_count;
};
struct CompactDecl { u32 present; usize end; usize count; };
struct CompactHost {
 Host ir; address context; address declaration;
 cfn<CompactDecl,address,address> next;
 cfn<void,address,address,usize> whole;
 cfn<void,address,address,usize,usize> scalar;
 cfn<void,address> release;
 RewriteHost rewrite;
};
extern "C" usize compact_slots(CompactInput input,CompactHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.next)
 requires nonzero(host.whole) requires nonzero(host.scalar) requires nonzero(host.release) requires nonzero(host.rewrite.inspect);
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

struct OriginInputRows { address retained; address rows; usize count; };
struct OriginInputHost {
 cfn<OriginInputRows,address> inspect;
 cfn<address,address,usize> index;
 cfn<void,address,usize,usize> move_row;
 cfn<void,address,usize> truncate;
 cfn<void,address,address> replace;
};
extern "C" void trim_origin_inputs(address origin,usize prefix,OriginInputHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.index) requires nonzero(host.move_row)
 requires nonzero(host.truncate) requires nonzero(host.replace);

