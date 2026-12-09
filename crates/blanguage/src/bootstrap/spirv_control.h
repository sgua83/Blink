module bootstrap.spirv_control;
import bootstrap.spirv_ops;
import codec.ir_dataflow;

// Borrowed original blocks. The host owns instruction storage and word buffers.
enum BlockFlow:u32 { Error=0; Stop=1; Next=2; };

struct TilePhaseView { Span code; Node step; Span saved; };

struct TilePhaseHost {
    Span phases;
    cfn<TilePhaseView,address,usize> ensures memory(read) phase;
};

BlockFlow emit_instruction_block(Span code, StructuredHost host, BlockHost emit) on cpu
    requires nonzero(emit.ir.inspect)
    requires nonzero(emit.textures.declaration)
    requires nonzero(emit.values.scalar) requires nonzero(emit.values.binary);

void emit_tile_phases(u32 active, StructuredHost control, TilePhaseHost host, BlockHost emit) on cpu
    requires nonzero(emit.ir.inspect)
    requires nonzero(emit.textures.declaration)
    requires nonzero(emit.values.scalar) requires nonzero(emit.values.binary)
    requires nonzero(host.phase);
