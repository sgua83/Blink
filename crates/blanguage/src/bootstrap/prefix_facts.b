module bootstrap.prefix_facts;
import bootstrap.proof_origins;
import bootstrap.branch_refinement;
import bootstrap.condition_slots;
import bootstrap.fact_key;
import bootstrap.scalar_values;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;
import bootstrap.proof_columns;
import bootstrap.known_bits;
import bootstrap.scalar_fold;
import codec.scalar_ranges;
import codec.builtin_type;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.names;
import bootstrap.clause_storage;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

BoundPrefix bind_problem(BindProblem problem) on cpu {
    return BoundPrefix(PrefixRow(0u64, 0u64, 0, 0, 0, 0), problem);
}

extern "C" BoundPrefix bind_prefix(Text data, Text count, Text counter_path, u32 requires_access,
    address context, BindHost host) on cpu
    requires nonzero(host.buffer) requires nonzero(host.counter_type)
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.fields.part)
    requires nonzero(host.paths.entry) requires nonzero(host.paths.tag) {
    ContractBuffer domain = host.buffer(context, data);
    if (domain.value == address()) { return bind_problem(BindProblem::Domain); }

    ContractBuffer counter = host.buffer(context, count);
    if (counter.value == address()) { return bind_problem(BindProblem::Counter); }
    TypePart selected = field(counter.value, counter_path, address(), 0u64, 0, host.paths);
    if (selected.value == address()) { return bind_problem(BindProblem::CounterField); }
    if (host.counter_type(selected.value) == 0) { return bind_problem(BindProblem::CounterType); }
    if (domain.binding == counter.binding || counter.single == 0) { return bind_problem(BindProblem::CounterShape); }
    if (requires_access != 0 && counter.readable == 0) { return bind_problem(BindProblem::CounterAccess); }

    return BoundPrefix(PrefixRow(domain.binding, counter.binding, 0, 0, selected.offset, 0), BindProblem::None);
}

CallPrefix call_prefix_status(CallPrefixKind kind) on cpu {
    return CallPrefix(PrefixRow(0u64,0u64,0,0,0,0), address(), address(), Text(address(),0u64),
        kind, CounterMemberIssue::Missing);
}

extern "C" CallPrefix bind_call_prefix(Text domain, Text count, Text field, address context, CallPrefixHost host) on cpu
    requires nonzero(host.layout) requires nonzero(host.component_offset)
    requires nonzero(host.materialize) requires nonzero(host.counter_type)
    requires nonzero(host.members.inspect) requires nonzero(host.members.entry)
    requires nonzero(host.members.swizzle_width) {
    if (compare_name(NameBytes(domain.bytes,domain.length),NameBytes(count.bytes,count.length)) == 0) {
        return call_prefix_status(CallPrefixKind::Alias);
    }
    CallLayout data = host.layout(context,domain);
    CallLayout counter = host.layout(context,count);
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
        MemberSelection member = source_member(value,name,host.members);
        if (member.kind == MemberKind::Declared) {
            offset += member.part.offset;
            value = member.part.value;
        } else if (member.kind == MemberKind::Length) {
            offsets[0] = offset + host.component_offset(value,2);
            remapped = true;
            value = host.materialize(context,value,CounterProjection::Length,1);
        } else if (member.kind == MemberKind::Swizzle) {
            array<u32,4> projected = array<u32,4>(0,0,0,0);
            for (index in 0..4) {
                if (index >= member.count) { break; }
                u32 lane = member.lanes[index];
                // The original member selector has already resolved and bounded each lane.
                projected[index] = remapped
                    ? unsafe_position<u32>(unsafe_address(address_bits(address_of(offsets[0]))+u64(lane)*4u64))
                    : offset + host.component_offset(value,lane);
            }
            offsets = projected;
            remapped = true;
            value = host.materialize(context,value,CounterProjection::Swizzle,member.count);
        } else {
            CallPrefix result = call_prefix_status(CallPrefixKind::Member);
            result.member_type = value;
            result.member_name = name;
            result.issue = CounterMemberIssue(u32(member.kind));
            return result;
        }
        if (end == field.length) { break; }
        start = end + 1u64;
    }

    if (host.counter_type(value) == 0 || counter.readable_count == 0) {
        return call_prefix_status(CallPrefixKind::InvalidCounter);
    }
    u32 word = remapped ? offsets[0] : offset + host.component_offset(value,0);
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

extern "C" address push_scope(address parent, u64 outputs, address rows, u64 count,
    cfn<PrefixRow,address,u64> read_row) on cpu requires nonzero(read_row) {
    let scope = HeapAlloc(GetProcessHeap(), 0, size_of<PrefixScope>());
    if (scope == address()) { abort(); }
    unsafe_position<PrefixScope>(scope) = PrefixScope(parent, OrderedTree(address(),0u64,0u64,0u64), outputs);
    let tree = relations(scope);
    u64 index = 0u64;
    while (index < count) {
        insert_relation(tree, read_row(rows, index));
        index += 1u64;
    }
    return scope;
}

extern "C" address pop_scope(address scope) on cpu {
    let parent = unsafe_position<PrefixScope>(scope).parent;
    fact_tree_clear(relations(scope));
    HeapFree(GetProcessHeap(), 0, scope);
    return parent;
}

extern "C" void release_scopes(address scope) on cpu {
    address current = scope;
    while (current != address()) {
        current = pop_scope(current);
    }
}

extern "C" void grant(address scope, PrefixRow row) on cpu {
    insert_relation(relations(scope), row);
}

bool counter_disjoint(PrefixRow row, CountWrite write) on cpu {
    return row.counter != write.binding || row.word >= write.end || u64(write.start) >= u64(row.word) + 4u64;
}

extern "C" u32 keep_relation(address context, address input) on cpu {
    return u32(counter_disjoint(unsafe_position<PrefixRow>(input), unsafe_position<CountWrite>(context)));
}

extern "C" void invalidate(address scope, u64 binding, u32 start, u32 end) on cpu {
    let write = CountWrite(binding, start, end);
    address current = scope;
    while (current != address()) {
        ordered_tree_retain_owned(relations(current), size_of<PrefixCell>(), address_of(write), c_function(keep_relation));
        current = unsafe_position<PrefixScope>(current).parent;
    }
}

extern "C" u64 outputs_start(address scope) on cpu {
    return unsafe_position<PrefixScope>(scope).outputs;
}

bool covers(PrefixRow known, PrefixRow required, u32 domain_bytes) on cpu {
    let known_bytes = known.projected == 0 ? domain_bytes : known.bytes;
    let required_bytes = required.projected == 0 ? domain_bytes : required.bytes;
    return known.domain == required.domain && known.counter == required.counter && known.word == required.word
        && known.start <= required.start
        && u64(required.start) + u64(required_bytes) <= u64(known.start) + u64(known_bytes);
}

