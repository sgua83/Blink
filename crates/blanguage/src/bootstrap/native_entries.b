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

EntryFrame make_entry_frame(EntryFrameSource source, Host ir, GraphBuilt graph, ScalarAllocation allocation,
    FrameSaveLayout storage, TileFrameLayout tile) on cpu {
    let request = unsafe_position<GraphRequest>(source.request);
    let values = ScalarValueHost(ir, allocation.positions, request.registers.data);
    let tiles = TileSlots(source.tiles, source.shared);
    let addresses = IndexedAddressHost(values, tiles, source.buffer_bytes, source.stride_field, source.workgroup);
    return EntryFrame(graph.state, allocation.layout, storage, tile.end,
        tile.private_slots, addresses, graph.uses_r15);
}

EntryFrame prepare_scalar_frame(EntryFrameSource source, Host ir, Span inputs, Span outputs) on cpu
    requires nonzero(ir.inspect)
{
    let graph = prepare_function_graph(source.request, inputs, outputs, ir);
    let locals = unsafe_position<GraphRequest>(source.request).locals;
    let allocation = finish_scalar(graph.state, 0, locals);
    graph_release(graph.state);
    let storage = frame_save_layout(allocation.layout, ColorLayout(0u64, 0, 0));
    return make_entry_frame(source, ir, GraphBuilt(address(), graph.uses_r15), allocation, storage,
        TileFrameLayout(0u64, Span(address(), 0u64, 0u64)));
}

EntryFrame prepare_map_frame(EntryFrameSource source, Host ir, MapEntryInput input) on cpu
    requires nonzero(ir.inspect)
    requires nonzero(input.live) requires nonzero(input.scalar)
{
    let graph = graph_create(source.request, ir);
    usize phase = 0u64;
    while (phase < input.phase_count) {
        graph_phase_interference(graph.state, input.live(input.plan, phase));
        phase += 1u64;
    }
    let locals = unsafe_position<GraphRequest>(source.request).locals;
    let allocation = finish_scalar(graph.state, input.tile_scope, locals);
    let empty = Span(address(), 0u64, 0u64);
    FrameSaveLayout storage = FrameSaveLayout(SavedLayout(0u64, 0u64, 0, 0), 0u64, 0u64);
    TileFrameLayout tile = TileFrameLayout(0u64, empty);
    if (input.tile_scope != 0) {
        storage = frame_save_layout(allocation.layout, ColorLayout(0u64, 0, 0));
        let layout = TileFrameSource(input.phase_count, allocation.positions.registers, allocation.positions.rows.count,
            input.plan, input.live, input.scalar);
        tile = tile_frame(storage.end, u64(source.workgroup), source.shared, layout);
    }
    return make_entry_frame(source, ir, graph, allocation, storage, tile);
}

void drop_entry_frame(EntryFrame loaded) on cpu {
    if (loaded.graph != address()) { graph_release(loaded.graph); }
    color_places_drop(loaded.addresses.values.positions.rows);
    drop_tile_private(loaded.private_slots);
}

extern "C" RangeBodyProduct emit_map_entry(EntryFrameSource frame, MapEntryInput input, EntryEmitter host) on cpu
    requires nonzero(input.phase) requires nonzero(input.live) requires nonzero(input.scalar)
    requires nonzero(host.ir.inspect) requires nonzero(host.publish) requires nonzero(host.observe) {
    let code = unsafe_position<GraphRequest>(frame.request).code;
    EntryFrame loaded = prepare_map_frame(frame, host.ir, input);
    Span empty = Span(address(), 0u64, 0u64);
    PreparedPacket plan = PreparedPacket(PacketPlanView(empty, ColorPositions(empty, 0u64)), ColorLayout(0u64, 0, 0));
    ScalarValueHost values = ScalarValueHost(host.ir, loaded.addresses.values.positions, loaded.addresses.values.registers);
    IndexedAddressHost addresses = IndexedAddressHost(values, loaded.addresses.tiles,
        loaded.addresses.buffer_bytes, loaded.addresses.stride_field, loaded.addresses.workgroup);
    PacketPlanHost planning = PacketPlanHost(host.ir, input.strides, input.written, values.registers);
    bool packet = prepare_packet(loaded.graph, code, input.tile_scope, input.selected, address_of(plan), planning);
    graph_release(loaded.graph);
    loaded.graph = address();
    FrameSaveLayout storage = loaded.storage;
    u64 data_end = loaded.data_end;
    if (input.tile_scope == 0) {
        storage = frame_save_layout(loaded.scalar, plan.layout);
        data_end = storage.end;
    }
    TileBodyHost tile = TileBodyHost(host.reads, loaded.private_slots, u32(storage.end), host.observe);
    ScalarBodyHost scalar = ScalarBodyHost(host.code, host.publish, addresses, address(), tile,
        host.abi_scalar_offset, host.abi_field_offset, host.textures, host.buffer_count);
    MapRangeInput range = MapRangeInput(code, input.inputs, input.phase_count, input.binding,
        input.word, input.selected, input.tile_scope, storage, data_end);
    MapRangeHost emitter = MapRangeHost(host.emitter, input.plan, scalar, input.phase);
    RangeBodyProduct result = emit_map_range(range, emitter, packet ? address_of(plan.view) : address());
    if (packet) {
        packet_plan_drop(plan.view.code);
        color_places_drop(plan.view.positions.rows);
    }
    drop_entry_frame(loaded);
    return result;
}

