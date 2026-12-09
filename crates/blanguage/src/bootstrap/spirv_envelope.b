module bootstrap.spirv_envelope;
import bootstrap.spirv_custom_collective;
import bootstrap.spirv_sort;
import bootstrap.spirv_tile;
import spirv.scan_roles;

const u32 ENTRY_MAP=0;

const u32 ENTRY_REDUCE=1;

const u32 ENTRY_SCAN=2;

const u32 ENTRY_SEGMENTED=3;

const u32 ENTRY_COMPACT=4;

const u32 ENTRY_SORT=5;

const u32 ENTRY_CUSTOM_SCAN=6;

const u32 ENTRY_CUSTOM_SEGMENTED=7;

const u32 ENTRY_CUSTOM_REDUCE=8;

bool argument_pass(EntryPass pass) on cpu {
    return pass == EntryPass::DispatchArguments || pass == EntryPass::SelectionArguments;
}

bool rank_pass(EntryPass pass) on cpu {
    return pass == EntryPass::SortHistogram || pass == EntryPass::SortScatter;
}

extern "C" ShaderPass shader_pass(EntryPass kind, usize parameter, u32 word) on cpu {
    bool numeric = kind == EntryPass::Main || kind == EntryPass::ReductionTail || kind == EntryPass::ScanTail
        || kind == EntryPass::ScanAdd || kind == EntryPass::ScanRootAdd || kind == EntryPass::SegmentedSingleGroup;
    return ShaderPass(kind, u32(numeric), parameter, word, u32(argument_pass(kind)));
}

u32 shader_entry_descriptor(address streams, usize binding) on cpu {
    return block_register(unsafe_position<ShaderStreams>(streams).resources.data, binding);
}

PageInputs shader_entry_page(address streams, u32 page_bytes, u32 descriptor,
    u32 index, u32 word, u32 has_word) on cpu {
    u32 table = unsafe_position<ShaderStreams>(streams).resource_ids.table_pointer;
    return PageInputs(table, shader_physical_pointer(streams, BuiltinScalar::U64),
        descriptor, 0, 0, 0, index, word, has_word, 0, page_bytes);
}

DispatchPush shader_entry_push(address streams, u32 zero) on cpu {
    u32 pointer = unsafe_position<ShaderStreams>(streams).resource_ids.push_pointer;
    u32 block = unsafe_position<ShaderStreams>(streams).resource_ids.push;
    return DispatchPush(shader_scalar_id(streams, BuiltinScalar::U32), pointer, block, zero);
}

u32 shader_invocation_ids(address streams) on cpu {
    ShaderResourceIds ids = unsafe_position<ShaderStreams>(streams).resource_ids;
    u32 first = shader_ids(streams, 2);
    address body = shader_body_tail(streams, 9u64);
    u64 words = read_shader_index(ids.index_type, shader_scalar_id(streams, BuiltinScalar::U32),
        ids.global, first, first + 1, body);
    finish_shader_body(streams, words);
    return first;
}

u32 shader_entry_continuation(address streams, u32 descriptor, u32 bytes) on cpu {
    u32 id = shader_ids(streams, 1);
    declare_dispatch_continuation(shader_scalar_id(streams, BuiltinScalar::U64), id,
        descriptor, bytes, unsafe_position<ShaderStreams>(streams));
    return id;
}

DispatchLayout shader_entry_layout(address streams, ShaderBodyDomain domain) on cpu {
    u32 table = unsafe_position<ShaderStreams>(streams).resource_ids.table_pointer;
    u32 descriptor = shader_entry_descriptor(streams, domain.indirect);
    return DispatchLayout(table, shader_physical_pointer(streams, BuiltinScalar::U64),
        shader_physical_pointer(streams, BuiltinScalar::U32), descriptor,
        domain.width, domain.width_shift, domain.record_bytes);
}

u32 open_shader_dispatch(address streams, u32 invocation, u32 zero) on cpu {
    u32 bool_type = shader_scalar_id(streams, BuiltinScalar::Bool);
    u32 first = shader_ids(streams, 3);
    u32 end = first + 2;
    address head = shader_body_tail(streams, 14u64);
    ControlWords opened = open_index_selection(bool_type, first, invocation, zero, false, first + 1, end, head);
    finish_shader_body(streams, opened.words);
    return end;
}

void write_shader_dispatch(address streams, DispatchGrid grid, u32 count, u32 end) on cpu {
    u32 next = shader_next_id(streams);
    address body = shader_body_tail(streams, dispatch_grid_capacity(grid) + 4u64);
    DispatchValue emitted = encode_dispatch_grid(grid, count, next, body);
    StageCursor out = StageCursor(body, emitted.words, emitted.next);
    stage_close(out, end);
    finish_shader_body(streams, out.words);
    shader_ids(streams, out.next - next);
    unsafe_position<ShaderStreams>(streams).current_label = end;
}

u32 shader_dispatch_histogram(address streams, u32 id, u32 bytes, bool sort) on cpu {
    if (!sort) { return 0; }
    return shader_entry_continuation(streams, id, bytes);
}

PageInputs shader_dispatch_prefix(address streams, u32 zero, ShaderBodyDomain domain) on cpu {
    if (domain.has_prefix == 0) {
        return shader_entry_page(streams, domain.page_bytes, 0, zero, domain.prefix_word, domain.has_prefix);
    }
    u32 descriptor = shader_entry_descriptor(streams, domain.prefix_binding);
    return shader_entry_page(streams, domain.page_bytes, descriptor, zero, domain.prefix_word, domain.has_prefix);
}

bool shader_dispatch_levels(ShaderBodyDomain domain, bool collective) on cpu {
    return collective && (domain.has_fixed == 0 || domain.scan_count > domain.scan_width);
}

void shader_entry_arguments(address streams, ShaderBodyDomain domain, bool sort, bool collective,
    u32 invocation) on cpu {
    u32 histogram = shader_dispatch_histogram(streams, domain.continuation_id, domain.continuation_bytes, sort);
    u32 zero = shader_constant(streams, BuiltinScalar::U32, 0u64);
    PageInputs prefix = shader_dispatch_prefix(streams, zero, domain);
    DispatchLayout layout = shader_entry_layout(streams, domain);
    DispatchPush push = shader_entry_push(streams, zero);

    u32 end = open_shader_dispatch(streams, invocation, zero);
    bool levels = shader_dispatch_levels(domain, collective);
    ScalarHost host = ScalarHost(address(), streams);
    DispatchArguments arguments = read_dispatch_arguments(prefix, push, domain.fixed,
        domain.has_fixed, domain.count_word, levels, host);
    DispatchGrid grid = prepare_dispatch_grid(layout, arguments.max_x, arguments.max_y, arguments.capacity,
        collective, 0, histogram, host);
    write_shader_dispatch(streams, grid, arguments.count, end);
}

PrefixIndexWords shader_entry_linear(address streams, u32 invocation) on cpu {
    u32 zero = shader_constant(streams, BuiltinScalar::U32, 0u64);
    u32 one = shader_constant(streams, BuiltinScalar::U32, 1u64);
    u32 next = shader_next_id(streams);
    return encode_linear_index(shader_entry_push(streams, zero), shader_scalar_id(streams, BuiltinScalar::U64),
        shader_scalar_id(streams, BuiltinScalar::Bool), invocation, one, next, shader_body_tail(streams, 46u64));
}

