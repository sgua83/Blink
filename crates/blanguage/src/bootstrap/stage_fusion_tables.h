module bootstrap.stage_fusion_tables;
import bootstrap.stage_fusion_state;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;

struct VfExpressions { VfRows entries; VfRows arguments; VfRows buckets; };
struct VfExpressionMark { u64 entries; u64 arguments; };
struct VfDivisionEntry { u64 source; u64 kind; u64 divisor; VfDivision value; };
struct VfOriginBook { VfRows order; VfRows facts; };

VfOptional vf_expression(address state, VfExpression key, u64 arguments, u64 result) on cpu;
VfExpressionMark vf_mark_expressions(address state) on cpu;
void vf_rewind_expressions(address state, VfExpressionMark mark) on cpu;
void vf_release_expressions(address state) on cpu;

u64 vf_division_lower(VfRows table, u64 source, u64 kind, u64 divisor) on cpu;
VfDivision vf_take_division(inout VfRows table, u64 at, u64 source, u64 kind, u64 divisor) on cpu;
void vf_insert_division(inout VfRows table, u64 at, VfDivisionEntry entry) on cpu;

void vf_note_origin(address state, u64 result, address instruction, VfReuse reuse, VfHost host) on cpu
    requires nonzero(host.capture_origin);
void vf_order_origins(address state, u64 stride) on cpu;
bool vf_retain_origin_block(RewriteSpan code, address state, Host read, RewriteHost write, u64 stride, VfOriginWriter writer) on cpu
    requires nonzero(read.inspect) requires nonzero(write.inspect)
    requires nonzero(writer.collect) requires nonzero(writer.attach);
void value_retain_origins(RewriteSpan code, address state, Host read, RewriteHost write,
    u64 stride, VfOriginWriter writer) on cpu
    requires nonzero(read.inspect) requires nonzero(write.inspect)
    requires nonzero(writer.collect) requires nonzero(writer.attach);
bool value_take_input_origins(address state, u64 result, address sink, u64 stride,
    cfn<void,address> discard, cfn<void,address,address> accept) on cpu
    requires nonzero(discard) requires nonzero(accept);
void value_release_origins(address state, u64 stride, cfn<void,address> discard) on cpu
    requires nonzero(discard);
void vf_read_input_origins(address book, RewriteSpan roots, u32 role, u64 stride,
    cfn<void,address> discard, VfInputOrigins origins) on cpu
    requires nonzero(discard) requires nonzero(origins.accept) requires nonzero(origins.finish_input);
VfExpression value_expression(View node, Span registers, Host host) on cpu
    requires nonzero(host.inspect);
