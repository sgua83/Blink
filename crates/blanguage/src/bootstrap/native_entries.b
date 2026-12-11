module bootstrap.native_entries;
import blink.windows.memory;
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

struct EntryFrame {
    address graph;
    ColorLayout scalar;
    FrameSaveLayout storage;
    u64 data_end;
    Span private_slots;
    IndexedAddressHost addresses;
    u32 uses_r15;
};

struct CollectiveState {
    CpuRangePlan plan;
    CpuRangeBody body;
};

address alloc_handle(usize bytes) on cpu {
    return HeapAlloc(GetProcessHeap(), 0, bytes);
}

void free_handle(address ptr) on cpu {
    if (ptr != address()) {
        HeapFree(GetProcessHeap(), 0, ptr);
    }
}

GraphBuilt prepare_function_graph(address request, Span inputs, Span outputs, Host ir) on cpu
    requires nonzero(ir.inspect) {
    let layout = unsafe_position<GraphRequest>(request);
    usize index = 0u64;
    while(index < outputs.count){
        let slot = unsafe_address(address_bits(outputs.data) + index * outputs.stride);
        live_register(layout.live, unsafe_position<usize>(slot));
        index += 1u64;
    }
    let graph = graph_create(request, ir);
    graph_inputs(graph.state, inputs.data, inputs.count);
    return graph;
}

address box_entry_frame(EntryFrameSource source, GraphBuilt graph, ScalarAllocation allocation,
    FrameSaveLayout storage, TileFrameLayout tile) on cpu {
    let request = unsafe_position<GraphRequest>(source.request);
    let values = ScalarValueHost(source.ir, allocation.positions, request.registers.data);
    let tiles = TileSlots(source.tiles, source.shared);
    let addresses = IndexedAddressHost(values, tiles, source.buffer_bytes, source.stride_field, source.workgroup);
    address ptr = alloc_handle(size_of<EntryFrame>());
    unsafe_position<EntryFrame>(ptr) = EntryFrame(graph.state, allocation.layout, storage, tile.end,
        tile.private_slots, addresses, graph.uses_r15);
    return ptr;
}

extern "C" address prepare_scalar_frame(EntryFrameSource source, Span inputs, Span outputs) on cpu
    requires nonzero(source.ir.inspect)
{
    let graph = prepare_function_graph(source.request, inputs, outputs, source.ir);
    let locals = unsafe_position<GraphRequest>(source.request).locals;
    let allocation = finish_scalar(graph.state, 0, locals);
    graph_release(graph.state);
    let storage = frame_save_layout(allocation.layout, ColorLayout(0u64, 0, 0));
    return box_entry_frame(source, GraphBuilt(address(), graph.uses_r15), allocation, storage,
        TileFrameLayout(0u64, Span(address(), 0u64, 0u64)));
}

extern "C" address prepare_map_frame(EntryFrameSource source, u32 tile_scope, TileEntryPhases phases) on cpu
    requires nonzero(source.ir.inspect)
    requires nonzero(phases.live) requires nonzero(phases.scalar)
{
    let graph = graph_create(source.request, source.ir);
    usize phase = 0u64;
    while (phase < phases.count) {
        graph_phase_interference(graph.state, phases.live(phases.context, phase));
        phase += 1u64;
    }
    let locals = unsafe_position<GraphRequest>(source.request).locals;
    let allocation = finish_scalar(graph.state, tile_scope, locals);
    let empty = Span(address(), 0u64, 0u64);
    FrameSaveLayout storage = FrameSaveLayout(SavedLayout(0u64, 0u64, 0, 0), 0u64, 0u64);
    TileFrameLayout tile = TileFrameLayout(0u64, empty);
    if (tile_scope != 0) {
        storage = frame_save_layout(allocation.layout, ColorLayout(0u64, 0, 0));
        let layout = TileFrameSource(phases.count, allocation.positions.registers, allocation.positions.rows.count,
            phases.context, phases.live, phases.scalar);
        tile = tile_frame(storage.end, u64(source.workgroup), source.shared, layout);
    }
    return box_entry_frame(source, graph, allocation, storage, tile);
}

extern "C" void release_entry_frame(address frame) on cpu {
    if (frame == address()) { return; }
    let loaded = unsafe_position<EntryFrame>(frame);
    if (loaded.graph != address()) { graph_release(loaded.graph); }
    color_places_drop(loaded.addresses.values.positions.rows);
    drop_tile_private(loaded.private_slots);
    free_handle(frame);
}

