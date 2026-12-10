module bootstrap.stage_fusion_value;
import bootstrap.stage_fusion_state;
import bootstrap.ir_reduction;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;

void impl_value_block(VfBlockInput input, VfHost host, VfOriginWriter writer, VfInputOrigins origins) on cpu
    requires nonzero(host.values.inspect) requires nonzero(host.storage)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.pair_origin)
    requires nonzero(host.origin.capture) requires nonzero(host.origin.discard)
    requires nonzero(host.instruction_span) requires nonzero(host.truncate)
    requires nonzero(writer.collect) requires nonzero(writer.attach)
    requires nonzero(origins.accept) requires nonzero(origins.finish_input);

ReductionEnds impl_prepare_reduction(ReductionInput input, ReductionHost kernel, ReductionConsumer consumer,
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
