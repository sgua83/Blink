module bootstrap.x64_body;
import bootstrap.x64_encoding;
import bootstrap.x64_packet;
import bootstrap.x64_tile;
import codec.ir_dataflow;

struct ControlTargets { u64 exits; u64 breaks; u64 loop_begin; };

u64 publish_operation(address emitter, address instruction, u64 start, bool nested, ScalarBodyHost host) on cpu
    requires nonzero(host.publish);

u32 emit_scalar_body(address emitter, Span code, inout ControlTargets targets, ScalarBodyHost host) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.tile.observe)
    requires nonzero(host.publish);

void emit_packet_body(address emitter, Span code, inout ControlTargets targets, ScalarBodyHost host, PacketOperands packet) on cpu
    requires nonzero(host.addresses.values.ir.inspect)
    requires nonzero(host.tile.observe)
    requires nonzero(host.publish);

u32 emit_map_tile_phases(u64 phase_count, MapRangeHost host, inout ControlTargets targets, u32 base) on cpu
    requires nonzero(host.phase)
    requires nonzero(host.scalar.addresses.values.ir.inspect)
    requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.tile.observe);