PrefixIndexWords shader_entry_prefix(read ShaderBodyInput input, u32 gid, bool collective) on cpu {
    address streams = input.streams;
    u32 three = shader_constant(streams, BuiltinScalar::U32, 3u64);
    u32 zero = shader_constant(streams, BuiltinScalar::U32, 0u64);
    u32 one = shader_constant(streams, BuiltinScalar::U32, 1u64);
    DispatchPush push = shader_entry_push(streams, zero);
    u32 next = shader_next_id(streams);
    PayloadRead count = dispatch_count_index(push, one, three, next, shader_body_tail(streams, 15u64));
    finish_shader_body(streams, count.words);
    shader_ids(streams, count.next - next);
    u32 descriptor = shader_entry_descriptor(streams, input.domain.indirect);
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, descriptor, count.value, 0, 1);
    ScalarHost host = ScalarHost(address(), streams);
    u32 count_pointer = locate_scalar(page, physical_shape(BuiltinScalar::U32), host).pointer;
    u32 width = collective ? shader_constant(streams, BuiltinScalar::U32, u64(input.domain.width)) : 0;
    u32 wide = shader_constant(streams, BuiltinScalar::U64, u64(input.domain.width));
    ShaderResourceIds ids = unsafe_position<ShaderStreams>(streams).resource_ids;
    PrefixIndexEmission index = PrefixIndexEmission(push.uint_type, shader_scalar_id(streams, BuiltinScalar::U64),
        shader_scalar_id(streams, BuiltinScalar::Bool), ids.index_type, gid, gid + 1, ids.num_groups, count_pointer,
        width, wide, zero, one, u32(collective), shader_next_id(streams));
    return encode_prefix_index(index, shader_body_tail(streams, collective ? 134u64 : 88u64));
}

ShaderInvocation shader_entry_invocation(read ShaderBodyInput input, u32 gid) on cpu {
    address streams = input.streams;
    bool prefixed = unsafe_position<ShaderStreams>(streams).resource_ids.num_groups != 0;
    bool collective = input.operation != ENTRY_MAP || (input.selection != 0 && input.pass != EntryPass::Main);
    PrefixIndexWords index = prefixed ? shader_entry_prefix(input, gid, collective) : shader_entry_linear(streams, gid + 1);
    finish_shader_body(streams, index.words);
    unsafe_position<ShaderStreams>(streams).next_id = index.next;
    unsafe_position<ShaderStreams>(streams).index = index.index;
    if (index.label != 0) { unsafe_position<ShaderStreams>(streams).current_label = index.label; }
    return ShaderInvocation(index.count, index.active, array<u32,2>(index.groups_x, index.groups_y),
        0, input.run, input.end, input.shared, input.shared_pointer);
}

u32 shader_workgroup_lane(read ShaderBodyInput input) on cpu {
    address streams = input.streams;
    u32 lane = shader_ids(streams, 1);
    address body = shader_body_tail(streams, 4u64);
    finish_shader_body(streams, plain_load(body, 0u64, shader_scalar_id(streams, BuiltinScalar::U32), lane, input.local_input));
    return lane;
}

void open_shader_invocation(address streams, ShaderInvocation invocation) on cpu {
    address body = shader_body_tail(streams, 9u64);
    finish_control_words(streams, open_selection(invocation.end, invocation.active, invocation.run, invocation.end, body));
}

void close_shader_invocation(address streams, ShaderInvocation invocation, u32 reaches) on cpu {
    address body = shader_body_tail(streams, 4u64);
    finish_control_words(streams, next_control_block(invocation.end, invocation.end, reaches, body));
}

void shader_selection_index(read ShaderBodyInput input) on cpu {
    address streams = input.streams;
    u32 descriptor = shader_entry_descriptor(streams, input.domain.selection_binding);
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, descriptor, unsafe_position<ShaderStreams>(streams).index, 0, 1);
    u32 pointer = locate_scalar(page, physical_shape(BuiltinScalar::U32), ScalarHost(address(), streams)).pointer;
    u32 value = shader_ids(streams, 1);
    address body = shader_body_tail(streams, 6u64);
    finish_shader_body(streams, aligned_load(body, 0u64, shader_scalar_id(streams, BuiltinScalar::U32), value, pointer, 4));
    unsafe_position<ShaderStreams>(streams).index = value;
}

void shader_entry_scatter(read ShaderBodyInput input, ShaderInvocation invocation) on cpu {
    address streams = input.streams;
    u32 first = shader_entry_continuation(streams, input.domain.continuation_id, input.domain.continuation_bytes);
    DispatchLayout layout = shader_entry_layout(streams, input.domain);
    u32 target = shader_entry_descriptor(streams, input.domain.selection_binding);
    u32 source = shader_entry_descriptor(streams, input.selection_source);
    PageInputs flag = shader_entry_page(streams, input.domain.page_bytes, source, unsafe_position<ShaderStreams>(streams).index, input.selection_word, 1);
    ScalarHost host = ScalarHost(address(), streams);
    PageAddress prepared = prepare_page(flag, shader_physical_pointer(streams, BuiltinScalar::U32), host);
    ScatterInput scatter = ScatterInput(prepared, invocation.count, invocation.active,
        shader_scalar_id(streams, BuiltinScalar::Bool), shader_entry_descriptor(streams, input.selection_target));
    u32 label = encode_index_scatter(scatter, target, layout, invocation.groups[0], invocation.groups[1], first, host);
    unsafe_position<ShaderStreams>(streams).current_label = label;
}

// These node tags identify the original Buffer and (word, scalar, order) IR rows.
const u32 TRANSFER_BUFFER = 20;

const u32 TRANSFER_SORT_KEY = 42;

Node transfer_row(Span rows, usize index, u32 kind) on cpu {
    return Node(unsafe_address(address_bits(rows.data) + index * rows.stride), kind);
}

RecordCopyPlan shader_record_copy(read ShaderBodyInput input, Host ir, usize source, usize target) on cpu
    requires nonzero(ir.inspect) {
    View layout = ir.inspect(transfer_row(input.buffers, source, TRANSFER_BUFFER));
    if (layout.a == 0u64) { return RecordCopyPlan::Empty(); }
    address streams = input.streams;
    u32 bytes = layout.b == 1u64 ? 1 : (layout.b == 2u64 ? 2 : 4);
    BuiltinScalar scalar = bytes == 1 ? BuiltinScalar::U8 :
        (bytes == 2 ? BuiltinScalar::U16 : BuiltinScalar::U32);
    u32 count = u32(layout.a) / bytes;
    u32 step = count > 1 ? shader_constant(streams, BuiltinScalar::U64, u64(bytes)) : 0;
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, shader_entry_descriptor(streams, source), index, 0, 0);
    PageAddress from = prepare_page(page, shader_physical_pointer(streams, scalar), ScalarHost(address(), streams));
    return RecordCopyPlan::Copy(RecordCopy(from, shader_entry_descriptor(streams, target),
        shader_scalar_id(streams, scalar), bytes, count, step));
}

void finish_record_stage(address streams, StageWords emitted) on cpu {
    finish_shader_body(streams, emitted.words);
    unsafe_position<ShaderStreams>(streams).next_id = emitted.next;
    unsafe_position<ShaderStreams>(streams).current_label = emitted.label;
}

void shader_sort_key(read ShaderBodyInput input, Host ir, View sort, u32 active, bool first) on cpu
    requires nonzero(ir.inspect) {
    usize key_index = first ? sort.second.count - 1u64 : input.sort_parameter;
    View key = ir.inspect(transfer_row(sort.second, key_index, TRANSFER_SORT_KEY));
    address streams = input.streams;
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    PageInputs target = shader_entry_page(streams, input.domain.page_bytes, shader_entry_descriptor(streams, sort.b), index, 0, 1);
    PageInputs source = shader_entry_page(streams, input.domain.page_bytes, shader_entry_descriptor(streams, sort.a), index, u32(key.a), 1);
    u32 label = sort_initialize(SortKeyInput(target, source, BuiltinScalar(key.tag), u32(key.d), u32(first), active),
        ScalarHost(address(), streams));
    unsafe_position<ShaderStreams>(streams).current_label = label;
}

