module bootstrap.stage_fusion_value;
import bootstrap.stage_fusion_state;
import bootstrap.ir_reduction;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;

extern "C" void impl_value_block(VfBlockInput input, VfHost host, VfOriginWriter writer, address inputs) on cpu
    requires nonzero(host.values.inspect)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.inst_stride) requires nonzero(host.drop_inst)
    requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin) requires nonzero(host.discard_origin)
    requires nonzero(writer.attach);

extern "C" ReductionEnds impl_prepare_reduction(ReductionInput input, ReductionHost kernel, ReductionConsumer consumer,
    cfn<Span,address> ensures memory(read) registers,
    VfHost host, VfOriginWriter writer, address inputs) on cpu
    requires nonzero(kernel.clone)
    requires nonzero(kernel.hoist) requires nonzero(registers)
    requires nonzero(host.values.inspect)
    requires nonzero(host.rewrite.inspect)
    requires nonzero(host.inst_stride) requires nonzero(host.drop_inst)
    requires nonzero(host.pair_origin)
    requires nonzero(host.capture_origin) requires nonzero(host.discard_origin)
    requires nonzero(writer.attach);
