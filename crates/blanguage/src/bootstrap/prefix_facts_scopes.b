module bootstrap.prefix_facts_scopes;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.names;
import bootstrap.clause_storage;

BoundPrefix bind_problem(BindProblem problem) on cpu {
    return BoundPrefix(PrefixRow(0u64, 0u64, 0, 0, 0, 0), problem);
}
extern "C" BoundPrefix impl_bind_prefix(Text data, Text count, Text counter_path, u32 requires_access,
    address context, PathHost paths, cfn<ContractBuffer,address,Text> ensures memory(read) buffer,
    cfn<u32,address> ensures memory(read) counter_type) on cpu
    requires nonzero(buffer) requires nonzero(counter_type)
    requires nonzero(paths.fields.types.inspect) requires nonzero(paths.fields.part)
    requires nonzero(paths.entry) {
    ContractBuffer domain = buffer(context, data);
    if (domain.value == address()) { return bind_problem(BindProblem::Domain); }

    ContractBuffer counter = buffer(context, count);
    if (counter.value == address()) { return bind_problem(BindProblem::Counter); }
    TypePart selected = field(counter.value, counter_path, address(), 0u64, 0, paths);
    if (selected.value == address()) { return bind_problem(BindProblem::CounterField); }
    if (counter_type(selected.value) == 0) { return bind_problem(BindProblem::CounterType); }
    if (domain.binding == counter.binding || counter.single == 0) { return bind_problem(BindProblem::CounterShape); }
    if (requires_access != 0 && counter.readable == 0) { return bind_problem(BindProblem::CounterAccess); }

    return BoundPrefix(PrefixRow(domain.binding, counter.binding, 0, 0, selected.offset, 0), BindProblem::None);
}
CallPrefix call_prefix_status(CallPrefixKind kind) on cpu {
    return CallPrefix(PrefixRow(0u64,0u64,0,0,0,0), address(), address(), Text(address(),0u64),
        kind, CounterMemberIssue::Missing);
}
extern "C" CallPrefix bind_call_prefix(Text domain, Text count, Text field, address context,
    MemberHost members,
    cfn<CallLayout,address,Text> ensures memory(read) layout,
    cfn<u32,address,u32> ensures memory(read) component_offset,
    cfn<address,address,address,u32,u32> materialize,
    cfn<u32,address> ensures memory(read) counter_type) on cpu
    requires nonzero(layout) requires nonzero(component_offset)
    requires nonzero(materialize) requires nonzero(counter_type)
    requires nonzero(members.inspect) requires nonzero(members.entry) {
    if (compare_name(NameBytes(domain.bytes,domain.length),NameBytes(count.bytes,count.length)) == 0) {
        return call_prefix_status(CallPrefixKind::Alias);
    }
    CallLayout data = layout(context,domain);
    CallLayout counter = layout(context,count);
    if (data.kind == CallBindingKind::Missing || data.kind != counter.kind) {
        return call_prefix_status(CallPrefixKind::Missing);
    }

    address value = counter.value;
    u32 offset = counter.offset;
    bool remapped = false;
    array<u32,4> offsets = array<u32,4>(0,0,0,0);
    usize start = 0u64;
    while (true) {
        usize end = start;
        while (end < field.length && unsafe_position<u8>(unsafe_address(address_bits(field.bytes)+end)) != u8(46)) {
            end += 1u64;
        }
        Text name = Text(unsafe_address(address_bits(field.bytes)+start),end-start);
        TypePart part = TypePart(address(),0);
        array<u32,4> lanes = array<u32,4>(0,0,0,0);
        u32 lane_count = 0;
        u32 kind = source_member(value,name,members,address_of(part),address_of(lanes),address_of(lane_count));
        if (kind == 4) {
            offset += part.offset;
            value = part.value;
        } else if (kind == 3) {
            offsets[0] = offset + component_offset(value,2);
            remapped = true;
            value = materialize(context,value,0,1);
        } else if (kind == 5) {
            array<u32,4> projected = array<u32,4>(0,0,0,0);
            for (index in 0..4) {
                if (index >= lane_count) { break; }
                u32 lane = lanes[index];
                // The original member selector has already resolved and bounded each lane.
                projected[index] = remapped
                    ? unsafe_position<u32>(unsafe_address(address_bits(address_of(offsets[0]))+u64(lane)*4u64))
                    : offset + component_offset(value,lane);
            }
            offsets = projected;
            remapped = true;
            value = materialize(context,value,1,lane_count);
        } else {
            CallPrefix result = call_prefix_status(CallPrefixKind::Member);
            result.member_type = value;
            result.member_name = name;
            result.issue = CounterMemberIssue(kind);
            return result;
        }
        if (end == field.length) { break; }
        start = end + 1u64;
    }

    if (counter_type(value) == 0 || counter.readable_count == 0) {
        return call_prefix_status(CallPrefixKind::InvalidCounter);
    }
    u32 word = remapped ? offsets[0] : offset + component_offset(value,0);
    if (data.kind == CallBindingKind::Domain) {
        CallPrefix result = call_prefix_status(CallPrefixKind::Domain);
        result.row = PrefixRow(data.binding,counter.binding,data.offset,data.bytes,word,1);
        return result;
    }
    CallPrefix result = call_prefix_status(CallPrefixKind::Application);
    result.row.word = word;
    result.application = counter.application;
    return result;
}
struct PrefixCell { OrderedNode node; PrefixRow row; };
struct PrefixScope { address parent; OrderedTree relations; u64 outputs; };
struct CountWrite { u64 binding; u32 start; u32 end; };
extern "C" i32 compare_rows(address left, address right) on cpu {
    PrefixRow a = unsafe_position<PrefixRow>(left);
    PrefixRow b = unsafe_position<PrefixRow>(right);
    if (a.domain != b.domain) { return a.domain < b.domain ? i32(-1) : i32(1); }
    if (a.projected != b.projected) { return a.projected < b.projected ? i32(-1) : i32(1); }
    if (a.start != b.start) { return a.start < b.start ? i32(-1) : i32(1); }
    if (a.bytes != b.bytes) { return a.bytes < b.bytes ? i32(-1) : i32(1); }
    if (a.counter != b.counter) { return a.counter < b.counter ? i32(-1) : i32(1); }
    return a.word < b.word ? i32(-1) : a.word > b.word ? i32(1) : i32(0);
}
void insert_relation(address tree, PrefixRow row) on cpu {
    let stride = size_of<PrefixCell>();
    let found = ordered_tree_seek(tree, stride, address_of(row), c_function(compare_rows));
    if (found.entry == address()) {
        let entry = ordered_tree_insert_slot(tree, stride, found.parent, found.order);
        unsafe_position<PrefixRow>(entry) = row;
    }
}
address relations(address scope) on cpu {
    return address_of(unsafe_position<PrefixScope>(scope).relations);
}
extern "C" address impl_push_scope(address parent, u64 outputs, address rows, u64 count,
    cfn<PrefixRow,address,u64> read_row) on cpu requires nonzero(read_row) {
    let scope = alloc_bytes(size_of<PrefixScope>());
    if (scope == address()) { abort_memory(); }
    unsafe_position<PrefixScope>(scope) = PrefixScope(parent, OrderedTree(address(),0u64,0u64,0u64), outputs);
    let tree = relations(scope);
    u64 index = 0u64;
    while (index < count) {
        insert_relation(tree, read_row(rows, index));
        index += 1u64;
    }
    return scope;
}
extern "C" address impl_pop_scope(address scope) on cpu {
    let parent = unsafe_position<PrefixScope>(scope).parent;
    fact_tree_clear(relations(scope));
    free_bytes(scope);
    return parent;
}
extern "C" void impl_release_scopes(address scope) on cpu {
    address current = scope;
    while (current != address()) {
        current = impl_pop_scope(current);
    }
}
extern "C" void impl_grant(address scope, PrefixRow row) on cpu {
    insert_relation(relations(scope), row);
}
bool counter_disjoint(PrefixRow row, CountWrite write) on cpu {
    return row.counter != write.binding || row.word >= write.end || u64(write.start) >= u64(row.word) + 4u64;
}
extern "C" u32 keep_relation(address context, address input) on cpu {
    return u32(counter_disjoint(unsafe_position<PrefixRow>(input), unsafe_position<CountWrite>(context)));
}
extern "C" void impl_invalidate(address scope, u64 binding, u32 start, u32 end) on cpu {
    let write = CountWrite(binding, start, end);
    address current = scope;
    while (current != address()) {
        ordered_tree_retain_owned(relations(current), size_of<PrefixCell>(), address_of(write), c_function(keep_relation));
        current = unsafe_position<PrefixScope>(current).parent;
    }
}
extern "C" u64 impl_outputs_start(address scope) on cpu {
    return unsafe_position<PrefixScope>(scope).outputs;
}
bool covers(PrefixRow known, PrefixRow required, u32 domain_bytes) on cpu {
    let known_bytes = known.projected == 0 ? domain_bytes : known.bytes;
    let required_bytes = required.projected == 0 ? domain_bytes : required.bytes;
    return known.domain == required.domain && known.counter == required.counter && known.word == required.word
        && known.start <= required.start
        && u64(required.start) + u64(required_bytes) <= u64(known.start) + u64(known_bytes);
}
extern "C" u32 impl_holds(address scope, PrefixRow required, u32 domain_bytes) on cpu {
    let tree = relations(scope);
    let stride = size_of<PrefixCell>();
    FactCursor cursor = ordered_tree_cursor(tree, stride);
    address entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
    while (entry != address()) {
        let known = unsafe_position<PrefixRow>(entry);
        if (known.domain > required.domain) { break; }
        if (covers(known, required, domain_bytes)) { return 1; }
        entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
    }
    return 0;
}
u32 covers_input(address rows, u64 count, cfn<PrefixRow,address,u64> read_row,
    PrefixRow required, u32 domain_bytes) on cpu requires nonzero(read_row) {
    u64 index = 0u64;
    while (index < count) {
        if (covers(read_row(rows, index), required, domain_bytes)) { return 1; }
        index += 1u64;
    }
    return 0;
}
void emit_relation_rows(address target, address output, cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(emit) {
    let stride = size_of<PrefixCell>();
    FactCursor sorted = ordered_tree_cursor(target, stride);
    address entry = ordered_tree_step(target, stride, address_of(sorted), 0);
    while (entry != address()) {
        emit(output, unsafe_position<PrefixRow>(entry));
        entry = ordered_tree_step(target, stride, address_of(sorted), 0);
    }
}
extern "C" void impl_collect_relations(address scope, address output, cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(emit) {
    OrderedTree combined = OrderedTree(address(),0u64,0u64,0u64);
    let target = address_of(combined);
    let stride = size_of<PrefixCell>();
    address current = scope;
    while (current != address()) {
        let tree = relations(current);
        FactCursor cursor = ordered_tree_cursor(tree, stride);
        address entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
        while (entry != address()) {
            insert_relation(target, unsafe_position<PrefixRow>(entry));
            entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
        }
        current = unsafe_position<PrefixScope>(current).parent;
    }
    emit_relation_rows(target, output, emit);
    fact_tree_clear(target);
}
address edge_clause(BorrowEdgeGroup group, address entry) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(entry) + group.condition));
}
bool field_prefix(CoverageSource known, CoverageSource required) on cpu {
    if (known.count > required.count) { return false; }
    usize index = 0u64;
    while (index < known.count) {
        let offset = index * size_of<usize>();
        if (unsafe_position<usize>(unsafe_address(address_bits(known.fields) + offset))
            != unsafe_position<usize>(unsafe_address(address_bits(required.fields) + offset))) {
            return false;
        }
        index += 1u64;
    }
    return true;
}
struct CoverageCallbacks {
    cfn<CoverageBorrow,address> borrow_edges;
    cfn<CoverageSource,address> source;
    cfn<u32,address,address> same_source;
    cfn<i32,address,address> input_order;
    cfn<i32,address,address> call_order;
    cfn<u32,address,address,address> implied;
};
bool source_covers(address known, address required, address path, CoverageCallbacks host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.implied) {
    let left = host.source(known);
    let right = host.source(required);
    if (left.kind == CoverageKind::Excluded || right.kind == CoverageKind::Excluded) { return false; }
    if (host.same_source(known, required) != 0) { return true; }
    if (right.kind != CoverageKind::Projection) { return false; }
    if (left.kind == CoverageKind::Projection) {
        return field_prefix(left, right) && cover_borrow(left.parent, 0, right.parent, path, host);
    }
    return cover_borrow(known, 1, right.parent, path, host);
}
address covering_sources(BorrowEdgeGroup group, address required, address path, CoverageCallbacks host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.implied) {
    address available = clause_impossible();
    FactCursor cursor = ordered_tree_cursor(group.tree, group.stride);
    address entry = ordered_tree_step(group.tree, group.stride, address_of(cursor), 0);
    while (entry != address()) {
        if (source_covers(entry, required, path, host)) {
            let next = combine_clause_either(available, edge_clause(group, entry));
            clause_release(available);
            available = next;
        }
        entry = ordered_tree_step(group.tree, group.stride, address_of(cursor), 0);
    }
    return available;
}
bool cover_keys(BorrowEdgeGroup known, BorrowEdgeGroup required, address path,
    cfn<i32,address,address> compare, cfn<u32,address,address,address> implied) on cpu
    requires nonzero(compare) requires nonzero(implied) {
    FactCursor cursor = ordered_tree_cursor(required.tree, required.stride);
    address entry = ordered_tree_step(required.tree, required.stride, address_of(cursor), 0);
    while (entry != address()) {
        address found = address();
        if (known.tree != address()) {
            found = ordered_tree_seek(known.tree, known.stride, entry, compare).entry;
        }
        bool holds;
        if (found == address()) {
            let none = clause_impossible();
            holds = implied(none, edge_clause(required, entry), path) != 0;
            clause_release(none);
        } else {
            holds = implied(edge_clause(known, found), edge_clause(required, entry), path) != 0;
        }
        if (!holds) { return false; }
        entry = ordered_tree_step(required.tree, required.stride, address_of(cursor), 0);
    }
    return true;
}
bool cover_borrow(address known, u32 single, address required, address path, CoverageCallbacks host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.implied) {
    let right = host.borrow_edges(required);
    if (right.empty != 0) { return false; }
    let empty = BorrowEdgeGroup(address(), 0u64, 0u64);
    let left = single == 0 ? host.borrow_edges(known) : CoverageBorrow(empty, empty, empty, 0);
    FactCursor cursor = ordered_tree_cursor(right.sources.tree, right.sources.stride);
    address entry = ordered_tree_step(right.sources.tree, right.sources.stride, address_of(cursor), 0);
    while (entry != address()) {
        address available;
        if (single == 0) {
            available = covering_sources(left.sources, entry, path, host);
        } else if (source_covers(known, entry, path, host)) {
            OrderedTree unconditional = OrderedTree(address(), 0u64, 0u64, 0u64);
            available = clause_facts(address_of(unconditional));
        } else {
            available = clause_impossible();
        }
        let holds = host.implied(available, edge_clause(right.sources, entry), path);
        clause_release(available);
        if (holds == 0) { return false; }
        entry = ordered_tree_step(right.sources.tree, right.sources.stride, address_of(cursor), 0);
    }
    return cover_keys(left.inputs, right.inputs, path, host.input_order, host.implied)
        && cover_keys(left.calls, right.calls, path, host.call_order, host.implied);
}
extern "C" u32 impl_covers_application(address known, address required, address path,
    cfn<CoverageBorrow,address> borrow_edges, cfn<CoverageSource,address> source,
    cfn<u32,address,address> same_source, cfn<i32,address,address> input_order,
    cfn<i32,address,address> call_order, cfn<u32,address,address,address> implied) on cpu
    requires nonzero(borrow_edges) requires nonzero(source) requires nonzero(same_source)
    requires nonzero(input_order) requires nonzero(call_order)
    requires nonzero(implied) {
    return u32(cover_borrow(known, 0, required, path,
        CoverageCallbacks(borrow_edges, source, same_source, input_order, call_order, implied)));
}
extern "C" u32 impl_proves_domain(address scope, address rows, u64 count, cfn<PrefixRow,address,u64> read_row,
    PrefixRow required, u32 domain_bytes, address writes, usize write_count) on cpu
    requires nonzero(read_row) {
    let available = scope == address() ? covers_input(rows, count, read_row, required, domain_bytes)
        : impl_holds(scope, required, domain_bytes);
    if (available == 0) { return 0; }
    usize at = 0u64;
    while (at < write_count) {
        let write = unsafe_position<ElementWriteSpan>(unsafe_address(address_bits(writes) + at * size_of<ElementWriteSpan>()));
        if (!counter_disjoint(required, CountWrite(required.counter, write.first, write.last))) { return 0; }
        at += 1u64;
    }
    return 1;
}
bool prefix_field_range(PrefixFieldTree fields, u32 low, u32 high) on cpu {
    let tree = unsafe_position<OrderedTree>(fields.owner);
    usize index = tree.root;
    while (index != 0u64) {
        let row = prefix_field_row(fields, tree, index);
        let word = unsafe_position<u32>(row);
        let links = unsafe_address(address_bits(row) - size_of<OrderedNode>());
        if (word < low) {
            index = unsafe_position<OrderedNode>(links).right;
        } else if (word >= high) {
            index = unsafe_position<OrderedNode>(links).left;
        } else {
            return true;
        }
    }
    return false;
}
extern "C" void impl_join_prefix_fields(PrefixFieldTree left, PrefixFieldTree right, address output, address choice,
    cfn<void,address,u32,address,address,address> emit) on cpu requires nonzero(emit) {
    FactCursor lc = ordered_tree_cursor(left.owner, left.stride);
    FactCursor rc = ordered_tree_cursor(right.owner, right.stride);
    address a = ordered_tree_step(left.owner, left.stride, address_of(lc), 0);
    address b = ordered_tree_step(right.owner, right.stride, address_of(rc), 0);
    while (a != address() && b != address()) {
        let x = unsafe_position<u32>(a);
        let y = unsafe_position<u32>(b);
        if (x == y) {
            emit(output, x, prefix_field_value(left, a), prefix_field_value(right, b), choice);
        } else if (choice != address()) {
            if (x < y) { emit(output, x, prefix_field_value(left, a), address(), choice); }
            else { emit(output, y, address(), prefix_field_value(right, b), choice); }
        }
        if (x <= y) { a = ordered_tree_step(left.owner, left.stride, address_of(lc), 0); }
        if (x >= y) { b = ordered_tree_step(right.owner, right.stride, address_of(rc), 0); }
    }
    if (choice != address()) {
        while (a != address()) {
            emit(output, unsafe_position<u32>(a), prefix_field_value(left, a), address(), choice);
            a = ordered_tree_step(left.owner, left.stride, address_of(lc), 0);
        }
        while (b != address()) {
            emit(output, unsafe_position<u32>(b), address(), prefix_field_value(right, b), choice);
            b = ordered_tree_step(right.owner, right.stride, address_of(rc), 0);
        }
    }
}
void common_prefix_edges(BorrowEdgeGroup output, BorrowEdgeGroup left, BorrowEdgeGroup right,
    BorrowOutputKey key, cfn<u32,address> possible) on cpu
    requires nonzero(output.stride)
    requires nonzero(key.compare) requires nonzero(key.key) requires nonzero(possible) {
    FactCursor a_cursor = ordered_tree_cursor(left.tree, left.stride);
    FactCursor b_cursor = ordered_tree_cursor(right.tree, right.stride);
    address a = ordered_tree_step(left.tree, left.stride, address_of(a_cursor), 0);
    address b = ordered_tree_step(right.tree, right.stride, address_of(b_cursor), 0);
    usize position = 0u64;
    while (a != address() && b != address()) {
        let order = key.compare(a, b);
        if (order == 0) {
            let rhs = edge_clause(right, b);
            if (possible(rhs) != 0) {
                let when = combine_clause_both(edge_clause(left, a), rhs);
                let place = ordered_tree_seek_next(output.tree, output.stride, a, position, key.compare);
                let slot = ordered_tree_insert_slot(output.tree, output.stride, place.parent, place.order);
                key.key(a, slot);
                unsafe_position<address>(unsafe_address(address_bits(slot) + output.condition)) = when;
            }
        }
        if (order <= 0) { a = ordered_tree_step(left.tree, left.stride, address_of(a_cursor), 0); }
        if (order >= 0) { b = ordered_tree_step(right.tree, right.stride, address_of(b_cursor), 0); }
    }
}
void impl_common_prefix_borrow(BorrowOutputShape output, BorrowOutputShape left, BorrowOutputShape right,
    BorrowOutputKey sources, BorrowOutputKey inputs, BorrowOutputKey calls, cfn<u32,address> possible) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride) requires nonzero(output.calls.stride)
    requires nonzero(sources.compare) requires nonzero(inputs.compare) requires nonzero(calls.compare)
    requires nonzero(sources.key) requires nonzero(inputs.key) requires nonzero(calls.key)
    requires nonzero(possible) {
    common_prefix_edges(output.sources, left.sources, right.sources, sources, possible);
    common_prefix_edges(output.inputs, left.inputs, right.inputs, inputs, possible);
    common_prefix_edges(output.calls, left.calls, right.calls, calls, possible);
}
struct CapturedCounter { usize binding; address fact; u32 word; };
address captured_counter_at(address counters, usize index) on cpu {
    return unsafe_address(address_bits(counters) + index * size_of<CapturedCounter>());
}
void add_captured_counter(inout Rows counters, CapturedCounter counter) on cpu {
    if (!reserve_one(counters, size_of<CapturedCounter>())) { abort_memory(); }
    unsafe_position<CapturedCounter>(captured_counter_at(counters.data, counters.count)) = counter;
    counters.count += 1u64;
}
void capture_counter_fields(usize binding, address ty, PrefixFieldTree facts, u32 base, u32 start,
    inout Rows counters, cfn<CapturedType,address> type_layout,
    cfn<CapturedField,address,usize> field_of, cfn<u32,address> counter_type) on cpu
    requires nonzero(type_layout) requires nonzero(field_of) requires nonzero(counter_type)
    {
    let shape = type_layout(ty);
    if (shape.fields == 0u64 || !prefix_field_range(facts, start, start + shape.bytes)) { return; }
    usize field_index = 0u64;
    while (field_index < shape.fields) {
        let member = field_of(ty, field_index);
        let word = start + member.offset;
        let fact = prefix_field_value(facts, seek_prefix_field(facts, word).entry);
        if (fact != address() && counter_type(member.ty) != 0) {
            add_captured_counter(counters, CapturedCounter(binding, fact, word - base));
        } else {
            capture_counter_fields(binding, member.ty, facts, base, word, counters, type_layout, field_of, counter_type);
        }
        field_index += 1u64;
    }
}
void finish_captured_counter(address entries, usize index, inout usize active) on cpu {
    active -= 1u64;
    let current = captured_counter_at(entries, index);
    let last = captured_counter_at(entries, active);
    let finished = unsafe_position<CapturedCounter>(current);
    unsafe_position<CapturedCounter>(current) = unsafe_position<CapturedCounter>(last);
    unsafe_position<CapturedCounter>(last) = finished;
}
extern "C" void impl_collect_captured_prefixes(address context, usize count, address output,
    cfn<void,address,PrefixRow> emit, cfn<CapturedLayout,address,usize> capture,
    cfn<CapturedType,address> type_layout, cfn<CapturedField,address,usize> field_of,
    cfn<u32,address> counter_type, cfn<void,address,address,usize,CapturedVisit> project) on cpu
    requires nonzero(emit) requires nonzero(capture) requires nonzero(type_layout)
    requires nonzero(field_of) requires nonzero(counter_type) requires nonzero(project) {
    Rows counters = empty_rows();
    usize binding = 0u64;
    while (binding < count) {
        let parameter = capture(context, binding);
        if (parameter.readable_single != 0) {
            capture_counter_fields(binding, parameter.ty, parameter.facts, parameter.base, parameter.base,
                counters, type_layout, field_of, counter_type);
        }
        binding += 1u64;
    }
    if (counters.count == 0u64) { return; }
    OrderedTree rows = OrderedTree(address(),0u64,0u64,0u64);
    usize domain = 0u64;
    while (domain < count) {
        usize active = counters.count;
        usize index = 0u64;
        while (index < active) {
            let item = unsafe_position<CapturedCounter>(captured_counter_at(counters.data, index));
            if (item.binding == domain) {
                finish_captured_counter(counters.data, index, active);
            } else {
                index += 1u64;
            }
        }
        if (active != 0u64) {
            let layout = capture(context, domain);
            let region = CapturedRegion(domain, layout.ty, 0, 0);
            project(context, address(), 0u64, CapturedVisit(region, counters.data, active, address_of(rows)));
        }
        domain += 1u64;
    }
    free_bytes(counters.data);
    emit_relation_rows(address_of(rows), output, emit);
    fact_tree_clear(address_of(rows));
}
extern "C" void impl_collect_captured_region(address context, address resource, address path, CapturedVisit visit,
    cfn<CapturedType,address> type_layout, cfn<CapturedField,address,usize> field_of,
    cfn<void,address,address,usize,CapturedVisit> project,
    cfn<CoverageBorrow,address> borrow_edges, cfn<CoverageSource,address> source,
    cfn<u32,address,address> same_source, cfn<i32,address,address> input_order,
    cfn<i32,address,address> call_order, cfn<u32,address,address,address> implied) on cpu
    requires nonzero(type_layout) requires nonzero(field_of) requires nonzero(project)
    requires nonzero(borrow_edges) requires nonzero(source) requires nonzero(same_source)
    requires nonzero(input_order) requires nonzero(call_order)
    requires nonzero(implied) {
    let region = visit.region;
    let shape = type_layout(region.ty);
    let coverage = CoverageCallbacks(borrow_edges, source, same_source, input_order, call_order, implied);
    usize active = visit.count;
    usize index = 0u64;
    while (index < active) {
        let item = unsafe_position<CapturedCounter>(captured_counter_at(visit.counters, index));
        if (cover_borrow(item.fact, 0, resource, path, coverage)) {
            insert_relation(visit.rows, PrefixRow(region.domain, item.binding, region.start, shape.bytes, item.word, region.projected));
            finish_captured_counter(visit.counters, index, active);
        } else {
            index += 1u64;
        }
    }
    if (active == 0u64) { return; }
    usize field_index = 0u64;
    while (field_index < shape.fields) {
        let member = field_of(region.ty, field_index);
        let child = CapturedRegion(region.domain, member.ty, region.start + member.offset, 1);
        project(context, resource, field_index, CapturedVisit(child, visit.counters, active, visit.rows));
        field_index += 1u64;
    }
}
struct PrefixPublicationHead { usize first; usize last; };
address publication_head(address heads, u64 binding) on cpu {
    return unsafe_address(address_bits(heads) + binding * size_of<PrefixPublicationHead>());
}
address publication_next(address links, usize row) on cpu {
    return unsafe_address(address_bits(links) + (row - 1u64) * size_of<usize>());
}
extern "C" void impl_group_prefix_publications(address rows, usize count, usize bindings,
    cfn<PrefixRow,address,u64> read_row, address context,
    cfn<PrefixPublicationBatch,address,u64> begin, cfn<void,address,u64,u32> emit) on cpu
    requires nonzero(read_row) requires nonzero(begin) requires nonzero(emit) {
    if (count == 0u64) { return; }
    let head_bytes = bindings * size_of<PrefixPublicationHead>();
    let heads = alloc_zeroed(head_bytes + count * size_of<usize>());
    if (heads == address()) { abort_memory(); }
    let links = unsafe_address(address_bits(heads) + head_bytes);

    usize index = 0u64;
    while (index < count) {
        let row = read_row(rows, index);
        let head = publication_head(heads, row.counter);
        let last = unsafe_position<PrefixPublicationHead>(head).last;
        let offset = index + 1u64;
        if (last == 0u64) {
            unsafe_position<PrefixPublicationHead>(head).first = offset;
        } else {
            unsafe_position<usize>(publication_next(links, last)) = offset;
        }
        unsafe_position<PrefixPublicationHead>(head).last = offset;
        index += 1u64;
    }

    index = 0u64;
    while (index < count) {
        let row = read_row(rows, index);
        let head = publication_head(heads, row.counter);
        if (unsafe_position<PrefixPublicationHead>(head).first == index + 1u64) {
            let batch = begin(context, row.counter);
            emit(batch.output, row.domain, batch.base + row.word);
            usize next = unsafe_position<usize>(publication_next(links, index + 1u64));
            while (next != 0u64) {
                let related = read_row(rows, next - 1u64);
                emit(batch.output, related.domain, batch.base + related.word);
                next = unsafe_position<usize>(publication_next(links, next));
            }
        }
        index += 1u64;
    }
    free_bytes(heads);
}
extern "C" PrefixDeclarationProblem impl_select_prefix_declarations(address rows, u64 count, PrefixDeclarationMode mode,
    address binding, address layouts, address scope, address relations, address bound,
    PathHost paths, cfn<ContractBuffer,address,Text> ensures memory(read) buffer,
    cfn<u32,address> ensures memory(read) counter_type,
    cfn<PrefixDeclaration,address,u64> read, cfn<u32,address,u64> bytes,
    cfn<void,address,PrefixRow> emit, cfn<void,address,address,PrefixRow,u64> emit_bound) on cpu
    requires nonzero(buffer) requires nonzero(counter_type)
    requires nonzero(paths.fields.types.inspect) requires nonzero(paths.fields.part)
    requires nonzero(paths.entry)
    requires nonzero(read) requires nonzero(bytes) requires nonzero(emit) requires nonzero(emit_bound) {
    let required = mode == PrefixDeclarationMode::Require;
    let kind = required ? 0 : 1;
    OrderedTree canonical = OrderedTree(address(),0u64,0u64,0u64);
    PrefixDeclarationProblem failure = PrefixDeclarationProblem(0u64, BindProblem::None);
    u64 index = 0u64;
    while (index < count) {
        let item = read(rows, index);
        if (item.kind != kind || item.predicate == PrefixPredicate::SameLength
            || item.predicate == PrefixPredicate::Index || item.predicate == PrefixPredicate::Range
            || item.predicate == PrefixPredicate::Nonzero) {
            index += 1u64;
            continue;
        }
        if (item.predicate != PrefixPredicate::Prefix) {
            failure = PrefixDeclarationProblem(index, BindProblem::UnsupportedContract);
            break;
        }
        let resolved = impl_bind_prefix(item.data, item.count, item.field, u32(required), binding,
            paths, buffer, counter_type);
        if (resolved.problem != BindProblem::None) {
            failure = PrefixDeclarationProblem(index, resolved.problem);
            break;
        }
        let relation = resolved.row;
        if (required) {
            insert_relation(address_of(canonical), relation);
        } else if (mode == PrefixDeclarationMode::BindEnsure) {
            emit_bound(bound, rows, relation, index);
        } else {
            if (impl_holds(scope, relation, bytes(layouts, relation.domain)) == 0) {
                failure = PrefixDeclarationProblem(index, BindProblem::Unproved);
                break;
            }
            emit(relations, relation);
        }
        index += 1u64;
    }
    if (required && failure.problem == BindProblem::None) {
        emit_relation_rows(address_of(canonical), relations, emit);
    }
    fact_tree_clear(address_of(canonical));
    return failure;
}
extern "C" PrefixDeclarationProblem impl_prove_bound_prefixes(address rows, u64 count, address layouts, address scope,
    address output, cfn<PrefixRow,address,u64> read_row, cfn<u32,address,u64> bytes,
    cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(read_row) requires nonzero(bytes) requires nonzero(emit) {
    OrderedTree canonical = OrderedTree(address(),0u64,0u64,0u64);
    u64 index = 0u64;
    while (index < count) {
        let row = read_row(rows, index);
        if (impl_holds(scope, row, bytes(layouts, row.domain)) == 0) {
            fact_tree_clear(address_of(canonical));
            return PrefixDeclarationProblem(index, BindProblem::Unproved);
        }
        insert_relation(address_of(canonical), row);
        index += 1u64;
    }
    emit_relation_rows(address_of(canonical), output, emit);
    fact_tree_clear(address_of(canonical));
    return PrefixDeclarationProblem(0u64, BindProblem::None);
}