extern "C" RangeBodyProduct emit_map_entry(address frame, MapEntryInput input, EntryEmitter host) on cpu
    requires nonzero(input.phase) requires nonzero(host.ir.inspect)
    requires nonzero(host.publish) requires nonzero(host.observe) {
    let loaded = unsafe_position<EntryFrame>(frame);
    unsafe_position<EntryFrame>(frame).graph = address();
    Span empty = Span(address(), 0u64, 0u64);
    PreparedPacket plan = PreparedPacket(PacketPlanView(empty, ColorPositions(empty, 0u64)), ColorLayout(0u64, 0, 0));
    ScalarValueHost values = ScalarValueHost(host.ir, loaded.addresses.values.positions, loaded.addresses.values.registers);
    IndexedAddressHost addresses = IndexedAddressHost(values, loaded.addresses.tiles,
        loaded.addresses.buffer_bytes, loaded.addresses.stride_field, loaded.addresses.workgroup);
    PacketPlanHost planning = PacketPlanHost(host.ir, input.strides, input.written, values.registers);
    bool packet = prepare_packet(loaded.graph, input.code, input.tile_scope, input.selected, address_of(plan), planning);
    graph_release(loaded.graph);
    FrameSaveLayout storage = loaded.storage;
    u64 data_end = loaded.data_end;
    if (input.tile_scope == 0) {
        storage = frame_save_layout(loaded.scalar, plan.layout);
        data_end = storage.end;
    }
    TileBodyHost tile = TileBodyHost(host.reads, loaded.private_slots, u32(storage.end), host.observe);
    ScalarBodyHost scalar = ScalarBodyHost(host.code, host.publish, addresses, address(), tile,
        host.abi_scalar_offset, host.abi_field_offset, host.textures, host.buffer_count);
    MapRangeInput range = MapRangeInput(input.code, input.inputs, input.phase_count, input.binding,
        input.word, input.selected, input.tile_scope, storage, data_end);
    MapRangeHost emitter = MapRangeHost(host.emitter, input.plan, scalar, input.phase);
    RangeBodyProduct result = emit_map_range(range, emitter, packet ? address_of(plan.view) : address());
    if (packet) {
        packet_plan_drop(plan.view.code);
        color_places_drop(plan.view.positions.rows);
    }
    return result;
}

extern "C" RangeBodyProduct emit_function_entry(address frame, address context, FunctionEntryInput input,
    cfn<void,address,address,u32> publish, EntryEmitter host) on cpu
    requires nonzero(publish) requires nonzero(host.ir.inspect)
    requires nonzero(host.publish) requires nonzero(host.observe) {
    let loaded = unsafe_position<EntryFrame>(frame);
    ScalarValueHost values = ScalarValueHost(host.ir, loaded.addresses.values.positions, loaded.addresses.values.registers);
    IndexedAddressHost addresses = IndexedAddressHost(values, loaded.addresses.tiles,
        loaded.addresses.buffer_bytes, loaded.addresses.stride_field, loaded.addresses.workgroup);
    TileBodyHost tile = TileBodyHost(host.reads, loaded.private_slots, u32(loaded.storage.end), host.observe);
    ScalarBodyHost scalar = ScalarBodyHost(host.code, host.publish, addresses, address(), tile,
        host.abi_scalar_offset, host.abi_field_offset, host.textures, host.buffer_count);
    u32 flags = (input.fallible != 0 ? 1 : 0) | (loaded.uses_r15 << 1);
    FunctionCodeInput code_input = FunctionCodeInput(loaded.storage, input.code, host.emitter, input.result,
        flags, input.parameters, input.inputs, input.outputs);
    FunctionCode compiled = emit_function_code(context, code_input, publish, scalar);
    return RangeBodyProduct(compiled.status, compiled.oversized);
}

extern "C" CollectivePlan begin_collective(CpuRangePass pass, u32 value_bytes, u32 has_head,
    u32 counted, usize buffers) on cpu {
    CpuRangePlan plan = cpu_range_plan(pass, value_bytes, has_head, counted, buffers);
    address ptr = alloc_handle(size_of<CollectiveState>());
    unsafe_position<CollectiveState>(ptr) = CollectiveState(plan, CpuRangeBody(array<usize,2>(0u64, 0u64), 0u64, 0));
    return CollectivePlan(ptr, plan.project, plan.identity, plan.buffer_count);
}

extern "C" void release_collective(address state) on cpu {
    free_handle(state);
}

extern "C" void prepare_collective_body(address state, CpuRangeInput input, address context,
    CpuRangeHost writer, RangePlacement placement) on cpu
    requires nonzero(writer.ir.inspect) requires nonzero(writer.reg) requires nonzero(writer.local)
    requires nonzero(writer.emit) requires nonzero(writer.move_block) requires nonzero(writer.take)
    requires nonzero(writer.size) requires nonzero(placement.place) {
    let plan = unsafe_position<CollectiveState>(state).plan;
    CpuRangeBody body = cpu_range_body(input, plan, context, writer, placement.live);
    let code = placement.place(context, address_of(body.ends[0]));
    let start = body.ends[0];
    let end = body.ends[1];
    let recurrence = unsafe_address(address_bits(code.data) + start * code.stride);
    private_range_live(Span(recurrence, end - start, code.stride), placement.live, writer.ir);
    unsafe_position<CollectiveState>(state).body = body;
}

extern "C" RangeBodyProduct emit_custom_entry(address frame, address state, Span code, Span summary,
    EntryEmitter host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.publish) requires nonzero(host.observe) {
    let loaded = unsafe_position<EntryFrame>(frame);
    let collective = unsafe_position<CollectiveState>(state);
    ScalarValueHost values = ScalarValueHost(host.ir, loaded.addresses.values.positions, loaded.addresses.values.registers);
    IndexedAddressHost addresses = IndexedAddressHost(values, loaded.addresses.tiles,
        loaded.addresses.buffer_bytes, loaded.addresses.stride_field, loaded.addresses.workgroup);
    TileBodyHost tile = TileBodyHost(host.reads, loaded.private_slots, u32(loaded.storage.end), host.observe);
    ScalarBodyHost scalar = ScalarBodyHost(host.code, host.publish, addresses, address(), tile,
        host.abi_scalar_offset, host.abi_field_offset, host.textures, host.buffer_count);
    CustomRangeInput range = CustomRangeInput(code, summary, collective.body, collective.plan, loaded.storage);
    return emit_custom_range(host.emitter, range, scalar);
}