extern "C" u32 holds(address scope, PrefixRow required, u32 domain_bytes) on cpu {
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

extern "C" void collect_relations(address scope, address output, cfn<void,address,PrefixRow> emit) on cpu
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

bool source_covers(address known, address required, address path, CoverageHost host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.unconditional) requires nonzero(host.implied) {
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

address covering_sources(BorrowEdgeGroup group, address required, address path, CoverageHost host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.unconditional) requires nonzero(host.implied) {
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

bool cover_borrow(address known, u32 single, address required, address path, CoverageHost host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.unconditional) requires nonzero(host.implied) {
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
        } else {
            available = source_covers(known, entry, path, host) ? host.unconditional() : clause_impossible();
        }
        let holds = host.implied(available, edge_clause(right.sources, entry), path);
        clause_release(available);
        if (holds == 0) { return false; }
        entry = ordered_tree_step(right.sources.tree, right.sources.stride, address_of(cursor), 0);
    }
    return cover_keys(left.inputs, right.inputs, path, host.input_order, host.implied)
        && cover_keys(left.calls, right.calls, path, host.call_order, host.implied);
}

extern "C" u32 covers_application(address known, address required, address path, CoverageHost host) on cpu
    requires nonzero(host.borrow_edges) requires nonzero(host.source) requires nonzero(host.same_source)
    requires nonzero(host.input_order) requires nonzero(host.call_order)
    requires nonzero(host.unconditional) requires nonzero(host.implied) {
    return u32(cover_borrow(known, 0, required, path, host));
}

extern "C" u32 proves_domain(address scope, address rows, u64 count, cfn<PrefixRow,address,u64> read_row,
    PrefixRow required, u32 domain_bytes, address writes, cfn<PrefixWrite,address> next_write) on cpu
    requires nonzero(read_row) requires nonzero(next_write) {
    let available = scope == address() ? covers_input(rows, count, read_row, required, domain_bytes)
        : holds(scope, required, domain_bytes);
    if (available == 0) { return 0; }
    PrefixWrite write = next_write(writes);
    while (write.present != 0) {
        if (!counter_disjoint(required, CountWrite(required.counter, write.start, write.end))) { return 0; }
        write = next_write(writes);
    }
    return 1;
}

extern "C" i32 compare_prefix_word(address key,address row) on cpu {
    let a = unsafe_position<u32>(key);
    let b = unsafe_position<u32>(row);
    return a < b ? i32(-1) : a > b ? i32(1) : i32(0);
}

address prefix_field_row(PrefixFieldTree fields, OrderedTree tree, usize position) on cpu {
    return unsafe_address(address_bits(tree.records) + (position - 1u64) * fields.stride + size_of<OrderedNode>());
}

address prefix_field_value(PrefixFieldTree tree, address row) on cpu {
    return row == address() ? address() : unsafe_address(address_bits(row) + tree.value);
}

OrderedPlace seek_prefix_field(PrefixFieldTree tree, u32 word) on cpu {
    return ordered_tree_seek(tree.owner, tree.stride, address_of(word), c_function(compare_prefix_word));
}

extern "C" PrefixFieldSpot prefix_field_at(PrefixFieldTree tree, u32 word, u32 create) on cpu
    requires nonzero(tree.stride) {
    let at = seek_prefix_field(tree, word);
    if (at.entry != address() || create == 0) { return PrefixFieldSpot(at.entry, 0); }
    return PrefixFieldSpot(ordered_tree_insert_slot(tree.owner, tree.stride, at.parent, at.order), 1);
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

extern "C" void clear_prefix_fields(PrefixFieldTree fields,cfn<void,address> drop) on cpu
    requires nonzero(drop) {
    let tree = unsafe_position<OrderedTree>(fields.owner);
    usize index = 1u64;
    while (index <= tree.count) {
        drop(prefix_field_row(fields, tree, index));
        index += 1u64;
    }
    fact_tree_clear(fields.owner);
}

extern "C" void invalidate_prefix_fields(PrefixFieldTree tree, address written, usize count,
    address layout, cfn<u32,address,usize> word, cfn<void,address> drop) on cpu
    requires nonzero(tree.stride) requires nonzero(word) requires nonzero(drop) {
    if (unsafe_position<OrderedTree>(tree.owner).count == 0u64) { return; }
    usize index = 0u64;
    while (index < count) {
        let component = unsafe_position<usize>(unsafe_address(address_bits(written) + index * size_of<usize>()));
        let at = prefix_field_at(tree, word(layout, component), 0);
        if (at.row != address()) {
            drop(at.row);
            ordered_tree_erase_slot(tree.owner, tree.stride, at.row);
        }
        index += 1u64;
    }
}

extern "C" void join_prefix_fields(PrefixFieldTree left, PrefixFieldTree right, address output, address choice,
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

extern "C" void common_prefix_borrow(BorrowOutputShape output, BorrowOutputShape left, BorrowOutputShape right,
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
struct CapturedCounters { address entries; usize count; usize capacity; };

address captured_counter_at(address counters, usize index) on cpu {
    return unsafe_address(address_bits(counters) + index * size_of<CapturedCounter>());
}

void add_captured_counter(inout CapturedCounters counters, CapturedCounter counter) on cpu {
    if (counters.count == counters.capacity) {
        let capacity = counters.capacity == 0u64 ? 8u64 : counters.capacity * 2u64;
        let bytes = capacity * size_of<CapturedCounter>();
        let entries = counters.entries == address() ? HeapAlloc(GetProcessHeap(), 0, bytes)
            : HeapReAlloc(GetProcessHeap(), 0, counters.entries, bytes);
        if (entries == address()) { abort(); }
        counters.entries = entries;
        counters.capacity = capacity;
    }
    unsafe_position<CapturedCounter>(captured_counter_at(counters.entries, counters.count)) = counter;
    counters.count += 1u64;
}

void capture_counter_fields(usize binding, address ty, PrefixFieldTree facts, u32 base, u32 start,
    inout CapturedCounters counters, CapturedHost host) on cpu
    requires nonzero(host.type_layout) requires nonzero(host.field) requires nonzero(host.counter_type)
    {
    let shape = host.type_layout(ty);
    if (shape.fields == 0u64 || !prefix_field_range(facts, start, start + shape.bytes)) { return; }
    usize field_index = 0u64;
    while (field_index < shape.fields) {
        let field = host.field(ty, field_index);
        let word = start + field.offset;
        let fact = prefix_field_value(facts, seek_prefix_field(facts, word).entry);
        if (fact != address() && host.counter_type(field.ty) != 0) {
            add_captured_counter(counters, CapturedCounter(binding, fact, word - base));
        } else {
            capture_counter_fields(binding, field.ty, facts, base, word, counters, host);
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

extern "C" void collect_captured_prefixes(address context, usize count, CapturedHost host) on cpu
    requires nonzero(host.capture) requires nonzero(host.type_layout) requires nonzero(host.field)
    requires nonzero(host.counter_type)
    requires nonzero(host.project) requires nonzero(host.emit) {
    CapturedCounters counters = CapturedCounters(address(), 0u64, 0u64);
    usize binding = 0u64;
    while (binding < count) {
        let parameter = host.capture(context, binding);
        if (parameter.readable_single != 0) {
            capture_counter_fields(binding, parameter.ty, parameter.facts, parameter.base, parameter.base, counters, host);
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
            let item = unsafe_position<CapturedCounter>(captured_counter_at(counters.entries, index));
            if (item.binding == domain) {
                finish_captured_counter(counters.entries, index, active);
            } else {
                index += 1u64;
            }
        }
        if (active != 0u64) {
            let layout = host.capture(context, domain);
            let region = CapturedRegion(domain, layout.ty, 0, 0);
            host.project(context, address(), 0u64, CapturedVisit(region, counters.entries, active, address_of(rows)));
        }
        domain += 1u64;
    }
    HeapFree(GetProcessHeap(), 0, counters.entries);
    emit_relation_rows(address_of(rows), context, host.emit);
    fact_tree_clear(address_of(rows));
}

extern "C" void collect_captured_region(address context, address resource, address path, CapturedVisit visit,
    CapturedHost host, CoverageHost coverage) on cpu
    requires nonzero(host.type_layout) requires nonzero(host.field) requires nonzero(host.project) requires nonzero(host.emit)
    requires nonzero(coverage.borrow_edges) requires nonzero(coverage.source) requires nonzero(coverage.same_source)
    requires nonzero(coverage.input_order) requires nonzero(coverage.call_order)
    requires nonzero(coverage.unconditional) requires nonzero(coverage.implied) {
    let region = visit.region;
    let shape = host.type_layout(region.ty);
    usize active = visit.count;
    usize index = 0u64;
    while (index < active) {
        let item = unsafe_position<CapturedCounter>(captured_counter_at(visit.counters, index));
        if (covers_application(item.fact, resource, path, coverage) != 0) {
            insert_relation(visit.rows, PrefixRow(region.domain, item.binding, region.start, shape.bytes, item.word, region.projected));
            finish_captured_counter(visit.counters, index, active);
        } else {
            index += 1u64;
        }
    }
    if (active == 0u64) { return; }
    usize field_index = 0u64;
    while (field_index < shape.fields) {
        let field = host.field(region.ty, field_index);
        let child = CapturedRegion(region.domain, field.ty, region.start + field.offset, 1);
        host.project(context, resource, field_index, CapturedVisit(child, visit.counters, active, visit.rows));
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

extern "C" void group_prefix_publications(address rows, usize count, usize bindings,
    cfn<PrefixRow,address,u64> read_row, address context, PrefixPublicationHost host) on cpu
    requires nonzero(read_row) requires nonzero(host.begin) requires nonzero(host.emit) {
    if (count == 0u64) { return; }
    let head_bytes = bindings * size_of<PrefixPublicationHead>();
    let heads = HeapAlloc(GetProcessHeap(), 8, head_bytes + count * size_of<usize>());
    if (heads == address()) { abort(); }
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
            let batch = host.begin(context, row.counter);
            host.emit(batch.output, row.domain, batch.base + row.word);
            usize next = unsafe_position<usize>(publication_next(links, index + 1u64));
            while (next != 0u64) {
                let related = read_row(rows, next - 1u64);
                host.emit(batch.output, related.domain, batch.base + related.word);
                next = unsafe_position<usize>(publication_next(links, next));
            }
        }
        index += 1u64;
    }
    HeapFree(GetProcessHeap(), 0, heads);
}

extern "C" PrefixDeclarationProblem select_prefix_declarations(address rows, u64 count, PrefixDeclarationMode mode,
    address binding, address layouts, address scope, address relations, address bound, PrefixDeclarationHost host) on cpu
    requires nonzero(host.bind.buffer) requires nonzero(host.bind.counter_type)
    requires nonzero(host.bind.paths.fields.types.inspect) requires nonzero(host.bind.paths.fields.part)
    requires nonzero(host.bind.paths.entry) requires nonzero(host.bind.paths.tag)
    requires nonzero(host.read) requires nonzero(host.bytes) requires nonzero(host.emit) requires nonzero(host.emit_bound) {
    let required = mode == PrefixDeclarationMode::Require;
    let kind = required ? 0 : 1;
    OrderedTree canonical = OrderedTree(address(),0u64,0u64,0u64);
    PrefixDeclarationProblem failure = PrefixDeclarationProblem(0u64, BindProblem::None);
    u64 index = 0u64;
    while (index < count) {
        let item = host.read(rows, index);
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
        let resolved = bind_prefix(item.data, item.count, item.field, u32(required), binding, host.bind);
        if (resolved.problem != BindProblem::None) {
            failure = PrefixDeclarationProblem(index, resolved.problem);
            break;
        }
        let relation = resolved.row;
        if (required) {
            insert_relation(address_of(canonical), relation);
        } else if (mode == PrefixDeclarationMode::BindEnsure) {
            host.emit_bound(bound, rows, relation, index);
        } else {
            if (holds(scope, relation, host.bytes(layouts, relation.domain)) == 0) {
                failure = PrefixDeclarationProblem(index, BindProblem::Unproved);
                break;
            }
            host.emit(relations, relation);
        }
        index += 1u64;
    }
    if (required && failure.problem == BindProblem::None) {
        emit_relation_rows(address_of(canonical), relations, host.emit);
    }
    fact_tree_clear(address_of(canonical));
    return failure;
}

extern "C" PrefixDeclarationProblem prove_bound_prefixes(address rows, u64 count, address layouts, address scope,
    address output, cfn<PrefixRow,address,u64> read_row, cfn<u32,address,u64> bytes,
    cfn<void,address,PrefixRow> emit) on cpu
    requires nonzero(read_row) requires nonzero(bytes) requires nonzero(emit) {
    OrderedTree canonical = OrderedTree(address(),0u64,0u64,0u64);
    u64 index = 0u64;
    while (index < count) {
        let row = read_row(rows, index);
        if (holds(scope, row, bytes(layouts, row.domain)) == 0) {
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

u8 element_path_byte(Text path,u64 at) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(path.bytes)+at));
}

Text element_path_slice(Text path,u64 at,u64 end) on cpu {
    return Text(unsafe_address(address_bits(path.bytes)+at),end-at);
}

extern "C" ElementDeclaration bind_element_declaration(address rows, u64 count, u64 first,
    address context, ElementDeclarationHost host) on cpu
    requires nonzero(host.read) requires nonzero(host.dataset) requires nonzero(host.member)
    requires nonzero(host.selected) requires nonzero(host.component_u32) {
    u64 index = first;
    while (index < count) {
        let declaration = host.read(rows,index);
        if (declaration.predicate != PrefixPredicate::Index
            && declaration.predicate != PrefixPredicate::Range
            && declaration.predicate != PrefixPredicate::Nonzero) {
            index += 1u64;
            continue;
        }
        if (declaration.kind != 0) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Output);
        }

        let path = declaration.data;
        u64 root_end = 0u64;
        while (root_end + 2u64 < path.length) {
            if (element_path_byte(path,root_end) == 91
                && element_path_byte(path,root_end+1u64) == 42
                && element_path_byte(path,root_end+2u64) == 93) { break; }
            root_end += 1u64;
        }
        if (root_end + 2u64 >= path.length) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Path);
        }

        let dataset = host.dataset(context,element_path_slice(path,0u64,root_end),1);
        if (dataset.found == 0) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Resource);
        }
        if (dataset.readable == 0) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Access);
        }

        u64 start = root_end + 3u64;
        u64 end = start;
        while (end < path.length) {
            if (element_path_byte(path,end) == 46) {
                if (end != start && host.member(context,element_path_slice(path,start,end),index) == 0) {
                    return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Member);
                }
                start = end + 1u64;
            }
            end += 1u64;
        }
        if (end != start && host.member(context,element_path_slice(path,start,end),index) == 0) {
            return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::Member);
        }

        u64 target = 0u64;
        if (declaration.predicate == PrefixPredicate::Index) {
            let layout = host.selected(context);
            if (layout.numeric == 0) {
                return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::IndexType);
            }
            u64 component = 0u64;
            while (component < layout.components) {
                if (host.component_u32(context,component) == 0) {
                    return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::IndexType);
                }
                component += 1u64;
            }
            let resource = host.dataset(context,declaration.count,0);
            if (resource.found == 0) {
                return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::IndexTarget);
            }
            target = resource.binding;
        }
        return ElementDeclaration(index,dataset.binding,target,ElementDeclarationState::Ready);
    }
    return ElementDeclaration(index,0u64,0u64,ElementDeclarationState::End);
}

