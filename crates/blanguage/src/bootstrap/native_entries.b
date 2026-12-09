module bootstrap.native_entries;
import codec.ir_dataflow;
import bootstrap.coloring;
import bootstrap.cpu_range;
import bootstrap.frame_layout;
import bootstrap.private_liveness;
import bootstrap.private_slots;
import bootstrap.x64_encoding;
import bootstrap.x64_packet;
import bootstrap.x64_tile;
import bootstrap.x64_instruction;

GraphBuilt prepare_function_graph(address request, Span inputs, Span outputs, GraphHost host) on cpu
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

EntryFrame entry_frame(EntryFrameSource source, GraphBuilt graph, ScalarAllocation allocation,
    FrameSaveLayout storage, TileFrameLayout tile) on cpu {
    let request = unsafe_position<GraphRequest>(source.request);
    let values = ScalarValueHost(source.graph.ir, allocation.positions, request.registers.data);
    let tiles = TileSlots(source.tiles, source.shared);
    let addresses = IndexedAddressHost(values, tiles, source.buffer_bytes, source.stride_field, source.workgroup);
    return EntryFrame(graph.state, allocation.layout, storage, tile.end, tile.private_slots, addresses, graph.uses_r15);
}

extern "C" EntryFrame prepare_scalar_frame(EntryFrameSource source, Span inputs, Span outputs) on cpu
    requires nonzero(source.graph.ir.inspect) requires nonzero(source.graph.next_local) requires nonzero(source.local_layout)
{
    let graph = prepare_function_graph(source.request, inputs, outputs, source.graph);
    let allocation = finish_scalar(graph.state, 0, source.locals, source.local_layout);
    graph_release(graph.state);
    let storage = frame_save_layout(allocation.layout, ColorLayout(0u64, 0, 0));
    return entry_frame(source, GraphBuilt(address(), graph.uses_r15), allocation, storage,
        TileFrameLayout(0u64, Span(address(), 0u64, 0u64)));
}

extern "C" EntryFrame prepare_map_frame(EntryFrameSource source, u32 tile_scope, TileEntryPhases phases) on cpu
    requires nonzero(source.graph.ir.inspect) requires nonzero(source.graph.next_local) requires nonzero(source.local_layout)
    requires nonzero(phases.live) requires nonzero(phases.scalar)
{
    let graph = graph_create(source.request, source.graph);
    usize phase = 0u64;
    while (phase < phases.count) {
        graph_phase_interference(graph.state, phases.live(phases.context, phase));
        phase += 1u64;
    }
    let allocation = finish_scalar(graph.state, tile_scope, source.locals, source.local_layout);
    let empty = Span(address(), 0u64, 0u64);
    FrameSaveLayout storage = FrameSaveLayout(SavedLayout(0u64, 0u64, 0, 0), 0u64, 0u64);
    TileFrameLayout tile = TileFrameLayout(0u64, empty);
    if (tile_scope != 0) {
        storage = frame_save_layout(allocation.layout, ColorLayout(0u64, 0, 0));
        let layout = TileFrameSource(phases.count, allocation.positions.registers, allocation.positions.rows.count,
            phases.context, phases.live, phases.scalar);
        tile = tile_frame(storage.end, u64(source.workgroup), source.shared, layout);
    }
    return entry_frame(source, graph, allocation, storage, tile);
}

extern "C" void release_entry_frame(EntryFrame frame) on cpu {
    if (frame.graph != address()) { graph_release(frame.graph); }
    color_places_drop(frame.addresses.values.positions.rows);
    drop_tile_private(frame.private_slots);
}

extern "C" CpuRangeBody prepare_collective_body(CpuRangeInput input, CpuRangePlan plan, address context,
    CpuRangeHost writer, RangePlacement placement) on cpu
    requires nonzero(writer.ir.inspect) requires nonzero(writer.reg) requires nonzero(writer.local)
    requires nonzero(writer.emit) requires nonzero(writer.move_block) requires nonzero(writer.take)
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
