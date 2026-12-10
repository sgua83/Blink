module bootstrap.stage_fusion;
import bootstrap.ir_reduction;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.proof_facts;
import bootstrap.stage_fusion_tiles;
import bootstrap.stage_fusion_state;
import bootstrap.stage_fusion_value;

struct BindingSpan {
    address data;
    u64 count;
};
// output contains left_count original bindings, with space for right.count more.
// The returned index starts the sorted union in that same output buffer.
extern "C" u64 merge_bindings(address output, u64 left_count, BindingSpan right) on cpu;

extern "C" TileUsageResult collect_tile_usage(TileUsageInput input) on cpu
    requires nonzero(input.source.fields.inspect);
extern "C" void release_tile_uses(address uses) on cpu;

extern "C" TileLayoutResult place_tile(TileLayoutInput input, Host ir) on cpu
    requires nonzero(ir.inspect);
extern "C" void release_placed_words(address words) on cpu;

struct WriteEnd { u32 end; u32 present; };
struct StageGuarantee {
    u64 binding;
    u64 start;
    u64 end;
};
enum GuaranteeKind:u32 { Prefix=0; Element=1; };
struct GuaranteeCounts { u64 prefix; u64 element; };
struct GuaranteeHost {
    address context;
    cfn<StageGuarantee,address,GuaranteeKind,u64> field;
    cfn<void,address,GuaranteeKind,u64,u64> swap_slots;
    cfn<WriteEnd,address,u64,u64> seek;
    cfn<WriteEnd,address> next;
};

// Seek to the original writes of one binding whose starts precede the field end.
// Retain original guarantee order when compacting both lists.
extern "C" GuaranteeCounts retain_stage_guarantees(address writes, GuaranteeCounts counts, GuaranteeHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.swap_slots)
    requires nonzero(host.seek) requires nonzero(host.next);

// All pointers borrow this invocation's actual nodes or native owning containers.
extern "C" u64 value_root(address values, u64 reg) on cpu;
extern "C" void value_block(VfBlockInput input, VfHost host, VfOriginWriter writer, VfInputOrigins origins) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.origin.capture) requires nonzero(host.origin.discard)
    requires nonzero(host.instruction_span) requires nonzero(host.truncate)
    requires nonzero(writer.collect) requires nonzero(writer.attach)
    requires nonzero(origins.accept) requires nonzero(origins.finish_input);

extern "C" ReductionEnds prepare_reduction(ReductionInput input, ReductionHost kernel, ReductionConsumer consumer,
    cfn<VfReductionRows,address> ensures memory(read) flow_rows, cfn<void,address,address> move_part,
    VfHost host, VfOriginWriter writer, VfInputOrigins origins) on cpu
    requires nonzero(move_part) requires nonzero(kernel.ir.inspect) requires nonzero(kernel.header) requires nonzero(kernel.clone)
    requires nonzero(kernel.rewrite.inspect) requires nonzero(kernel.push_root) requires nonzero(kernel.open_part)
    requires nonzero(kernel.hoist) requires nonzero(kernel.close_part) requires nonzero(flow_rows)
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.origin.capture) requires nonzero(host.origin.discard)
    requires nonzero(host.instruction_span) requires nonzero(host.truncate)
    requires nonzero(writer.collect) requires nonzero(writer.attach)
    requires nonzero(origins.accept) requires nonzero(origins.finish_input);