extern "C" u64 order_element_requirements(address facts,u64 count,ElementOrderHost host) on cpu
    requires nonzero(host.before) requires nonzero(host.swap) {
    if (count < 2u64) { return count; }
    let heap = GetProcessHeap();
    let indices = HeapAlloc(heap,0,count*size_of<u64>());
    if (indices == address()) { abort(); }
    u64 at = 0u64;
    while (at < count) {
        unsafe_position<u64>(unsafe_address(address_bits(indices)+at*size_of<u64>())) = at;
        at += 1u64;
    }
    sort_rows<u64>(indices,count,facts,host.before);

    at = 0u64;
    while (at < count) {
        u64 slot = at;
        address entry = unsafe_address(address_bits(indices)+slot*size_of<u64>());
        u64 next = unsafe_position<u64>(entry);
        while (next != at) {
            host.swap(facts,slot,next);
            unsafe_position<u64>(entry) = slot;
            slot = next;
            entry = unsafe_address(address_bits(indices)+slot*size_of<u64>());
            next = unsafe_position<u64>(entry);
        }
        unsafe_position<u64>(entry) = slot;
        at += 1u64;
    }
    HeapFree(heap,0,indices);

    u64 unique = 1u64;
    u64 read = 1u64;
    while (read < count) {
        u64 prior = unique - 1u64;
        if (host.before(address_of(prior),address_of(read),facts)) {
            if (unique != read) { host.swap(facts,unique,read); }
            unique += 1u64;
        }
        read += 1u64;
    }
    return unique;
}

extern "C" i32 compare_element_binding(address key,address row) on cpu {
    let left = unsafe_position<u64>(key);
    let right = unsafe_position<u64>(row);
    return left < right ? i32(-1) : left > right ? i32(1) : i32(0);
}

extern "C" PrefixFieldSpot element_proof_slot(PrefixFieldTree tree,u64 binding,u32 create) on cpu
    requires nonzero(tree.stride) {
    let at = ordered_tree_seek(tree.owner,tree.stride,address_of(binding),c_function(compare_element_binding));
    if (at.entry != address() || create == 0) { return PrefixFieldSpot(at.entry,0); }
    let row = ordered_tree_insert_slot(tree.owner,tree.stride,at.parent,at.order);
    unsafe_position<u64>(row) = binding;
    return PrefixFieldSpot(row,1);
}

extern "C" void drop_element_proofs(PrefixFieldTree fields,cfn<void,address> drop) on cpu requires nonzero(drop) {
    let tree = unsafe_position<OrderedTree>(fields.owner);
    usize index = 1u64;
    while (index <= tree.count) {
        drop(prefix_field_value(fields,prefix_field_row(fields,tree,index)));
        index += 1u64;
    }
    fact_tree_clear(fields.owner);
}

extern "C" void visit_element_proofs(PrefixFieldTree fields,address context,cfn<void,address,u64,address> visit) on cpu
    requires nonzero(visit) {
    FactCursor cursor = ordered_tree_cursor(fields.owner,fields.stride);
    address row = ordered_tree_step(fields.owner,fields.stride,address_of(cursor),0);
    while (row != address()) {
        visit(context,unsafe_position<u64>(row),prefix_field_value(fields,row));
        row = ordered_tree_step(fields.owner,fields.stride,address_of(cursor),0);
    }
}

bool element_write_overlaps(ElementWriteSpan write,ElementComponentSpan field) on cpu {
    return field.word < write.last && u64(write.first) < u64(field.word) + u64(field.bytes);
}

usize element_contract_component(cfn<ElementContractField,address,usize> field,address layout,u32 word) on cpu
    requires nonzero(field) {
    usize component=0u64;
    while(field(layout,component).span.word!=word){component+=1u64;}
    return component;
}

void intersect_element_proof(address slot,RangeInput other) on cpu requires nonzero(other.get) {
    ProofRangeStorage result=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    intersect_ranges(RangeInput(proof_range_records(slot),unsafe_position<ProofRangeStorage>(slot).count,
        c_function(proof_range_record)),other,address_of(result),c_function(proof_range_push));
    proof_range_drop(slot);
    unsafe_position<ProofRangeStorage>(slot)=result;
}

address element_range_slot(address column,usize component) on cpu {
    let width=max(unsafe_position<ProofColumn>(column).count,component+1u64);
    let rows=proof_range_column_resize(column,width,true);
    return proof_field_address(rows,component,size_of<ProofRangeStorage>());
}

address element_domain_slot(address column,usize component) on cpu {
    let width=max(unsafe_position<ProofColumn>(column).count,component+1u64);
    let rows=proof_column_resize(column,ProofColumnKind::Domains,width);
    return proof_field_address(rows,component,size_of<OrderedTree>());
}

void set_element_nonzero(address column,usize component) on cpu {
    let width=max(unsafe_position<ProofColumn>(column).count,component+1u64);
    let rows=proof_column_resize(column,ProofColumnKind::Nonzero,width);
    unsafe_position<u8>(proof_field_address(rows,component,1u64))=u8(1);
}

extern "C" void proof_record_mark_nonzero(address proof,usize component) on cpu {
    set_element_nonzero(proof_record_columns(proof).nonzero,component);
}