void shader_sort_gather(read ShaderBodyInput input, Host ir, View sort, u32 active) on cpu
    requires nonzero(ir.inspect) {
    RecordCopyPlan layout = shader_record_copy(input, ir, sort.a, sort.b);
    address streams = input.streams;
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    u32 descriptor = shader_entry_descriptor(streams, input.domain.selection_binding);
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, descriptor, index, 4, 1);
    PageAddress indices = prepare_page(page, shader_physical_pointer(streams, BuiltinScalar::U32), ScalarHost(address(), streams));
    // The active branch, index load, and complete physical record.
    address body = shader_body_tail(streams, 128u64 + record_copy_capacity(layout));
    finish_record_stage(streams, encode_sort_gather(indices, layout, active, body));
}

void shader_compact_scatter(read ShaderBodyInput input, Host ir, View compact, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) {
    address streams = input.streams;
    u32 count_word = shader_constant(streams, BuiltinScalar::U32, u64(unsafe_position<u32>(compact.second.data)));
    u32 counter = shader_entry_descriptor(streams, unsafe_position<usize>(compact.first.data));
    RecordCopyPlan layout = shader_record_copy(input, ir, compact.a, compact.b);
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    u32 source = shader_entry_descriptor(streams, compact.c);
    PageInputs flag = shader_entry_page(streams, input.domain.page_bytes, source, index, u32(compact.d), 1);
    PageAddress prepared = prepare_page(flag, shader_physical_pointer(streams, BuiltinScalar::U32), ScalarHost(address(), streams));
    ScatterInput scatter = ScatterInput(prepared, invocation.count, invocation.active,
        shader_scalar_id(streams, BuiltinScalar::Bool), shader_entry_descriptor(streams, input.domain.selection_binding));
    // The fixed scatter control, both stores, and the complete physical record.
    address body = shader_body_tail(streams, 554u64 + record_copy_capacity(layout));
    finish_record_stage(streams, encode_record_scatter(scatter, address_of(layout), counter, count_word, body));
}

void shader_entry_sort_rank(read ShaderBodyInput input, ShaderInvocation invocation, View sort, bool histogram) on cpu {
    address streams = input.streams;
    u32 index = unsafe_position<ShaderStreams>(streams).index;
    PageInputs page = shader_entry_page(streams, input.domain.page_bytes, shader_entry_descriptor(streams, sort.a), index, 0, 0);
    PageAddress source = prepare_page(page, shader_physical_pointer(streams, BuiltinScalar::U32), ScalarHost(address(), streams));
    PageAddress totals = source;
    totals.descriptor = shader_entry_descriptor(streams, input.domain.selection_binding);
    PageAddress target = source;
    target.descriptor = shader_entry_descriptor(streams, sort.b);
    u32 zero = shader_constant(streams, BuiltinScalar::U32, 0u64);
    u32 one = shader_constant(streams, BuiltinScalar::U32, 1u64);
    DispatchScalars scalars = DispatchScalars(shader_scalar_id(streams, BuiltinScalar::U32),
        shader_scalar_id(streams, BuiltinScalar::Bool), zero, one);
    u32 shift = shader_constant(streams, BuiltinScalar::U32, u64(u32(input.sort_parameter)));
    u32 width = shader_constant(streams, BuiltinScalar::U32, 64u64);
    u32 wave_width = shader_constant(streams, BuiltinScalar::U32, 32u64);
    u32 bins = shader_constant(streams, BuiltinScalar::U32, 16u64);
    u32 mask = shader_constant(streams, BuiltinScalar::U32, 15u64);
    array<u32,4> bits = array<u32,4>(one, shader_constant(streams, BuiltinScalar::U32, 2u64),
        shader_constant(streams, BuiltinScalar::U32, 4u64), shader_constant(streams, BuiltinScalar::U32, 8u64));
    u32 subgroup_scope = shader_constant(streams, BuiltinScalar::U32, 3u64);
    u32 workgroup_scope = bits[1];
    u32 semantics = shader_constant(streams, BuiltinScalar::U32, 0x108u64);
    u32 step = shader_constant(streams, BuiltinScalar::U64, 4u64);
    SortRankEmission rank = SortRankEmission(source, totals, target, scalars, u32(histogram), invocation.count,
        index, shader_label(streams), input.rank_inputs[0], input.rank_inputs[1], input.ballot_type,
        invocation.shared, invocation.shared_pointer, shift, width, wave_width, bins, mask, bits,
        subgroup_scope, workgroup_scope, semantics, step, shader_next_id(streams));
    StageWords emitted = encode_sort_rank(rank, shader_body_tail(streams, 1024u64));
    finish_shader_body(streams, emitted.words);
    unsafe_position<ShaderStreams>(streams).next_id = emitted.next;
    unsafe_position<ShaderStreams>(streams).current_label = emitted.label;
}

extern "C" CollectiveComponent count_component(address source, usize index) on cpu {
    return CollectiveComponent(BuiltinScalar::U32, 0);
}

struct ScanParameters {
    Span components;
    usize source;
    usize target;
    u32 source_word;
    u32 target_word;
    CollectiveOperation operation;
};

ScanParameters count_scan(usize source, usize target, u32 source_word) on cpu {
    return ScanParameters(Span(address(), 1u64, 0u64), source, target, source_word, 0, CollectiveOperation::Sum);
}

ScanParameters scan_parameters(View source, Host ir) on cpu requires nonzero(ir.inspect) {
    return ScanParameters(source.first, source.a, source.b, u32(source.c), u32(source.d),
        CollectiveOperation(ir.inspect(source.right).tag));
}

CollectiveBindings shader_scan_bindings(read ShaderBodyInput input, usize source, usize target) on cpu {
    u32 operation = input.operation;
    bool separate = operation == ENTRY_SCAN || operation == ENTRY_CUSTOM_SCAN ||
        operation == ENTRY_SEGMENTED || operation == ENTRY_CUSTOM_SEGMENTED;
    CollectiveSource slots = CollectiveSource(source, target, input.domain.selection_binding, input.scan_source);
    return collective_bindings(input.streams, slots, separate);
}

PageInputs shader_numeric_page(read ShaderBodyInput input, u32 descriptor) on cpu {
    address streams = input.streams;
    return shader_entry_page(streams, input.domain.page_bytes, descriptor,
        unsafe_position<ShaderStreams>(streams).index, 0, 0);
}

NumericDispatch shader_numeric_dispatch(address streams, ShaderInvocation invocation) on cpu {
    return NumericDispatch(invocation.local, invocation.shared, invocation.shared_pointer,
        invocation.active, invocation.count, shader_label(streams));
}

void commit_shader_tree(address streams, TreeExit result) on cpu {
    unsafe_position<ShaderStreams>(streams).next_id = result.next;
    unsafe_position<ShaderStreams>(streams).current_label = result.label;
}

