module bootstrap.native_entries;
import codec.ir_dataflow;
import bootstrap.coloring;
import bootstrap.cpu_range;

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