ElementProofView borrowed_element_proof(ProofRecordColumns fields,usize component,address full) on cpu {
    let ranges=unsafe_position<ProofColumn>(fields.ranges);
    let domains=unsafe_position<ProofColumn>(fields.domains);
    let nonzero=unsafe_position<ProofColumn>(fields.nonzero);
    address records=full;
    usize count=1u64;
    if(component<ranges.count){
        let range=proof_field_address(ranges.rows,component,size_of<ProofRangeStorage>());
        records=proof_range_records(range);
        count=unsafe_position<ProofRangeStorage>(range).count;
    }
    let domain=component<domains.count ? proof_field_address(domains.rows,component,size_of<OrderedTree>()) : address();
    let present=component<nonzero.count && unsafe_position<u8>(proof_field_address(nonzero.rows,component,1u64))!=u8(0);
    return ElementProofView(records,count,domain,u32(present));
}

extern "C" ElementProofView proof_record_element(address proof,usize component,address full) on cpu {
    return borrowed_element_proof(proof_record_columns(proof),component,full);
}

void restrict_element_range_slot(address slot,RangeInput requirement) on cpu requires nonzero(requirement.get) {
    ProofRangeStorage required=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    let wanted=address_of(required);
    usize at=0u64;
    while(at<requirement.count){
        proof_range_push(wanted,requirement.get(requirement.values,at));
        at+=1u64;
    }
    proof_range_finish(wanted,requirement.count);
    intersect_element_proof(slot,RangeInput(proof_range_records(wanted),
        unsafe_position<ProofRangeStorage>(wanted).count,c_function(proof_range_record)));
    proof_range_drop(wanted);
}

extern "C" void restrict_element_proof(address proof,usize component,RangeInput requirement) on cpu
    requires nonzero(requirement.get) {
    restrict_element_range_slot(element_range_slot(proof_record_columns(proof).ranges,component),requirement);
}

extern "C" void assume_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) {
    usize at=0u64;
    while(at<count){
        let fact=input.requirement(required,at);
        let buffer=input.buffer(input.environment,fact.binding);
        let component=element_contract_component(input.field,buffer.layout,fact.word);
        let place=element_proof_slot(proofs,fact.binding,1);
        let proof=prefix_field_value(proofs,place.row);
        if(place.inserted!=0){initialize_proof_record(proof);}
        let fields=proof_record_columns(proof);
        let range=element_range_slot(fields.ranges,component);
        if(fact.index!=0){
            IndexDomainKey key;
            let raw=unsafe_address(address_bits(address_of(key)));
            unsafe_position<DomainKind>(raw)=DomainKind::Data;
            unsafe_position<u64>(unsafe_address(address_bits(raw)+8u64))=fact.target;
            constrain_proof_range(range,4294967295u64);
            domain_tree_insert(element_domain_slot(fields.domains,component),raw);
        }else{
            restrict_element_range_slot(range,RangeInput(fact.ranges,fact.count,input.range));
            if(fact.known.mask!=0u64){
                IndexDomainKey key;
                let raw=unsafe_address(address_bits(address_of(key)));
                unsafe_position<DomainKind>(raw)=DomainKind::KnownBits;
                write_known_bits_cast(raw,unsafe_position<u8>(fact.scalar),fact.known.mask,fact.known.value);
                if(fact.known.value!=0u64){set_element_nonzero(fields.nonzero,component);}
                domain_tree_insert(element_domain_slot(fields.domains,component),raw);
            }
        }
        at+=1u64;
    }
}

RangeSetProjection element_numeric_projection(FactScalarView scalar,u32 nonzero) on cpu {
    return RangeSetProjection(0u64,scalar.mask,scalar.bias,u32(scalar.kind<=1 && nonzero!=0));
}

BitPattern element_numeric_bits(ElementProofView proof,FactScalarView scalar) on cpu {
    if(scalar.kind>1){return BitPattern(0u64,0u64);}
    return known_proof(scalar.mask,scalar.bias,proof.ranges,proof.count,c_function(proof_range_record),proof.domains);
}

u32 element_view_covers(ElementProofView proof,address scalar,BitPattern known,RangeInput required) on cpu
    requires nonzero(required.get) {
    let encoding=inspect_fact_scalar(scalar);
    let facts=RangeSetRequirement(encoding.bias,element_numeric_bits(proof,encoding),known,
        required.values,required.count,required.get);
    let records=proof.ranges;
    return u32(range_set_covers_projected(address_of(records),proof.count,c_function(proof_range_side),
        element_numeric_projection(encoding,proof.nonzero),facts));
}

extern "C" u32 proof_element_covers(address proof,usize component,address scalar,BitPattern known,RangeInput required) on cpu
    requires nonzero(required.get) {
    let full=BitRange(0u64,18446744073709551615u64);
    let value=proof_record_element(proof,component,address_of(full));
    return element_view_covers(value,scalar,known,required);
}

bool element_index_accepted(ElementProofView proof,usize target,ElementContractInput input,cfn<u32,address,usize,usize> same_length) on cpu
    requires nonzero(input.buffer) requires nonzero(same_length) {
    if(proof.domains!=address()){
        FactCursor cursor=domain_tree_cursor(proof.domains);
        while(true){
            let key=domain_tree_next(proof.domains,address_of(cursor),0);
            if(key==address()){break;}
            if(unsafe_position<DomainKind>(key)==DomainKind::Data){
                let binding=unsafe_position<u64>(unsafe_address(address_bits(key)+8u64));
                if(same_length(input.environment,binding,target)!=0){return true;}
            }
        }
    }
    let records=proof.ranges;
    let bounds=range_set_projected_hull(address_of(records),proof.count,c_function(proof_range_side),
        RangeSetProjection(0u64,4294967295u64,0u64,proof.nonzero));
    return bounds.lower>bounds.upper || bounds.upper<u64(input.buffer(input.environment,target).count);
}

extern "C" u32 prove_element_contracts(PrefixFieldTree proofs,address required,usize count,
    ElementContractInput input,cfn<u32,address,usize,usize> same_length) on cpu
    requires nonzero(proofs.stride) requires nonzero(input.requirement) requires nonzero(input.buffer)
    requires nonzero(input.field) requires nonzero(input.range) requires nonzero(same_length) {
    let full=BitRange(0u64,18446744073709551615u64);
    usize at=0u64;
    while(at<count){
        let fact=input.requirement(required,at);
        let buffer=input.buffer(input.environment,fact.binding);
        if(buffer.empty==0){
            let place=element_proof_slot(proofs,fact.binding,0);
            if(place.row==address()){return 0;}
            let component=element_contract_component(input.field,buffer.layout,fact.word);
            let proof=proof_record_element(prefix_field_value(proofs,place.row),component,address_of(full));
            if(fact.index!=0){
                if(!element_index_accepted(proof,fact.target,input,same_length)){return 0;}
            }else if(element_view_covers(proof,fact.scalar,fact.known,RangeInput(fact.ranges,fact.count,input.range))==0){return 0;}
        }
        at+=1u64;
    }
    return 1;
}

extern "C" ApplicationElementStep next_application_element_requirement(address requirements,usize count,usize start,
    ApplicationElementInput input) on cpu
    requires nonzero(input.source) requires nonzero(input.field) requires nonzero(input.requirement) {
    usize at=start;
    while(at<count){
        let fact=input.requirement(requirements,at);
        let source=input.source(input.data,fact.binding);
        at+=1u64;
        if(source.empty==0){
            let component=element_contract_component(input.field,source.layout,source.root_offset+fact.word);
            return ApplicationElementStep(at,fact.binding,component,1);
        }
    }
    return ApplicationElementStep(at,0u64,0u64,0);
}

extern "C" u32 prove_application_element(address requirements,usize at,address proof,
    cfn<ElementContractFact,address,usize> requirement,cfn<BitRange,address,usize> range,
    address context,cfn<u32,address,usize> index) on cpu
    requires nonzero(requirement) requires nonzero(range) requires nonzero(index) {
    let fact=requirement(requirements,at);
    if(fact.index!=0){return index(context,fact.target);}
    return proof_element_covers(proof,0u64,fact.scalar,fact.known,RangeInput(fact.ranges,fact.count,range));
}

extern "C" void proof_element_ranges(address proof,usize component,address scalar,address output) on cpu {
    let full=BitRange(0u64,18446744073709551615u64);
    let value=proof_record_element(proof,component,address_of(full));
    project_element_view_ranges(value,scalar,output);
}

void project_element_view_ranges(ElementProofView value,address scalar,address output) on cpu {
    let records=value.ranges;
    range_set_project(address_of(records),value.count,c_function(proof_range_side),output,c_function(proof_range_push),
        element_numeric_projection(inspect_fact_scalar(scalar),value.nonzero));
}

void emit_element_range(usize binding,ElementContractField field,ElementProofView proof,ElementContractOutput output) on cpu
    requires nonzero(output.emit) {
    let scalar=inspect_fact_scalar(field.scalar);
    let known=element_numeric_bits(proof,scalar);
    ProofRangeStorage result=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    let storage=unsafe_address(address_bits(address_of(result)));
    project_element_view_ranges(proof,field.scalar,storage);
    let ranges=proof_range_records(storage);
    let count=unsafe_position<ProofRangeStorage>(storage).count;
    if(visible_element_range(scalar,RangeInput(ranges,count,c_function(proof_range_record)),known)){
        output.emit(output.context,ElementContractFact(binding,field.span.word,0,0u64,field.scalar,known,ranges,count));
    }
    proof_range_drop(storage);
}