void shader_numeric_scan(read ShaderBodyInput input, ShaderInvocation invocation, ScanParameters scan,
    cfn<CollectiveComponent,address,usize> component, u32 tail) on cpu requires nonzero(component) {
    ShaderInvocation indexed = invocation;
    indexed.local = shader_workgroup_lane(input);
    CollectiveLayout layout = CollectiveLayout(scan.components.data, scan.components.count, component);
    CollectiveBindings bindings = shader_scan_bindings(input, scan.source, scan.target);
    NumericDispatch dispatch = shader_numeric_dispatch(input.streams, indexed);
    NumericGroupInput group = NumericGroupInput(layout, scan.operation, scan.source_word, tail, dispatch);
    NumericScanOptions options = NumericScanOptions(scan.target_word, u32(input.operation == ENTRY_SCAN),
        u32(input.operation == ENTRY_COMPACT || input.selection != 0));
    TreeExit result = emit_numeric_scan(group, bindings, options, shader_numeric_page(input, 0),
        ScalarHost(address(), input.streams));
    commit_shader_tree(input.streams, result);
}

void shader_numeric_prefix(read ShaderBodyInput input, ScanParameters scan,
    cfn<CollectiveComponent,address,usize> component, u32 root, u32 segmented, u32 bytes) on cpu
    requires nonzero(component) {
    CollectiveLayout layout = CollectiveLayout(scan.components.data, scan.components.count, component);
    CollectiveBindings bindings = shader_scan_bindings(input, scan.source, scan.target);
    NumericPrefix prefix = NumericPrefix(layout, scan.operation, scan.target_word, bytes, root, segmented,
        shader_label(input.streams));
    TreeExit result = emit_numeric_prefix(prefix, bindings, shader_numeric_page(input, 0),
        ScalarHost(address(), input.streams));
    commit_shader_tree(input.streams, result);
}

void shader_segmented(read ShaderBodyInput input, View source, Host ir, ShaderInvocation invocation,
    cfn<CollectiveComponent,address,usize> component, bool counted) on cpu
    requires nonzero(ir.inspect) requires nonzero(component) {
    address streams = input.streams;
    CollectiveLayout fields = CollectiveLayout(source.first.data, source.first.count, component);
    SegmentLayout layout = SegmentLayout(fields, CollectiveOperation(ir.inspect(source.right).tag),
        u32(ir.inspect(source.left).a), u32(counted), u32(source.c), u32(source.d),
        unsafe_position<u32>(source.second.data), input.segment_count_word);
    CollectiveSource slots = CollectiveSource(source.a, source.b, input.domain.selection_binding, input.scan_source);
    SegmentDispatch dispatch = SegmentDispatch(invocation.local, invocation.shared, invocation.shared_pointer,
        invocation.active, invocation.count, invocation.run, invocation.end, shader_label(streams));
    TreeExit result = emit_segmented(input.pass, input.single_group, layout, slots, input.segment_counter,
        dispatch, shader_numeric_page(input, 0), ScalarHost(address(), streams));
    commit_shader_tree(streams, result);
}

void shader_numeric_reduce(read ShaderBodyInput input, ShaderInvocation invocation, Host ir,
    cfn<CollectiveComponent,address,usize> component) on cpu requires nonzero(ir.inspect) requires nonzero(component) {
    View reduction = ir.inspect(input.source_operation);
    CollectiveLayout layout = CollectiveLayout(reduction.first.data, reduction.first.count, component);
    NumericDispatch dispatch = shader_numeric_dispatch(input.streams, invocation);
    NumericGroupInput group = NumericGroupInput(layout, CollectiveOperation(ir.inspect(reduction.right).tag),
        u32(reduction.c), u32(input.pass == EntryPass::ReductionTail), dispatch);
    address streams = input.streams;
    ShaderResourceIds ids = unsafe_position<ShaderStreams>(streams).resource_ids;
    NumericOutput output = NumericOutput(reduction.b, u32(reduction.d), ids.push_pointer, ids.push);
    PageInputs page = shader_numeric_page(input, shader_entry_descriptor(streams, reduction.b));
    TreeExit result = emit_numeric_reduction(group, shader_entry_descriptor(streams, reduction.a),
        output, page, ScalarHost(address(), streams));
    commit_shader_tree(streams, result);
}

void body_scan(read ShaderBodyInput input, ShaderInvocation invocation, ScanParameters parameters,
    cfn<CollectiveComponent,address,usize> component, u32 local, u32 tail, u32 root) on cpu
    requires nonzero(component) {
    if (local != 0) {
        shader_numeric_scan(input, invocation, parameters, component, tail);
    } else {
        open_shader_invocation(input.streams, invocation);
        shader_numeric_prefix(input, parameters, component, root, 0, 0);
        close_shader_invocation(input.streams, invocation, 1);
    }
}

void shader_argument_entry(read ShaderBodyInput input, u32 gid, bool collective) on cpu {
    shader_entry_arguments(input.streams, input.domain, input.operation == ENTRY_SORT, collective, gid + 1);
}

void shader_selected_entry(read ShaderBodyInput input, ShaderInvocation invocation) on cpu {
    if (input.pass == EntryPass::SelectionScatter) {
        shader_entry_scatter(input, invocation);
    } else {
        ScanParameters parameters = count_scan(input.selection_source, input.selection_target, input.selection_word);
        body_scan(input, invocation, parameters, c_function(count_component), input.scan_local, u32(input.pass == EntryPass::ScanTail), 0);
    }
}

void shader_sort_entry(read ShaderBodyInput input, Host ir, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) {
    EntryPass pass = input.pass;
    if (pass == EntryPass::Main || pass == EntryPass::SortKey) {
        shader_sort_key(input, ir, ir.inspect(input.source_operation), invocation.active, pass == EntryPass::Main);
    } else if (pass == EntryPass::SortGather) {
        shader_sort_gather(input, ir, ir.inspect(input.source_operation), invocation.active);
    } else if (pass == EntryPass::SortHistogram || pass == EntryPass::SortScatter) {
        shader_entry_sort_rank(input, invocation, ir.inspect(input.source_operation), pass == EntryPass::SortHistogram);
    } else if (pass == EntryPass::SortScan || pass == EntryPass::ScanTail || pass == EntryPass::ScanAdd) {
        View source = ir.inspect(input.source_operation);
        u32 local = u32(pass != EntryPass::ScanAdd);
        body_scan(input, invocation, count_scan(source.a, source.b, 0), c_function(count_component), local, local, 0);
    } else {
        reject_shader(input.streams, ShaderFailure::SortPass);
    }
}

void shader_custom_body(read ShaderBodyInput input, Host ir, ShaderBodySource sources, ShaderInvocation invocation,
    CustomCollectivePhase phase) on cpu
    requires nonzero(ir.inspect) requires nonzero(sources.component)
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary) {
    CustomKernel kernel = unsafe_position<CustomKernel>(input.custom_kernel);
    View source = ir.inspect(input.source_operation);
    View value = ir.inspect(source.left);
    bool counted = phase == CustomCollectivePhase::Segmented;
    bool has_head = source.second.count != 0u64;
    u32 head_word = has_head ? unsafe_position<u32>(source.second.data) : 0;
    address streams = input.streams;
    ShaderResourceIds ids = unsafe_position<ShaderStreams>(streams).resource_ids;
    CollectiveLayout fields = CollectiveLayout(kernel.source_fields.data, kernel.source_fields.count, sources.component);
    CustomCollective collective = CustomCollective(fields, u32(value.b), input.pass, phase,
        u32(has_head) + u32(counted), input.single_group, kernel.source_word, kernel.target_word,
        head_word, u32(source.d), source.c, ids.push_pointer, ids.push);
    CollectiveSource slots = CollectiveSource(source.a, source.b, input.domain.selection_binding, input.scan_source);
    usize register_count = sources.block.values.count;
    usize definition_words = register_count / 4u64 + u64(register_count % 4u64 != 0u64);
    let definitions = allocate_collective_words(definition_words);
    address mask = definitions.value;
    clear_workspace(mask, definition_words);
    reduction_prefix_definitions(input.code.parts[0], ir, mask);
    CustomCollectiveHost host = CustomCollectiveHost(sources.block, mask,
        register_count - kernel.combine_registers, register_count,
        CollectiveLayout(kernel.value_fields.data, kernel.value_fields.count, sources.component),
        input.code.parts[1], input.code.parts[2], input.code.parts[3],
        kernel.initial, kernel.source, kernel.projected, kernel.left, kernel.right, kernel.result);
    NumericDispatch dispatch = shader_numeric_dispatch(streams, invocation);
    u32 label = emit_custom_collective(collective, slots, dispatch, shader_numeric_page(input, 0),
        ScalarHost(address(), streams), host);
    if (label != 0) { unsafe_position<ShaderStreams>(streams).current_label = label; }
}

