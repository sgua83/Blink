module bootstrap.x64_step;
import bootstrap.x64_encoding;
import codec.ir_dataflow;

enum ScalarBodyStatus:u32 { Done=0; Unlowered=1; Subgroup=2; RayQuery=3; };

u32 emit_scalar_step(address emitter, View value, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.tile.observe);