extern "C" void emit_element_contracts(address proof,usize binding,ElementContractBuffer layout,u32 indices,
    cfn<ElementContractField,address,usize> field,ElementContractOutput output) on cpu
    requires nonzero(field) requires nonzero(output.next)
    requires nonzero(output.emit) {
    // Whole dataset fields and write intervals are in physical byte order.
    let fields=proof_record_columns(proof);
    let full=BitRange(0u64,18446744073709551615u64);
    let filtered=output.writes!=address();
    PrefixWrite written=PrefixWrite(0,0,0);
    if(filtered){written=output.next(output.writes);}
    usize at=0u64;
    while(at<layout.width){
        let selected=field(layout.layout,at);
        if(filtered){
            while(written.present!=0 && written.end<=selected.span.word){written=output.next(output.writes);}
            if(written.present==0){return;}
        }
        if(!filtered || element_write_overlaps(ElementWriteSpan(written.start,written.end),selected.span)){
            let value=borrowed_element_proof(fields,at,address_of(full));
            emit_element_range(binding,selected,value,output);
            if(indices!=0 && u32(unsafe_position<u8>(selected.scalar))==u32(BuiltinScalar::U32) && value.domains!=address()){
                FactCursor cursor=domain_tree_cursor(value.domains);
                while(true){
                    let key=domain_tree_next(value.domains,address_of(cursor),0);
                    if(key==address()){break;}
                    if(unsafe_position<DomainKind>(key)==DomainKind::Data){
                        let target=unsafe_position<u64>(unsafe_address(address_bits(key)+8u64));
                        output.emit(output.context,ElementContractFact(binding,selected.span.word,1,target,address(),
                            BitPattern(0u64,0u64),address(),0u64));
                    }
                }
            }
        }
        at+=1u64;
    }
}

bool visible_element_range(FactScalarView scalar,RangeInput range,BitPattern known) on cpu
    requires nonzero(range.get) {
    if(known.mask!=0u64 || range.count!=1u64){return true;}
    let interval=range.get(range.values,0u64);
    return interval.lower!=0u64 || interval.upper!=scalar.mask;
}

struct ElementObservedBits { BitPattern known; u32 visible; };
ElementObservedBits observed_element_range(address scalar,RangeInput ranges,address domains) on cpu
    requires nonzero(ranges.get) {
    let encoding=inspect_fact_scalar(scalar);
    BitPattern known=BitPattern(0u64,0u64);
    if(encoding.kind<=1){
        known=known_proof(encoding.mask,encoding.bias,ranges.values,ranges.count,ranges.get,domains);
    }
    return ElementObservedBits(known,u32(visible_element_range(encoding,ranges,known)));
}

extern "C" BitRange proof_element_hull(address proof,usize component,address scalar) on cpu {
    let full=BitRange(0u64,18446744073709551615u64);
    let value=proof_record_element(proof,component,address_of(full));
    let records=value.ranges;
    return range_set_projected_hull(address_of(records),value.count,c_function(proof_range_side),
        element_numeric_projection(inspect_fact_scalar(scalar),value.nonzero));
}

struct ProofFieldInput {
    address origins;
    address conditions;
    address ranges;
    usize range_count;
    address domains;
    usize domain_count;
    address nonzero;
    usize nonzero_count;
};

struct ProofFieldOutput { address origins; address conditions; address ranges; address domains; address nonzero; };

ProofFieldInput proof_field_input(ProofRecordColumns fields) on cpu {
    let ranges=unsafe_position<ProofColumn>(fields.ranges);
    let domains=unsafe_position<ProofColumn>(fields.domains);
    let nonzero=unsafe_position<ProofColumn>(fields.nonzero);
    return ProofFieldInput(fields.origins,fields.conditions,ranges.rows,ranges.count,
        domains.rows,domains.count,nonzero.rows,nonzero.count);
}

ProofFieldOutput resize_proof_numeric(ProofRecordColumns fields,usize ranges,usize domains,usize nonzero,bool full) on cpu {
    return ProofFieldOutput(fields.origins,fields.conditions,
        proof_range_column_resize(fields.ranges,ranges,full),
        proof_column_resize(fields.domains,ProofColumnKind::Domains,domains),
        proof_column_resize(fields.nonzero,ProofColumnKind::Nonzero,nonzero));
}

void project_element_domain_row(address nonzero,usize component,address original,address ranges,address domains,
    ElementProjectionHost host) on cpu requires nonzero(host.target) {
    let full=BitRange(0u64,18446744073709551615u64);
    FactCursor cursor=domain_tree_cursor(original);
    while(true){
        let key=domain_tree_next(original,address_of(cursor),0);
        if(key==address()){break;}
        let kind=unsafe_position<DomainKind>(key);
        if(kind==DomainKind::KnownBits){
            if(inspect_domain_cast(key).value!=0u64){set_element_nonzero(nonzero,component);}
            domain_tree_insert(domains,key);
        }else if(kind==DomainKind::Data){
            let binding=unsafe_position<u64>(unsafe_address(address_bits(key)+8u64));
            let bound=proof_record_element(host.target(host.context,binding),0u64,address_of(full));
            if(bound.domains!=address()){domain_tree_append(domains,bound.domains);}
            intersect_element_proof(ranges,RangeInput(bound.ranges,bound.count,c_function(proof_range_record)));
        }
    }
}

extern "C" void project_element_domains(address proof,usize component,address original,
    ElementProjectionHost host) on cpu requires nonzero(host.target) {
    let fields=proof_record_columns(proof);
    let ranges=proof_range_column_row(fields.ranges,component);
    let domains=unsafe_position<ProofColumn>(fields.domains).rows;
    project_element_domain_row(fields.nonzero,component,original,ranges,
        proof_field_address(domains,component,size_of<OrderedTree>()),host);
}

address proof_field_address(address records,usize component,usize stride) on cpu {
    return unsafe_address(address_bits(records)+component*stride);
}

usize proof_field_index(address components,usize ordinal) on cpu {
    return unsafe_position<usize>(proof_field_address(components,ordinal,size_of<usize>()));
}

bool complete_proof_selection(address components,usize count,usize width) on cpu {
    if(count!=width){return false;}
    usize component=0u64;
    while(component<count){
        if(proof_field_index(components,component)!=component){return false;}
        component+=1u64;
    }
    return true;
}

extern "C" void project_element_facts(address output,address source_proof,address components,
    usize count,usize width,ElementProjectionHost host) on cpu requires nonzero(host.target) {
    let original=proof_field_input(proof_record_columns(source_proof));
    let full=components==address() || complete_proof_selection(components,count,width);
    let domains=full ? original.domain_count : count;
    let ranges=full ? max(original.range_count,domains) : count;
    let fields=proof_record_columns(output);
    let range_rows=proof_range_column_resize(fields.ranges,ranges,false);
    let domain_rows=proof_column_resize(fields.domains,ProofColumnKind::Domains,domains);
    usize component=0u64;
    while(component<ranges){
        let source=full ? component : proof_field_index(components,component);
        let range=proof_field_address(range_rows,component,size_of<ProofRangeStorage>());
        if(source<original.range_count){
            proof_range_clone(proof_field_address(original.ranges,source,size_of<ProofRangeStorage>()),range);
        }else{
            proof_range_push(range,BitRange(0u64,18446744073709551615u64));
        }
        if(component<domains && source<original.domain_count){
            let domain=proof_field_address(domain_rows,component,size_of<OrderedTree>());
            let original_domain=proof_field_address(original.domains,source,size_of<OrderedTree>());
            project_element_domain_row(fields.nonzero,component,original_domain,range,domain,host);
        }
        component+=1u64;
    }
}

ProofFieldInput empty_proof_fields() on cpu {
    return ProofFieldInput(address(),address(),address(),0u64,address(),0u64,address(),0u64);
}

void replace_proof_field(ProofFieldOutput output,usize component,ProofFieldInput original,usize source) on cpu {
    origin_rows_replace_field(output.origins,component,original.origins,source);
    condition_slots_replace_field(output.conditions,component,original.conditions,source);

    let ranges=proof_field_address(output.ranges,component,size_of<ProofRangeStorage>());
    proof_range_drop(ranges);
    if(source<original.range_count){
        proof_range_clone(proof_field_address(original.ranges,source,size_of<ProofRangeStorage>()),ranges);
    }else{
        proof_range_push(ranges,BitRange(0u64,18446744073709551615u64));
    }

    let domains=proof_field_address(output.domains,component,size_of<OrderedTree>());
    fact_tree_clear(domains);
    if(source<original.domain_count){
        domain_tree_copy(proof_field_address(original.domains,source,size_of<OrderedTree>()),domains);
    }

    let nonzero=proof_field_address(output.nonzero,component,1u64);
    unsafe_position<u8>(nonzero)=source<original.nonzero_count
        ? unsafe_position<u8>(proof_field_address(original.nonzero,source,1u64)) : u8(0);
}

ProofFieldOutput prepare_proof_write(ProofRecordColumns fields,usize width) on cpu {
    let output=resize_proof_numeric(fields,width,width,width,true);
    origin_rows_resize(output.origins,width);
    condition_slots_resize(output.conditions,width);
    return output;
}