void shader_reduction_entry(read ShaderBodyInput input, Host ir, ShaderBodySource sources, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) requires nonzero(sources.component)
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary) {
    ShaderInvocation indexed = invocation;
    if (input.operation == ENTRY_CUSTOM_SEGMENTED) {
        if (input.scan_local != 0) { indexed.local = shader_workgroup_lane(input); }
        shader_custom_body(input, ir, sources, indexed, CustomCollectivePhase::Segmented);
    } else if (input.operation == ENTRY_SEGMENTED) {
        if (input.pass != EntryPass::ScanAdd && input.scan_local != 0) {
            indexed.local = shader_workgroup_lane(input);
        }
        shader_segmented(input, ir.inspect(input.source_operation), ir, indexed, sources.component, true);
    } else {
        indexed.local = shader_workgroup_lane(input);
        if (input.operation == ENTRY_CUSTOM_REDUCE) {
            shader_custom_body(input, ir, sources, indexed, CustomCollectivePhase::Reduce);
        } else {
            shader_numeric_reduce(input, indexed, ir, sources.component);
        }
    }
}

void shader_compact_entry(read ShaderBodyInput input, Host ir, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) {
    if (input.pass == EntryPass::CompactScatter) {
        shader_compact_scatter(input, ir, ir.inspect(input.source_operation), invocation);
    } else {
        View source = ir.inspect(input.source_operation);
        body_scan(input, invocation, count_scan(source.c, source.b, u32(source.d)),
            c_function(count_component), input.scan_local, u32(input.pass == EntryPass::ScanTail), 0);
    }
}

void shader_scan_entry(read ShaderBodyInput input, Host ir, ShaderBodySource sources, ShaderInvocation invocation) on cpu
    requires nonzero(ir.inspect) requires nonzero(sources.component)
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary) {
    EntryPass pass = input.pass;
    u32 tail = u32(pass == EntryPass::ScanTail);
    u32 root = u32(pass == EntryPass::ScanRootAdd);
    if (input.operation == ENTRY_CUSTOM_SCAN) {
        if (input.scan_local != 0) {
            ShaderInvocation indexed = invocation;
            indexed.local = shader_workgroup_lane(input);
            shader_custom_body(input, ir, sources, indexed, CustomCollectivePhase::Scan);
        } else {
            shader_custom_body(input, ir, sources, invocation, CustomCollectivePhase::ScanAdd);
        }
        return;
    }
    View source = ir.inspect(input.source_operation);
    if (source.second.count == 0u64) {
        body_scan(input, invocation, scan_parameters(source, ir), sources.component, input.scan_local, tail, root);
    } else if (input.scan_local != 0) {
        ShaderInvocation indexed = invocation;
        indexed.local = shader_workgroup_lane(input);
        shader_segmented(input, source, ir, indexed, sources.component, false);
    } else if (pass == EntryPass::ScanAdd) {
        shader_segmented(input, source, ir, invocation, sources.component, false);
    } else if (pass == EntryPass::ScanRootAdd) {
        open_shader_invocation(input.streams, invocation);
        shader_numeric_prefix(input, scan_parameters(source, ir), sources.component, 1, 1, u32(ir.inspect(source.left).a));
        close_shader_invocation(input.streams, invocation, 1);
    } else {
        reject_shader(input.streams, ShaderFailure::SegmentedPass);
    }
}

void shader_map_entry(read ShaderBodyInput input, ShaderBodySource sources, ShaderInvocation invocation) on cpu
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary)
    requires nonzero(sources.phases.load) requires nonzero(sources.phases.phase) {
    address streams = input.streams;
    StructuredHost control = StructuredHost(streams);
    if (input.tile_scope != 0) {
        u32 index = unsafe_position<ShaderStreams>(streams).index;
        PageInputs page = shader_entry_page(streams, input.domain.page_bytes, 0, index, 0, 1);
        address descriptors = unsafe_position<ShaderStreams>(streams).resources.data;
        TileStorage tile = sources.block.tile;
        TileInputLayout layout = TileInputLayout(page, descriptors, tile.planes, invocation.count,
            invocation.active, tile.width, shader_label(streams));
        emit_tile_input(layout, TileInputSource(tile.placed, input.tile_fragments), ScalarHost(address(), streams));
    }
    Span phases = sources.phases.load(sources.phases.context);
    if (phases.count != 0u64) {
        emit_tile_phases(invocation.active, control, TilePhaseHost(phases, sources.phases.phase), sources.block);
        return;
    }
    open_shader_invocation(streams, invocation);
    if (input.selection != 0) { shader_selection_index(input); }
    BlockFlow flow = emit_instruction_block(input.code.parts[0], control, sources.block);
    if (flow != BlockFlow::Error) {
        close_shader_invocation(streams, invocation, u32(flow == BlockFlow::Next));
    }
}

enum ShaderBodyKind:u32 {
    Arguments=0; Selection=1; Sort=2; Scan=3; Reduction=4; Compact=5; Map=6;
};

ShaderBodyKind shader_body_kind(EntryPass pass, u32 selection, u32 operation) on cpu {
    if (pass == EntryPass::DispatchArguments || pass == EntryPass::SelectionArguments) {
        return ShaderBodyKind::Arguments;
    }
    if (selection != 0 && pass != EntryPass::Main) { return ShaderBodyKind::Selection; }
    if (operation == ENTRY_SORT) { return ShaderBodyKind::Sort; }
    if (operation == ENTRY_SCAN || operation == ENTRY_CUSTOM_SCAN) { return ShaderBodyKind::Scan; }
    if (operation == ENTRY_REDUCE || operation == ENTRY_CUSTOM_REDUCE ||
        operation == ENTRY_SEGMENTED || operation == ENTRY_CUSTOM_SEGMENTED) {
        return ShaderBodyKind::Reduction;
    }
    if (operation == ENTRY_COMPACT) { return ShaderBodyKind::Compact; }
    return ShaderBodyKind::Map;
}

void emit_shader_invariants(Span invariants, address streams, BlockHost block) on cpu
    requires nonzero(block.ir.inspect) requires nonzero(block.textures.declaration)
    requires nonzero(block.values.scalar) requires nonzero(block.values.binary) {
    emit_instruction_block(invariants, StructuredHost(streams), block);
}

struct ShaderBodyPlan { ShaderBodyKind kind; bool argument_records; };

ShaderBodyPlan plan_shader_body(EntryPass pass, u32 selection, u32 operation) on cpu {
    ShaderBodyKind kind = shader_body_kind(pass, selection, operation);
    bool argument_records = kind == ShaderBodyKind::Arguments && (operation != ENTRY_MAP || selection != 0);
    return ShaderBodyPlan(kind, argument_records);
}

