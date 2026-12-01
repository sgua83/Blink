module bootstrap.prefix_facts;
import bootstrap.proof_facts;
import bootstrap.names;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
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

extern "C" u32 keep_relation(address context, address input) on cpu {
    CountWrite write = unsafe_position<CountWrite>(context);
    PrefixRow row = unsafe_position<PrefixRow>(input);
    return u32(row.counter != write.binding || row.word >= write.end
        || u64(write.start) >= u64(row.word) + 4u64);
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

extern "C" u32 covers_input(address rows, u64 count, cfn<PrefixRow,address,u64> read_row,
    PrefixRow required, u32 domain_bytes) on cpu requires nonzero(read_row) {
    u64 index = 0u64;
    while (index < count) {
        if (covers(read_row(rows, index), required, domain_bytes)) { return 1; }
        index += 1u64;
    }
    return 0;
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
    FactCursor sorted = ordered_tree_cursor(target, stride);
    address entry = ordered_tree_step(target, stride, address_of(sorted), 0);
    while (entry != address()) {
        emit(output, unsafe_position<PrefixRow>(entry));
        entry = ordered_tree_step(target, stride, address_of(sorted), 0);
    }
    fact_tree_clear(target);
}