void clear_proof_numeric(ProofRecordColumns fields) on cpu {
    origin_rows_clear(fields.origins);
    condition_slots_clear(fields.conditions);
    proof_range_column_clear(fields.ranges);
    proof_column_clear(fields.nonzero,ProofColumnKind::Nonzero);
    proof_column_clear(fields.domains,ProofColumnKind::Domains);
}

void reset_proof_fields(ProofRecordColumns fields,usize width,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    proof_owned_column_resize(fields.views,width,host.views);
    clear_proof_numeric(fields);
    proof_owned_column_clear(fields.addresses,host.addresses);
}

void resize_proof_storage(ProofRecordColumns output,usize width,bool addresses,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    proof_owned_column_resize(output.views,width,host.views);
    if(addresses){proof_owned_column_resize(output.addresses,width,host.addresses);}
}

void copy_proof_storage_row(ProofRecordColumns output,usize at,ProofRecordColumns source,usize component,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) {
    let views=unsafe_position<ProofColumn>(output.views);
    proof_owned_column_replace_row(source.views,component,proof_field_address(views.rows,at,host.views.stride),host.views);
    let addresses=unsafe_position<ProofColumn>(output.addresses);
    if(addresses.count!=0u64){
        proof_owned_column_replace_row(source.addresses,component,
            proof_field_address(addresses.rows,at,host.addresses.stride),host.addresses);
    }
}

void move_proof_storage_row(ProofRecordColumns output,usize at,ProofRecordColumns source,usize component,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let views=unsafe_position<ProofColumn>(output.views);
    proof_owned_column_move_row(source.views,component,proof_field_address(views.rows,at,host.views.stride),host.views);
    let addresses=unsafe_position<ProofColumn>(output.addresses);
    if(addresses.count!=0u64){
        proof_owned_column_move_row(source.addresses,component,
            proof_field_address(addresses.rows,at,host.addresses.stride),host.addresses);
    }
}

extern "C" void assign_proof_fields(address proof,address fresh,address components,usize count,usize width) on cpu {
    let output=prepare_proof_write(proof_record_columns(proof),width);
    let original=proof_field_input(proof_record_columns(fresh));
    usize source=0u64;
    while(source<count){
        replace_proof_field(output,proof_field_index(components,source),original,source);
        source+=1u64;
    }
}

extern "C" void forget_proof_fields(address proof,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let fields=proof_record_columns(proof);
    if(complete_proof_selection(components,count,width)){
        reset_proof_fields(fields,width,host);
        return;
    }
    resize_proof_storage(fields,width,unsafe_position<ProofColumn>(fields.addresses).count!=0u64,host);
    let output=prepare_proof_write(fields,width);
    let original=empty_proof_fields();
    usize at=0u64;
    while(at<count){
        let component=proof_field_index(components,at);
        replace_proof_field(output,component,original,0u64);
        proof_owned_column_reset_row(fields.addresses,component,host.addresses);
        at+=1u64;
    }
}

void copy_proof_numeric(ProofRecordColumns output,ProofRecordColumns original) on cpu {
    origin_rows_copy(original.origins,output.origins);
    condition_slots_copy(original.conditions,output.conditions);
    proof_range_column_copy(original.ranges,output.ranges);
    proof_column_copy(original.nonzero,output.nonzero,ProofColumnKind::Nonzero);
    proof_column_copy(original.domains,output.domains,ProofColumnKind::Domains);
}

extern "C" void copy_proof_fields(address result,address source,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) {
    let output=proof_record_columns(result);
    let original=proof_record_columns(source);
    clear_proof_numeric(output);
    proof_owned_column_clear(output.views,host.views);
    proof_owned_column_clear(output.addresses,host.addresses);
    copy_proof_numeric(output,original);
    proof_owned_column_copy(original.views,output.views,host.views);
    proof_owned_column_copy(original.addresses,output.addresses,host.addresses);
}

extern "C" void copy_numeric_proof_fields(address result,address source) on cpu {
    copy_proof_numeric(proof_record_columns(result),proof_record_columns(source));
}

extern "C" void select_proof_fields(address output,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) {
    if(complete_proof_selection(components,count,width)){
        copy_proof_fields(output,source,host);
        return;
    }
    let fields=proof_record_columns(output);
    let source_fields=proof_record_columns(source);
    resize_proof_storage(fields,count,unsafe_position<ProofColumn>(source_fields.addresses).count!=0u64,host);
    let selected=prepare_proof_write(fields,count);
    let original=proof_field_input(source_fields);
    usize at=0u64;
    while(at<count){
        let component=proof_field_index(components,at);
        replace_proof_field(selected,at,original,component);
        copy_proof_storage_row(fields,at,source_fields,component,host);
        at+=1u64;
    }
}

extern "C" void write_element_proof(PrefixFieldTree proofs,usize binding,ElementWriteSpan write,
    address layout,usize width,address fresh,cfn<ElementComponentSpan,address,usize> field,
    ProofStorageRows host) on cpu requires nonzero(proofs.stride) requires nonzero(field)
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let present=fresh!=address();
    let place=element_proof_slot(proofs,binding,u32(present));
    if(place.row==address()){return;}
    let proof=prefix_field_value(proofs,place.row);
    if(place.inserted!=0){initialize_proof_record(proof);}
    let fields=proof_record_columns(proof);
    // Whole dataset fields are in physical byte order.
    let complete=width==0u64 || (element_write_overlaps(write,field(layout,0u64)) &&
        element_write_overlaps(write,field(layout,width-1u64)));
    if(complete){
        reset_proof_fields(fields,width,host);
        if(!present){return;}
    }else{
        resize_proof_storage(fields,width,unsafe_position<ProofColumn>(fields.addresses).count!=0u64,host);
    }
    let output=prepare_proof_write(fields,width);
    let original=present ? proof_field_input(proof_record_columns(fresh)) : empty_proof_fields();
    usize component=0u64;
    while(component<width){
        if(complete || element_write_overlaps(write,field(layout,component))){
            replace_proof_field(output,component,original,component);
            if(!complete){proof_owned_column_reset_row(fields.addresses,component,host.addresses);}
        }
        component+=1u64;
    }
}

extern "C" void copy_selected_proof_fields(address proof,address source,address components,usize count,usize width,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.drop) requires nonzero(host.views.empty) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.drop) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.copy) {
    if(complete_proof_selection(components,count,width)){
        copy_proof_fields(proof,source,host);
        return;
    }
    let fields=proof_record_columns(proof);
    let source_fields=proof_record_columns(source);
    let addresses=unsafe_position<ProofColumn>(fields.addresses).count!=0u64
        || unsafe_position<ProofColumn>(source_fields.addresses).count!=0u64;
    resize_proof_storage(fields,width,addresses,host);
    let output=prepare_proof_write(fields,width);
    let original=proof_field_input(source_fields);
    usize at=0u64;
    while(at<count){
        let component=proof_field_index(components,at);
        replace_proof_field(output,component,original,component);
        copy_proof_storage_row(fields,component,source_fields,component,host);
        at+=1u64;
    }
}

extern "C" void move_proof_fields(address proof,address fresh,address components,usize count,usize width,
    u32 same_indices,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let fields=proof_record_columns(proof);
    if(complete_proof_selection(components,count,width)){
        clear_proof_numeric(fields);
        proof_owned_column_clear(fields.views,host.views);
        proof_owned_column_clear(fields.addresses,host.addresses);
        unsafe_position<ProofRecord>(proof)=unsafe_position<ProofRecord>(fresh);
        initialize_proof_record(fresh);
        return;
    }
    let source_fields=proof_record_columns(fresh);
    let addresses=unsafe_position<ProofColumn>(fields.addresses).count!=0u64
        || unsafe_position<ProofColumn>(source_fields.addresses).count!=0u64;
    resize_proof_storage(fields,width,addresses,host);
    let output=prepare_proof_write(fields,width);
    let original=proof_field_input(source_fields);
    usize at=0u64;
    while(at<count){
        let component=proof_field_index(components,at);
        let source=same_indices!=0 ? component : at;
        origin_rows_move_field(output.origins,component,original.origins,source);
        condition_slots_move_field(output.conditions,component,original.conditions,source);

        let ranges=proof_field_address(output.ranges,component,size_of<ProofRangeStorage>());
        proof_range_drop(ranges);
        if(source<original.range_count){
            let row=proof_field_address(original.ranges,source,size_of<ProofRangeStorage>());
            unsafe_position<ProofRangeStorage>(ranges)=unsafe_position<ProofRangeStorage>(row);
            unsafe_position<ProofRangeStorage>(row)=ProofRangeStorage(0u64,BitRange(0u64,0u64));
        }else{
            proof_range_push(ranges,BitRange(0u64,18446744073709551615u64));
        }

        let domains=proof_field_address(output.domains,component,size_of<OrderedTree>());
        fact_tree_clear(domains);
        if(source<original.domain_count){
            let row=proof_field_address(original.domains,source,size_of<OrderedTree>());
            unsafe_position<OrderedTree>(domains)=unsafe_position<OrderedTree>(row);
            unsafe_position<OrderedTree>(row)=OrderedTree(address(),0u64,0u64,0u64);
        }
        unsafe_position<u8>(proof_field_address(output.nonzero,component,1u64))=source<original.nonzero_count
            ? unsafe_position<u8>(proof_field_address(original.nonzero,source,1u64)) : u8(0);
        move_proof_storage_row(fields,component,source_fields,source,host);
        at+=1u64;
    }
}