void emit_shader_operation(ShaderBodyKind kind, ShaderBodyInput input,
    ShaderBodySource sources, ShaderInvocation invocation) on cpu
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary)
    requires nonzero(sources.phases.load) requires nonzero(sources.phases.phase) requires nonzero(sources.component) {
    if (kind == ShaderBodyKind::Sort) {
        shader_sort_entry(input, sources.block.ir, invocation);
    } else if (kind == ShaderBodyKind::Scan) {
        shader_scan_entry(input, sources.block.ir, sources, invocation);
    } else if (kind == ShaderBodyKind::Selection) {
        shader_selected_entry(input, invocation);
    } else if (kind == ShaderBodyKind::Reduction) {
        shader_reduction_entry(input, sources.block.ir, sources, invocation);
    } else if (kind == ShaderBodyKind::Compact) {
        shader_compact_entry(input, sources.block.ir, invocation);
    } else {
        shader_map_entry(input, sources, invocation);
    }
}

void emit_shader_invoked_body(ShaderBodyKind kind, ShaderBodyInput input,
    ShaderBodySource sources, u32 gid) on cpu
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary)
    requires nonzero(sources.phases.load) requires nonzero(sources.phases.phase) requires nonzero(sources.component) {
    ShaderInvocation invocation = shader_entry_invocation(input, gid);
    if (address_bits(input.custom_kernel) != 0u64) {
        emit_shader_invariants(input.code.parts[0], input.streams, sources.block);
    }
    if (unsafe_position<ShaderStreams>(input.streams).rejection != ShaderFailure::None) { return; }
    emit_shader_operation(kind, input, sources, invocation);
}

void emit_shader_body(ShaderBodyPlan plan, ShaderBodyInput input, ShaderBodySource sources) on cpu
    requires nonzero(sources.block.ir.inspect) requires nonzero(sources.block.textures.declaration)
    requires nonzero(sources.block.values.scalar) requires nonzero(sources.block.values.binary)
    requires nonzero(sources.phases.load) requires nonzero(sources.phases.phase) requires nonzero(sources.component) {
    u32 gid = shader_invocation_ids(input.streams);
    if (plan.kind == ShaderBodyKind::Arguments) {
        shader_argument_entry(input, gid, plan.argument_records);
    } else {
        emit_shader_invoked_body(plan.kind, input, sources, gid);
    }
}

WorkgroupLayout workgroup_layout(
    u32 operation, EntryPass pass, u32 selected, u32 summary_words, u32 scan_width
) on cpu {
    bool main = pass == EntryPass::Main;
    bool tail = pass == EntryPass::ScanTail;
    bool scan = ((operation == ENTRY_SCAN || operation == ENTRY_CUSTOM_SCAN || operation == ENTRY_COMPACT) && (main || tail))
        || (selected != 0 && (pass == EntryPass::SelectionScan || tail))
        || (operation == ENTRY_SORT && (pass == EntryPass::SortScan || tail))
        || ((operation == ENTRY_SEGMENTED || operation == ENTRY_CUSTOM_SEGMENTED)
            && (main || tail || pass == EntryPass::ScanRootAdd || pass == EntryPass::SegmentedSingleGroup));
    bool local_index = scan || ((operation == ENTRY_REDUCE || operation == ENTRY_CUSTOM_REDUCE)
        && (main || pass == EntryPass::ReductionTail));
    bool ranks = rank_pass(pass);
    u32 words = ranks ? 32 : (local_index ? scan_width * summary_words : 0);
    return WorkgroupLayout(u32(scan), u32(local_index), u32(ranks), words);
}

extern "C" ShaderModulePlan plan_shader_module(ShaderModuleRequest input,read ShaderCodeRequirements code) on cpu {
    let layout=workgroup_layout(input.operation,input.pass,input.selected,input.summary_words,input.scan_width);
    let main=input.pass==EntryPass::Main;
    let ranks=layout.ranks!=0;
    let subgroups=code.subgroups;
    let caps=subgroups.capabilities;
    let preserve=input.numeric!=0 ? code.float_preserve : 0;
    let preserve32=(preserve & (1 << u32(BuiltinScalar::F32)))!=0;
    let preserve64=(preserve & (1 << u32(BuiltinScalar::F64)))!=0;
    let features=Features(
        u32(code.atomic64!=0),input.float64,input.integer8,input.integer16,u32(preserve32),u32(preserve64),
        u32((main && caps.basic!=0) || ranks),u32(main && caps.vote!=0),u32(main && caps.arithmetic!=0),
        u32((main && caps.ballot!=0) || ranks),u32(main && caps.shuffle!=0),u32(main && caps.shuffle_relative!=0),
        input.acceleration,input.position_fetch,input.descriptor_indexing,main ? subgroups.maximal_reconvergence : 0);
    let builtins=(1 << u32(SubgroupOperation::Lane)) | (1 << u32(SubgroupOperation::Size)) | (1 << u32(SubgroupOperation::Id));
    return ShaderModulePlan(layout,features,main ? subgroups.builtins & builtins : 0);
}

u32 define_scalar_input(inout ResourceCursor out, u32 type_id, u32 builtin) on cpu {
    u32 pointer = define_pointer(out, StorageClass::Input, type_id);
    return define_annotated(out, VariableAnnotation::BuiltIn, pointer, builtin);
}

SharedArray define_shared(inout ResourceCursor out, inout ShaderConstantPool constants, u32 word_type, u32 element, u32 words)
    on cpu {
    u32 length = define_word(out, constants, word_type, words);
    u32 array = define_type(out, TypeShape::Array, element, length);
    u32 array_pointer = define_pointer(out, StorageClass::Workgroup, array);
    u32 variable = definition_id(out);
    variable_declaration(StorageClass::Workgroup, array_pointer, variable, spirv_word_at(out.definitions, out.words));
    out.words += 4u64;
    u32 pointer = define_pointer(out, StorageClass::Workgroup, element);
    return SharedArray(variable, pointer);
}

u32 define_workgroup_input(inout ResourceCursor out, u32 word_type, u32 builtin, bool present) on cpu {
    if (!present) { return 0; }
    return define_scalar_input(out, word_type, builtin);
}

array<u32,2> define_rank_inputs(inout ResourceCursor out, u32 word_type, bool present) on cpu {
    if (!present) { return array<u32,2>(0, 0); }
    u32 pointer = define_pointer(out, StorageClass::Input, word_type);
    u32 id = define_annotated(out, VariableAnnotation::BuiltIn, pointer, 40);
    u32 lane = define_annotated(out, VariableAnnotation::BuiltIn, pointer, 41);
    return array<u32,2>(id, lane);
}

struct WorkgroupBuiltins {
    u32 local;
    u32 rank_id;
    u32 rank_lane;
    u32 ballot;
    u32 lane;
    u32 size;
    u32 id;
};

WorkgroupBuiltins workgroup_builtins(inout ResourceCursor out, u32 word_type, WorkgroupDeclaration input) on cpu {
    u32 local = define_workgroup_input(out, word_type, 29, input.layout.local_index != 0);
    array<u32,2> ranks = define_rank_inputs(out, word_type, input.layout.ranks != 0);
    u32 ballot = input.ballot != 0 ? define_type(out, TypeShape::Vector, word_type, 4) : 0;
    u32 lane = define_workgroup_input(out, word_type, 41, (input.subgroup_mask & 1) != 0);
    u32 size = define_workgroup_input(out, word_type, 36, (input.subgroup_mask & 2) != 0);
    u32 id = define_workgroup_input(out, word_type, 40, (input.subgroup_mask & 4) != 0);
    return WorkgroupBuiltins(local, ranks[0], ranks[1], ballot, lane, size, id);
}