extern "C" RangeBodyProduct emit_function_entry(EntryFrameSource frame, address context, FunctionEntryInput input,
    cfn<void,address,address,u32> publish, EntryEmitter host) on cpu
    requires nonzero(publish) requires nonzero(host.ir.inspect)
    requires nonzero(host.publish) requires nonzero(host.observe) {
    let code = unsafe_position<GraphRequest>(frame.request).code;
    let loaded = prepare_scalar_frame(frame, host.ir, input.inputs, input.outputs);
    ScalarValueHost values = ScalarValueHost(host.ir, loaded.addresses.values.positions, loaded.addresses.values.registers);
    IndexedAddressHost addresses = IndexedAddressHost(values, loaded.addresses.tiles,
        loaded.addresses.buffer_bytes, loaded.addresses.stride_field, loaded.addresses.workgroup);
    TileBodyHost tile = TileBodyHost(host.reads, loaded.private_slots, u32(loaded.storage.end), host.observe);
    ScalarBodyHost scalar = ScalarBodyHost(host.code, host.publish, addresses, address(), tile,
        host.abi_scalar_offset, host.abi_field_offset, host.textures, host.buffer_count);
    u32 flags = (input.fallible != 0 ? 1 : 0) | (loaded.uses_r15 << 1);
    FunctionCodeInput code_input = FunctionCodeInput(loaded.storage, code, host.emitter, input.result,
        flags, input.parameters, input.inputs, input.outputs);
    FunctionCode compiled = emit_function_code(context, code_input, publish, scalar);
    drop_entry_frame(loaded);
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
    CpuRangeHost writer, address live, cfn<Span,address,address> place) on cpu
    requires nonzero(writer.ir.inspect) requires nonzero(writer.reg) requires nonzero(writer.local)
    requires nonzero(writer.emit) requires nonzero(writer.move_block) requires nonzero(writer.take)
    requires nonzero(writer.size) requires nonzero(place) {
    let plan = unsafe_position<CollectiveState>(state).plan;
    CpuRangeBody body = cpu_range_body(input, plan, context, writer, live);
    let code = place(context, address_of(body.ends[0]));
    let start = body.ends[0];
    let end = body.ends[1];
    let recurrence = unsafe_address(address_bits(code.data) + start * code.stride);
    private_range_live(Span(recurrence, end - start, code.stride), live, writer.ir);
    unsafe_position<CollectiveState>(state).body = body;
}

extern "C" RangeBodyProduct emit_custom_entry(EntryFrameSource frame, address state, Span summary,
    EntryEmitter host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.publish) requires nonzero(host.observe) {
    let code = unsafe_position<GraphRequest>(frame.request).code;
    let empty = Span(address(), 0u64, 0u64);
    let loaded = prepare_scalar_frame(frame, host.ir, empty, empty);
    let collective = unsafe_position<CollectiveState>(state);
    ScalarValueHost values = ScalarValueHost(host.ir, loaded.addresses.values.positions, loaded.addresses.values.registers);
    IndexedAddressHost addresses = IndexedAddressHost(values, loaded.addresses.tiles,
        loaded.addresses.buffer_bytes, loaded.addresses.stride_field, loaded.addresses.workgroup);
    TileBodyHost tile = TileBodyHost(host.reads, loaded.private_slots, u32(loaded.storage.end), host.observe);
    ScalarBodyHost scalar = ScalarBodyHost(host.code, host.publish, addresses, address(), tile,
        host.abi_scalar_offset, host.abi_field_offset, host.textures, host.buffer_count);
    CustomRangeInput range = CustomRangeInput(code, summary, collective.body, collective.plan, loaded.storage);
    RangeBodyProduct result = emit_custom_range(host.emitter, range, scalar);
    drop_entry_frame(loaded);
    return result;
}