void constrain_proof_range(address storage,u64 limit) on cpu {
    usize count=unsafe_position<ProofRangeStorage>(storage).count;
    while(count!=0u64){
        let last=proof_range_get(storage,count-1u64);
        if(last.lower<limit){
            if(last.upper>=limit){proof_range_set(storage,count-1u64,BitRange(last.lower,limit-1u64));}
            break;
        }
        count-=1u64;
    }
    proof_range_truncate(storage,count);
}

void conjoin_proof_range(address storage,ProofFieldInput original,usize component,u64 limit) on cpu {
    if(component<original.range_count){
        let row=proof_field_address(original.ranges,component,size_of<ProofRangeStorage>());
        intersect_element_proof(storage,RangeInput(proof_range_records(row),
            unsafe_position<ProofRangeStorage>(row).count,c_function(proof_range_record)));
    }
    if(limit!=18446744073709551615u64){constrain_proof_range(storage,limit);}
}

u64 conjoin_proof_domains(address output,address original,address nonzero,u32 apply_bounds) on cpu {
    FactCursor cursor=domain_tree_cursor(original);
    u64 limit=18446744073709551615u64;
    while(true){
        let key=domain_tree_next(original,address_of(cursor),0);
        if(key==address()){return limit;}
        if(apply_bounds!=0){
            let kind=unsafe_position<DomainKind>(key);
            if(kind==DomainKind::Fixed){
                let payload=unsafe_address(address_bits(key)+4u64);
                limit=min(limit,u64(unsafe_position<u32>(payload)));
            }else if(kind==DomainKind::Data || kind==DomainKind::Tile ||
                     kind==DomainKind::View || kind==DomainKind::ApplicationData){
                limit=min(limit,4294967295u64);
            }else if(kind==DomainKind::KnownBits && inspect_domain_cast(key).value!=0u64){
                unsafe_position<u8>(nonzero)=u8(1);
            }
        }
        domain_tree_insert(output,key);
    }
}

void conjoin_proof_numeric(ProofFieldOutput output,ProofFieldInput original,usize component,u32 apply_bounds) on cpu {
    let nonzero=proof_field_address(output.nonzero,component,1u64);
    if(component<original.nonzero_count &&
        unsafe_position<u8>(proof_field_address(original.nonzero,component,1u64))!=u8(0)){
        unsafe_position<u8>(nonzero)=u8(1);
    }
    u64 limit=18446744073709551615u64;
    if(component<original.domain_count){
        let target=proof_field_address(output.domains,component,size_of<OrderedTree>());
        let domains=proof_field_address(original.domains,component,size_of<OrderedTree>());
        limit=conjoin_proof_domains(target,domains,nonzero,apply_bounds);
    }
    conjoin_proof_range(proof_field_address(output.ranges,component,size_of<ProofRangeStorage>()),original,component,limit);
}

extern "C" void conjoin_proof_fields(address proof,address source,usize width) on cpu {
    let output=resize_proof_numeric(proof_record_columns(proof),width,width,width,true);
    let original=proof_field_input(proof_record_columns(source));
    condition_slots_resize(output.conditions,width);
    usize component=0u64;
    while(component<width){
        conjoin_proof_numeric(output,original,component,1);
        condition_slots_conjoin_field(output.conditions,component,original.conditions);
        component+=1u64;
    }
}

extern "C" void share_proof_length(address proof,address source) on cpu {
    let fields=proof_record_columns(proof);
    let ranges=max(unsafe_position<ProofColumn>(fields.ranges).count,1u64);
    let domains=max(unsafe_position<ProofColumn>(fields.domains).count,1u64);
    let nonzero=max(unsafe_position<ProofColumn>(fields.nonzero).count,1u64);
    let output=resize_proof_numeric(fields,ranges,domains,nonzero,true);
    let original=proof_field_input(proof_record_columns(source));
    origin_rows_merge_first(output.origins,original.origins);
    conjoin_proof_numeric(output,original,0u64,0);
}

struct CapturedLengthRow { usize member; usize tail; usize next_group; };

address captured_length_row(address rows, usize index) on cpu {
    return unsafe_address(address_bits(rows) + index * size_of<CapturedLengthRow>());
}

extern "C" void collect_captured_lengths(address context, usize count, CapturedLengthHost host) on cpu
    requires nonzero(host.same) requires nonzero(host.emit) {
    if (count < 2u64) { return; }
    let heap = GetProcessHeap();
    let rows = HeapAlloc(heap, 0, count * size_of<CapturedLengthRow>());
    if (rows == address()) { abort(); }
    usize first = count;
    usize last = count;
    usize binding = 0u64;
    while (binding < count) {
        unsafe_position<CapturedLengthRow>(captured_length_row(rows, binding)) = CapturedLengthRow(count, binding, count);
        usize group = first;
        while (group != count && host.same(context, binding, group) == 0) {
            group = unsafe_position<CapturedLengthRow>(captured_length_row(rows, group)).next_group;
        }
        if (group == count) {
            if (first == count) { first = binding; }
            else { unsafe_position<CapturedLengthRow>(captured_length_row(rows, last)).next_group = binding; }
            last = binding;
        } else {
            let tail = unsafe_position<CapturedLengthRow>(captured_length_row(rows, group)).tail;
            unsafe_position<CapturedLengthRow>(captured_length_row(rows, tail)).member = binding;
            unsafe_position<CapturedLengthRow>(captured_length_row(rows, group)).tail = binding;
        }
        binding += 1u64;
    }
    usize group = first;
    while (group != count) {
        let row = unsafe_position<CapturedLengthRow>(captured_length_row(rows, group));
        usize binding_index = row.member;
        while (binding_index != count) {
            host.emit(context, CapturedLengthPair(group, binding_index));
            binding_index = unsafe_position<CapturedLengthRow>(captured_length_row(rows, binding_index)).member;
        }
        group = row.next_group;
    }
    HeapFree(heap, 0, rows);
}

extern "C" u32 capture_elements_from(CallAccess access) on cpu {
    return (access == CallAccess::Read || access == CallAccess::InOut) ? 1 : 0;
}

usize captured_element_component(read CapturedElementLayout layout, ElementContractField projected,
    u32 scalar, cfn<ElementContractField,address,usize> field) on cpu requires nonzero(field) {
    let word = layout.base + projected.span.word;
    usize component = 0u64;
    while (true) {
        let root = field(layout.root, component);
        if (root.span.word == word && u32(unsafe_position<u8>(root.scalar)) == scalar) {
            return component;
        }
        component += 1u64;
    }
}

extern "C" void collect_captured_elements(CapturedElementLayout layout, address model, address context,
    address output, CapturedElementHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.observe)
    requires nonzero(host.index_known) requires nonzero(host.emit) {
    usize field = 0u64;
    while (field < layout.width) {
        let projected = host.field(layout.projected, field);
        let scalar = u32(unsafe_position<u8>(projected.scalar));
        if (scalar != u32(BuiltinScalar::Bool)) {
            let component = captured_element_component(layout, projected, scalar, host.field);
            ProofRangeStorage observed = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
            let storage = unsafe_address(address_bits(address_of(observed)));
            let domains = host.observe(model, component, storage);
            let records = proof_range_records(storage);
            let count = unsafe_position<ProofRangeStorage>(storage).count;
            if (scalar == u32(BuiltinScalar::U32)) {
                let upper = count == 0u64 ? 0u64 : proof_range_record(records, count - 1u64).upper;
                usize target = 0u64;
                while (target < layout.targets) {
                    if (host.index_known(context, component, target, upper, u32(count != 0u64)) != 0) {
                        host.emit(output, ElementContractFact(layout.binding, projected.span.word, 1,
                            target, address(), BitPattern(0u64, 0u64), address(), 0u64));
                    }
                    target += 1u64;
                }
            }
            let range = observed_element_range(projected.scalar,
                RangeInput(records, count, c_function(proof_range_record)), domains);
            if (range.visible != 0) {
                host.emit(output, ElementContractFact(layout.binding, projected.span.word, 0,
                    0u64, projected.scalar, range.known, records, count));
            }
            proof_range_drop(storage);
        }
        field += 1u64;
    }
}

extern "C" void capture_uniform_range(CapturedUniformRangeInput input, RangeInput observed, address output,
    cfn<void,address,BitRange> append) on cpu requires nonzero(observed.get) requires nonzero(append) {
    if (input.nonzero == 0 && observed.count == 1u64) {
        let full = observed.get(observed.values, 0u64);
        if (full.lower == 0u64 && full.upper == input.mask) { return; }
    }
    u64 i = 0u64;
    while (i < observed.count) {
        let item = observed.get(observed.values, i);
        if (input.nonzero != 0 && item.lower <= input.zero && input.zero <= item.upper) {
            if (item.lower < input.zero) { append(output, BitRange(item.lower, input.zero - 1u64)); }
            if (input.zero < item.upper) { append(output, BitRange(input.zero + 1u64, item.upper)); }
        } else {
            append(output, item);
        }
        i += 1u64;
    }
}