SharedArray define_workgroup_array(inout ResourceCursor out, inout ShaderConstantPool constants,
    u32 word_type, u32 element, u32 words, bool present) on cpu {
    if (!present) { return SharedArray(0, 0); }
    return define_shared(out, constants, word_type, element, words);
}

extern "C" u32 workgroup_declarations(WorkgroupDeclaration input, inout ShaderStreams streams,
    address output) on cpu {
    address types = address_of(streams.scalar_types.types[0]);
    u32 word_type = scalar_id(types, BuiltinScalar::U32);
    u32 wide_type = scalar_id(types, BuiltinScalar::U64);
    u64 tile_words = input.narrow_cells * u64(input.width);
    u64 narrow_words = tile_words + input.scratch_words;
    u64 wide_words = input.wide_cells * u64(input.width);
    if (narrow_words > 4294967295u64 || wide_words > 4294967295u64) { return 0; }

    address tail = shader_stream_tail(streams.definitions, 108u64);
    address decorations = shader_stream_tail(streams.decorations, 24u64);
    ResourceCursor out = ResourceCursor(tail, decorations, 0u64, 0u64, streams.next_id);
    WorkgroupBuiltins builtins = workgroup_builtins(out, word_type, input);
    bool has_reduction = input.layout.local_index != 0 || input.layout.ranks != 0;
    SharedArray reduction = define_workgroup_array(out, streams.constants, word_type, word_type,
        input.layout.words, has_reduction);
    SharedArray tile = define_workgroup_array(out, streams.constants, word_type, word_type,
        u32(narrow_words), narrow_words != 0u64);
    SharedArray tile_wide = define_workgroup_array(out, streams.constants, word_type, wide_type,
        u32(wide_words), wide_words != 0u64);
    u64 bytes = narrow_words * 4u64 + wide_words * 8u64 + (has_reduction ? u64(input.layout.words) * 4u64 : 0u64);
    streams.definitions.used += out.words;
    streams.decorations.used += out.annotations;
    streams.next_id = out.next;
    unsafe_position<WorkgroupVariables>(output) = WorkgroupVariables(bytes, builtins.local,
        builtins.rank_id, builtins.rank_lane, builtins.ballot, builtins.lane, builtins.size, builtins.id,
        u32(tile_words), reduction, tile, tile_wide);
    return 1;
}

extern "C" ReductionInput custom_kernel_preparation(Node operation,u32 entry,EntryPass pass,Host ir) on cpu
    requires nonzero(ir.inspect) {
    bool segmented = entry == ENTRY_CUSTOM_SEGMENTED;
    bool custom = segmented || entry == ENTRY_CUSTOM_REDUCE || entry == ENTRY_CUSTOM_SCAN;
    if (!custom || argument_pass(pass)) { return ReductionInput(Node(address(),0),0,0); }
    let source = ir.inspect(operation).left;
    bool root = pass == EntryPass::ScanRootAdd || pass == EntryPass::SegmentedSingleGroup;
    bool project = pass == EntryPass::Main || (root && segmented);
    bool identity = project || (pass != EntryPass::ScanAdd && !root);
    return ReductionInput(source,u32(project),u32(identity));
}

ShaderStreams begin_shader_emission() on cpu {
    ShaderWordStream empty = ShaderWordStream(address(), 0u64, 0u64);
    TextureObjectType sampled = TextureObjectType(0, 0);
    ShaderResourceIds ids = ShaderResourceIds(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, sampled, sampled, 0, 0, 0);
    array<u32,SHADER_SCALAR_COUNT> types = array<u32,SHADER_SCALAR_COUNT>(0);
    return ShaderStreams(empty, empty, empty, ShaderLocals(address(), address(), 0u64), 1, 0,
        ShaderResourceTable(address(), 0u64, 0u64, 0u64), ids, array<u32,2>(0), 0,
        ShaderScalarTypes(types, types), ShaderConstantPool(address(), 0u64, 0u64),
        ShaderTileState(EmitStorage(address(), 0u64), 0, 0), ShaderFailure::None, 0);
}

ShaderBodyDomain shader_assembly_domain(read ShaderAssemblyInput input, EntryPass pass, bool arguments, u32 scan_width) on cpu
    requires nonzero(scan_width) {
    ShaderDomainSource domain = input.domain;
    ShaderCount prefix = ShaderCount(0u64, 0, 0);
    if (pass == EntryPass::DispatchArguments) {
        prefix = ShaderCount(input.pass.parameter, input.pass.word, 1);
    } else if (pass == EntryPass::SelectionArguments) {
        prefix = domain.prefix;
    }
    u32 fixed = arguments ? domain.fixed_capacity : 0;
    u32 count = fixed != 0 ? domain.capacity : 0;
    u32 scan_count = fixed != 0 && input.module_request.operation == ENTRY_SORT ? histogram_count(count, scan_width) : count;
    ShaderPageShape paging = input.paging;
    return ShaderBodyDomain(domain.indirect, input.buffers.count, prefix.binding, prefix.word, prefix.present,
        count, fixed, scan_count, 2 + u32(domain.domain), input.tile.width, scan_width, paging.scan_width_shift,
        paging.record_bytes, paging.page_bytes, paging.continuation_id, paging.continuation_bytes);
}

struct ShaderStageDeclarations {
    ShaderModulePlan plan;
    WorkgroupVariables groups;
    u32 ext;
    u32 main;
};

ShaderStageDeclarations declare_shader_stage(read ShaderAssemblyInput input, read ShaderCodeRequirements code,
    TextureSampling textures, address streams) on cpu requires nonzero(textures.declaration) {
    ShaderModuleRequest request = input.module_request;
    ShaderModulePlan plan = plan_shader_module(request, code);
    ShaderPass entry = input.pass;
    bool single_group = entry.kind == EntryPass::SegmentedSingleGroup;
    bool arguments = entry.arguments != 0;
    u32 ext = shader_ids(streams, 1);
    u32 empty_type = shader_scalars(request.float64, request.integer8, request.integer16, unsafe_position<ShaderStreams>(streams));
    ShaderDomainSource domain = input.domain;
    usize buffers = input.buffers.count;
    ShaderResourceInput resources = ShaderResourceInput(buffers, buffers + domain.auxiliary, domain.indirect,
        input.textures, input.accelerations, input.uniform_bytes, input.publishes_summary, u32(single_group),
        u32(arguments), u32(domain.prefix.present != 0 || domain.selection.present != 0));
    ShaderTileLayout tile = input.tile;
    bool main_pass = entry.kind == EntryPass::Main;
    WorkgroupDeclaration layout = WorkgroupDeclaration(plan.workgroup, plan.subgroup_mask, plan.features.subgroup_ballot,
        tile.width, main_pass ? tile.narrow_cells : 0u64, main_pass ? tile.wide_cells : 0u64,
        main_pass ? tile.scratch_words : 0u64);
    SharedArray absent = SharedArray(0, 0);
    WorkgroupVariables groups = WorkgroupVariables(0u64, 0, 0, 0, 0, 0, 0, 0, 0, absent, absent, absent);
    if (!shader_resources(resources, ShaderResourceHost(textures.bindings, textures.declaration),
        unsafe_position<ShaderStreams>(streams))) {
        reject_shader(streams, ShaderFailure::StorageImageFormat);
        return ShaderStageDeclarations(plan, groups, ext, 0);
    }
    if (workgroup_declarations(layout, unsafe_position<ShaderStreams>(streams), address_of(groups)) == 0) {
        reject_shader(streams, ShaderFailure::SharedLength);
        return ShaderStageDeclarations(plan, groups, ext, 0);
    }
    u32 signature = declare_shader_type(streams, TypeShape::Function, empty_type, 0);
    u32 main = shader_ids(streams, 4);
    finish_control_words(streams, begin_shader_body(empty_type, main, signature, main + 1, shader_body_tail(streams, 7u64)));
    return ShaderStageDeclarations(plan, groups, ext, main);
}

