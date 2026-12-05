module bootstrap.native_entries;
import codec.ir_dataflow;
import bootstrap.coloring;
import bootstrap.cpu_range;
import bootstrap.frame_layout;
import bootstrap.x64_instruction;

// The caller lends already placed code and the original typed local directory.
extern "C" GraphBuilt prepare_function_graph(address request, Span inputs, Span outputs, GraphHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.next_local);

struct RangePlacement {
    address live;
    cfn<Span,address,address> place;
};

// Schedule reads after lowering, then seed allocation from the actual recurrence.
extern "C" CpuRangeBody prepare_collective_body(CpuRangeInput input, CpuRangePlan plan, address context,
    CpuRangeHost writer, RangePlacement placement) on cpu
    requires nonzero(writer.ir.inspect) requires nonzero(writer.reg) requires nonzero(writer.local)
    requires nonzero(writer.put) requires nonzero(writer.move_block) requires nonzero(writer.branch)
    requires nonzero(writer.size) requires nonzero(writer.keep_slot) requires nonzero(placement.place);

struct MapEntrySource { address graph; ColorLayout scalar; Span strides; Span written; };

// The entry consumes the graph and holds the optional packet until its last emission consumer.
extern "C" RangeBodyProduct emit_map_entry(MapRangeInput input, MapRangeHost host, MapEntrySource source) on cpu
    requires nonzero(host.frame.reserve) requires nonzero(host.frame.publish)
    requires nonzero(host.phase) requires nonzero(host.scalar.addresses.values.ir.inspect)
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.position) requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.references.external) requires nonzero(host.scalar.references.defined)
    requires nonzero(host.scalar.references.print) requires nonzero(host.scalar.references.direct_call)
    requires nonzero(host.scalar.references.indirect_call) requires nonzero(host.scalar.tile.observe);
