module bootstrap.native_entries;
import codec.ir_dataflow;
import bootstrap.coloring;
import bootstrap.cpu_range;
import bootstrap.frame_layout;
import bootstrap.private_liveness;
import bootstrap.private_slots;
import bootstrap.x64_instruction;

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

extern "C" RangeBodyProduct emit_map_entry(MapRangeInput input, MapRangeHost host, MapEntrySource source) on cpu
    requires nonzero(host.frame.reserve) requires nonzero(host.frame.publish)
    requires nonzero(host.phase) requires nonzero(host.scalar.addresses.values.ir.inspect)
    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.position) requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.references.external) requires nonzero(host.scalar.references.defined)
    requires nonzero(host.scalar.references.print) requires nonzero(host.scalar.references.direct_call)
    requires nonzero(host.scalar.references.indirect_call) requires nonzero(host.scalar.tile.observe) {
    Span empty = Span(address(), 0u64, 0u64);
    PreparedPacket plan = PreparedPacket(PacketPlanView(empty, ColorPositions(empty, 0u64)), ColorLayout(0u64, 0, 0));
    ScalarValueHost values = host.scalar.addresses.values;
    PacketPlanHost planning = PacketPlanHost(values.ir, source.strides, source.written, values.registers);
    bool packet = prepare_packet(source.graph, input.code, input.tile_scope, input.selected, address_of(plan), planning);
    graph_release(source.graph);
    MapRangeInput range = input;
    MapRangeHost emitter = host;
    if (input.tile_scope == 0) {
        range.storage = frame_save_layout(source.scalar, plan.layout);
        range.data_end = range.storage.end;
        emitter.scalar.tile.stack_end = u32(range.storage.end);
    }
    RangeBodyProduct result = emit_map_range(range, emitter, packet ? address_of(plan.view) : address());
    if (packet) {
        packet_plan_drop(plan.view.code);
        color_places_drop(plan.view.positions.rows);
    }
    return result;
}