void declare_shader_registers(ShaderStorageSource storage, FunctionStorageHost locals,
    address streams, address ids, usize count, bool arguments) on cpu
    requires nonzero(locals.ir.inspect) requires nonzero(locals.local_type) requires nonzero(locals.next_local) {
    if (arguments) { return; }
    u32 first = shader_ids(streams, u32(count));
    usize reg = 0u64;
    while (reg < count) {
        put(ids, reg, first + u32(reg));
        reg += 1u64;
    }
    u32 ray_pointer = unsafe_position<ShaderStreams>(streams).resource_ids.ray_pointer;
    function_storage(FunctionStorageInput(storage.code, storage.local_slots, storage.rays.count, ray_pointer),
        locals, unsafe_position<ShaderStreams>(streams));
}

void emit_declared_shader_stage(read ShaderAssemblyInput input, ShaderAssemblySource source,
    read ShaderStageDeclarations declared, ShaderBodyPlan body_plan, EntryPass pass, address streams, u32 scan_width) on cpu
    requires nonzero(scan_width)
    requires nonzero(source.locals.ir.inspect) requires nonzero(source.locals.local_type)
    requires nonzero(source.locals.next_local) requires nonzero(source.phases.load) requires nonzero(source.phases.phase)
    requires nonzero(source.textures.declaration) requires nonzero(source.scalar) requires nonzero(source.binary)
    requires nonzero(source.component) {
    ShaderPass entry = input.pass;
    bool arguments = entry.arguments != 0;
    bool single_group = entry.kind == EntryPass::SegmentedSingleGroup;
    ShaderDomainSource domain = input.domain;
    ShaderTileLayout tile = input.tile;
    TextureSampling textures = source.textures;
    WorkgroupVariables groups = declared.groups;
    u32 ext = declared.ext;
    u32 main = declared.main;
    ShaderStorageSource storage = input.storage;
    usize count = arguments ? 0u64 : storage.register_types.count;
    let registers = allocate_collective_words(count);
    address ids = registers.value;
    declare_shader_registers(storage, source.locals, streams, ids, count, arguments);
    PageInputs paging = shader_entry_page(streams, input.paging.page_bytes, 0, 0, 0, 0);
    BlockValues values = BlockValues(ids, count, ScalarHost(storage.register_types.data, streams),
        source.scalar, source.binary, ext);
    TilePlanes planes = TilePlanes(groups.tile.variable, groups.tile.pointer, groups.tile_wide.variable, groups.tile_wide.pointer);
    TileStorage placed = TileStorage(storage.placed, storage.tiles, planes, tile.width, groups.tile_words);
    BlockHost block = BlockHost(source.locals.ir, values, paging, placed,
        BlockSubgroup(groups.lane, groups.size, groups.id, groups.ballot), textures, storage.rays);
    array<u32,2> ranks = array<u32,2>(groups.rank_id, groups.rank_lane);
    ShaderBodyInput body = ShaderBodyInput(input.module_request.operation, pass, domain.selection.present, declared.plan.workgroup.scan, tile.present,
        storage.fragments, input.operation, storage.code, input.custom_kernel, input.buffers, domain.scan_source,
        domain.segment_counter, domain.segment_count_word, u32(single_group), domain.selection.binding, domain.selection_target,
        domain.selection.word, streams, shader_assembly_domain(input, pass, arguments, scan_width), groups.local,
        main + 2, main + 3, groups.reduction.variable, groups.reduction.pointer, ranks, groups.ballot, entry.parameter);
    emit_shader_body(body_plan, body, ShaderBodySource(block, source.phases, source.component));
}

ShaderAssemblyResult finish_shader_stage(read ShaderStageDeclarations declared, u32 width,
    bool argument_records, address streams, ShaderOutput output) on cpu requires nonzero(output.reserve) {
    ShaderFailure failure = unsafe_position<ShaderStreams>(streams).rejection;
    if (failure != ShaderFailure::None) { return ShaderAssemblyResult(failure, 0u64, 0u64); }
    WorkgroupVariables groups = declared.groups;
    array<u32,2> ranks = array<u32,2>(groups.rank_id, groups.rank_lane);
    finish_control_words(streams, end_shader_body(shader_body_tail(streams, 2u64)));
    ShaderEntryIds interfaces = ShaderEntryIds(array<u32,2>(groups.reduction.variable, groups.local), ranks,
        array<u32,3>(groups.lane, groups.size, groups.id), array<u32,2>(groups.tile.variable, groups.tile_wide.variable));
    Envelope envelope = Envelope(shader_next_id(streams), declared.ext, declared.main, width, u32(argument_records), declared.plan.features);
    u64 capacity = shader_module_capacity(envelope, unsafe_position<ShaderStreams>(streams));
    address words = output.reserve(output.context, capacity);
    u64 written = assemble_shader(envelope, interfaces, unsafe_position<ShaderStreams>(streams), words);
    return ShaderAssemblyResult(ShaderFailure::None, written, groups.shared_bytes);
}

ShaderAssemblyResult generate_shader_stage(read ShaderAssemblyInput input, read ShaderCodeRequirements code,
    ShaderAssemblySource source, ShaderOutput output, address streams, u32 scan_width) on cpu
    requires nonzero(scan_width)
    requires nonzero(source.locals.ir.inspect) requires nonzero(source.locals.local_type)
    requires nonzero(source.locals.next_local) requires nonzero(source.phases.load) requires nonzero(source.phases.phase)
    requires nonzero(source.textures.declaration) requires nonzero(source.scalar) requires nonzero(source.binary)
    requires nonzero(source.component) requires nonzero(output.reserve) {
    ShaderStageDeclarations declared = declare_shader_stage(input, code, source.textures, streams);
    EntryPass pass = input.pass.kind == EntryPass::SegmentedSingleGroup ? EntryPass::ScanRootAdd : input.pass.kind;
    ShaderBodyPlan plan = plan_shader_body(pass, input.domain.selection.present, input.module_request.operation);
    if (unsafe_position<ShaderStreams>(streams).rejection == ShaderFailure::None) {
        emit_declared_shader_stage(input, source, declared, plan, pass, streams, scan_width);
    }
    return finish_shader_stage(declared, input.tile.width, plan.argument_records, streams, output);
}

extern "C" ShaderAssemblyResult assemble_shader_stage(ShaderAssemblyInput input, read ShaderCodeRequirements code,
    ShaderAssemblySource source, ShaderOutput output) on cpu
    requires nonzero(input.module_request.scan_width)
    requires nonzero(source.locals.ir.inspect) requires nonzero(source.locals.local_type)
    requires nonzero(source.locals.next_local) requires nonzero(source.phases.load) requires nonzero(source.phases.phase)
    requires nonzero(source.textures.declaration) requires nonzero(source.scalar) requires nonzero(source.binary)
    requires nonzero(source.component) requires nonzero(output.reserve) {
    ShaderStreams streams = begin_shader_emission();
    ShaderAssemblyResult result = generate_shader_stage(input, code, source, output, address_of(streams),
        input.module_request.scan_width);
    release_shader_streams(streams);
    return result;
}