extern "C" u32 known_index(address domains, address target, u32 minimum, address context, KnownIndexHost host)
    on cpu requires nonzero(host.same_length) requires nonzero(host.upper) requires nonzero(host.next_length) {
    if (domain_tree_contains(domains, target) != 0) { return 1; }
    if (unsafe_position<DomainKind>(target) == DomainKind::Data) {
        let binding = unsafe_position<usize>(unsafe_address(address_bits(target) + 8u64));
        FactCursor cursor = domain_tree_cursor(domains);
        while (true) {
            let key = domain_tree_next(domains, address_of(cursor), 0);
            if (key == address()) { break; }
            if (unsafe_position<DomainKind>(key) == DomainKind::Data) {
                let other = unsafe_position<usize>(unsafe_address(address_bits(key) + 8u64));
                if (host.same_length(context, binding, other) != 0) { return 1; }
            }
        }
    }
    let upper = host.upper(context);
    if (upper.present == 0 || upper.value < u64(minimum)) { return 1; }
    while (true) {
        let length = host.next_length(context);
        if (length == KnownIndexLength::Match) { return 1; }
        if (length == KnownIndexLength::Exhausted) { return 0; }
    }
}

address conjoin_index_path(address left, address right) on cpu {
    let combined = combine_clause_both(left, right);
    clause_release(left);
    clause_release(right);
    return combined;
}

void add_index_path_fact(address facts, FactView view) on cpu {
    FactKey key;
    let raw = unsafe_address(address_bits(address_of(key)));
    materialize_fact(view, raw);
    fact_tree_insert(facts, raw);
}

extern "C" u32 scoped_index(ScopedIndexInput input, address environment, address context, ScopedIndexHost host)
    on cpu requires nonzero(host.condition) requires nonzero(host.length) requires nonzero(host.overlaps) {
    let available = checked_clause_facts(environment);
    address known = combine_clause_both(input.path, available);
    clause_release(available);
    usize part = 0u64;
    while (part <= input.lengths) {
        let cases = host.condition(context, part);
        if (cases.no != address()) {
            known = conjoin_index_path(known, combine_clause_either(cases.no, cases.yes));
        }
        part += 1u64;
    }

    OrderedTree outside = OrderedTree(address(), 0u64, 0u64, 0u64);
    let violations = address_of(outside);
    let scalar = u8(u32(BuiltinScalar::U32));
    let unsigned32 = address_of(scalar);
    add_index_path_fact(violations, FactView(1, FactKind::Outside, input.identity, address(),
        input.domain, address(), 0u64, 0u64, 0, 0));
    add_index_path_fact(violations, fact_bound(input.identity, unsigned32, u64(input.limit), 1));
    usize length = 0u64;
    while (length < input.lengths) {
        OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
        let origins = host.length(context, length, address_of(facts));
        known = conjoin_index_path(known, checked_clause_facts(address_of(facts)));
        usize origin = 0u64;
        while (origin < origins.count) {
            let identity = unsafe_address(address_bits(origins.identities) + origin * size_of<NumericIdentity>());
            add_index_path_fact(violations, FactView(1, FactKind::Below, identity, input.identity,
                address(), unsigned32, 0u64, 0u64, 0, 0));
            origin += 1u64;
        }
        length += 1u64;
    }
    let rejected = checked_clause_facts(violations);
    let overlaps = host.overlaps(known, rejected);
    clause_release(rejected);
    clause_release(known);
    return u32(overlaps == 0);
}

extern "C" void RtlMoveMemory(address output, address input, usize bytes) on cpu from "KERNEL32.dll";

bool resource_length_key(address key, address target) on cpu {
    let requested = unsafe_position<DomainKind>(target);
    DomainKind length;
    usize bytes = 0u64;
    if (requested == DomainKind::Data || requested == DomainKind::DataLength) {
        length = DomainKind::DataLength;
        bytes = size_of<usize>();
    } else if (requested == DomainKind::Tile || requested == DomainKind::TileLength) {
        length = DomainKind::TileLength;
    } else if (requested == DomainKind::View || requested == DomainKind::ViewLength) {
        length = DomainKind::ViewLength;
        bytes = 3u64 * size_of<NumericIdentity>();
    } else if (requested == DomainKind::ApplicationData || requested == DomainKind::ApplicationLength) {
        length = DomainKind::ApplicationLength;
        bytes = size_of<NumericIdentity>();
    } else {
        return false;
    }
    unsafe_position<DomainKind>(key) = length;
    if (bytes != 0u64) {
        RtlMoveMemory(unsafe_address(address_bits(key) + 8u64),
            unsafe_address(address_bits(target) + 8u64), bytes);
    }
    return true;
}

u32 retain_resource_length(ResourceLengthMode mode, u32 bound, address proof, usize component, address context,
    ResourceLengthHost host) on cpu requires nonzero(host.measure) requires nonzero(host.emit) {
    let value = host.measure(context, proof, component);
    if (mode == ResourceLengthMode::LowerAndProofs) { host.emit(context, proof, component); }
    return mode == ResourceLengthMode::Upper ? min(bound, value) : max(bound, value);
}

extern "C" u32 resource_length_query(address target, ResourceLengthMode mode, u32 initial, address selected,
    address context, ResourceLengthHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.field) requires nonzero(host.measure) requires nonzero(host.emit) {
    IndexDomainKey key;
    let raw = unsafe_address(address_bits(address_of(key)));
    u32 bound = initial;
    if (mode != ResourceLengthMode::Upper && unsafe_position<DomainKind>(target) == DomainKind::Fixed) {
        bound = unsafe_position<u32>(unsafe_address(address_bits(target) + 4u64));
    }
    if (resource_length_key(raw, target)) {
        ResourceLengthSource source = host.next(context);
        while (source.proof != address()) {
            usize component = 0u64;
            while (component < source.width) {
                let value = host.field(source, component);
                if (value.scalar == u32(BuiltinScalar::U32) && value.domains != address() &&
                    domain_tree_contains(value.domains, raw) != 0) {
                    bound = retain_resource_length(mode, bound, source.proof, component, context, host);
                }
                component += 1u64;
            }
            source = host.next(context);
        }
    }
    if (selected != address()) {
        bound = retain_resource_length(mode, bound, selected, 0u64, context, host);
    }
    return bound;
}

bool integer_scope_scalar(address scalar) on cpu {
    let kind = inspect_fact_scalar(scalar).kind;
    return kind == 0 || kind == 1;
}

void narrow_scope_casts(address columns,usize component,address facts,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow) {
    let domains=sparse_proof_domain(columns,component);
    if(domains==address()){return;}
    OrderedTree selected = OrderedTree(address(), 0u64, 0u64, 0u64);
    address result = address_of(selected);
    FactCursor cursor = domain_tree_cursor(domains);
    let sets = array<address,1>(facts);
    while (true) {
        let domain = domain_tree_next(domains, address_of(cursor), 0);
        if (domain == address()) { break; }
        let cast = inspect_common_range(domain);
        if (cast.identity == address()) { continue; }
        address extended = unsafe_address(address_bits(cast.targets) + 1u64);
        address target = unsafe_address(address_bits(cast.targets) + 2u64);
        if (!integer_scope_scalar(cast.source) || !integer_scope_scalar(cast.targets)
            || !integer_scope_scalar(extended) || !integer_scope_scalar(target)) { continue; }
        let bits = known_fact_values(address_of(sets), 1u64, cast.identity, cast.source);
        if (bits.present == 0) { continue; }
        let narrowed = known_cast_path(cast.source, cast.targets, 3u64, 3u64, bits.pattern);
        if (narrowed.mask == 0u64) { continue; }
        IndexDomainKey output;
        let raw = unsafe_address(address_bits(address_of(output)));
        write_scope_known_bits(raw, unsafe_position<u8>(target), narrowed.mask, narrowed.value);
        domain_tree_insert(result, raw);
    }
    cursor = domain_tree_cursor(result);
    while (true) {
        let domain = domain_tree_next(result, address_of(cursor), 0);
        if (domain == address()) { break; }
        bind_sparse_proof_domain(columns,component,domain,grow);
    }
    fact_tree_clear(result);
}

extern "C" void apply_scope_proof(ProofScalarRows scalars,usize width,address origins,usize origin_count,
    address facts,address columns,cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu
    requires nonzero(grow) {
    usize index = 0u64;
    while (index < width) {
        let i = index;
        index += 1u64;
        narrow_scope_casts(columns,i,facts,grow);
        if (i >= origin_count) { continue; }
        let row = origin_row(origins, i);
        FactCursor cursor = fact_tree_cursor(facts);
        while (true) {
            let entry = fact_tree_next(facts, address_of(cursor), 0);
            if (entry == address()) { break; }
            let fact = inspect_fact(entry);
            if (fact.kind == FactKind::Equal || fact.kind == FactKind::NotEqual
                || fact.kind == FactKind::Below || fact.kind == FactKind::Predicate) { continue; }
            if (origin_list_contains(row, fact.first)) {
                refine_sparse_proof_fact(columns,i,sparse_proof_scalar(scalars,i),fact,grow);
            }
        }
    }
}
