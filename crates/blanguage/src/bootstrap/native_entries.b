module bootstrap.native_entries;
import codec.ir_dataflow;
import bootstrap.coloring;
import bootstrap.cpu_range;
import bootstrap.private_liveness;
import bootstrap.private_slots;

extern "C" GraphBuilt prepare_function_graph(address request, Span inputs, Span outputs, GraphHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.next_local) {
    let layout = unsafe_position<GraphRequest>(request);
    usize index = 0u64;
    while(index < outputs.count){
        let slot = unsafe_address(address_bits(outputs.data) + index * outputs.stride);
        live_register(layout.live, unsafe_position<usize>(slot));
        index += 1u64;
    }
    let graph = graph_create(request, host);
    graph_inputs(graph.state, inputs.data, inputs.count);
    return graph;
}

extern "C" CpuRangeBody prepare_collective_body(CpuRangeInput input, CpuRangePlan plan, address context,
    CpuRangeHost writer, RangePlacement placement) on cpu
    requires nonzero(writer.ir.inspect) requires nonzero(writer.reg) requires nonzero(writer.local)
    requires nonzero(writer.put) requires nonzero(writer.move_block) requires nonzero(writer.branch)
    requires nonzero(writer.size) requires nonzero(writer.keep_slot) requires nonzero(placement.place) {
    CpuRangeBody body = cpu_range_body(input, plan, context, writer);
    let code = placement.place(context, address_of(body));
    let start = body.ends[0];
    let end = body.ends[1];
    let recurrence = unsafe_address(address_bits(code.data) + start * code.stride);
    private_range_live(Span(recurrence, end - start, code.stride), placement.live, writer.ir);
    return body;
}
