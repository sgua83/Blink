module bootstrap.stack_report;
import bootstrap.combine;
import bootstrap.bindings;
import bootstrap.names;

enum StackBudget:u32 { NotSupplied=0; LocalExceeds=1; UpperFits=2; UpperExceeds=3; Unknown=4; };
struct StackAmount { u64 low; u64 high; };
struct StackMetric { StackAmount amount; u32 closed; u32 upper; StackBudget capacity; };
struct StackRow {
    StackFrame frame;
    StackMetric metric;
    u64 pending;
    u64 parents;
    u64 reasons;
    u64 callees;
};
struct StackParent { u64 parent; u64 next; u32 tail; };
struct StackBuffer { address data; u64 capacity; };
struct StackText { address next; u64 bytes; };
struct StackGraph {
    address rows;
    address ready;
    BindingForest forest;
    u64 node_capacity;
    StackBuffer edges;
    u64 edge_count;
    address texts;
};

address at_byte(address data, u64 offset) on cpu {
    return unsafe_address(address_bits(data) + offset);
}

address row_at(address rows, u64 index) on cpu {
    return at_byte(rows, index * size_of<StackRow>());
}

address word_at(address words, u64 index) on cpu {
    return at_byte(words, index * size_of<u64>());
}

address allocate(cfn<address,address,u64,u64> resize, u64 bytes) on cpu requires nonzero(resize) {
    return bytes == 0u64 ? address() : resize(address(), 0u64, bytes);
}

void release(cfn<address,address,u64,u64> resize, address data, u64 bytes) on cpu requires nonzero(resize) {
    if (bytes != 0u64) { resize(data, bytes, 0u64); }
}

StackBuffer grow(cfn<address,address,u64,u64> resize, StackBuffer buffer, u64 stride) on cpu
    requires nonzero(resize) {
    u64 capacity = buffer.capacity == 0u64 ? 16u64 : 2u64 * buffer.capacity;
    address data = resize(buffer.data, buffer.capacity * stride, capacity * stride);
    return StackBuffer(data, capacity);
}

BindingKey name_key(StackName name) on cpu {
    return BindingKey(BindingBytes(name.data, name.length), BindingBytes(address(), 0u64));
}

BindingKey position_key(address position) on cpu {
    return BindingKey(BindingBytes(position, size_of<u64>()),
        BindingBytes(at_byte(position, size_of<u64>()), size_of<u32>()));
}

u64 set_key(inout StackGraph graph, cfn<address,address,u64,u64> resize,
    u64 root, BindingKey key, u64 value, bool replace) on cpu requires nonzero(resize) {
    if (graph.forest.count == graph.node_capacity) {
        StackBuffer storage = grow(resize, StackBuffer(graph.forest.nodes, graph.node_capacity), size_of<BindingNode>());
        graph.forest.nodes = storage.data;
        graph.node_capacity = storage.capacity;
    }
    BindingInsert result = insert_binding(graph.forest, root, key, value, replace);
    return result.root;
}

void add_reason(inout StackGraph graph, cfn<address,address,u64,u64> resize,
    address row, StackName name) on cpu requires nonzero(resize) {
    u64 root = unsafe_position<StackRow>(row).reasons;
    unsafe_position<StackRow>(row).reasons = set_key(graph, resize, root, name_key(name), 0u64, false);
}

void add_callee(inout StackGraph graph, cfn<address,address,u64,u64> resize,
    address row, StackName name) on cpu requires nonzero(resize) {
    u64 root = unsafe_position<StackRow>(row).callees;
    unsafe_position<StackRow>(row).callees = set_key(graph, resize, root, name_key(name), 0u64, false);
}

void merge_reasons(inout StackGraph graph, cfn<address,address,u64,u64> resize,
    address row, u64 source) on cpu requires nonzero(resize) {
    u64 root = unsafe_position<StackRow>(row).reasons;
    u64 current = first(graph.forest, source);
    while (current != 0u64) {
        BindingNode node = node_at(graph.forest, current);
        root = set_key(graph, resize, root, node.key, 0u64, false);
        current = next(graph.forest, current);
    }
    unsafe_position<StackRow>(row).reasons = root;
}

void add_edge(inout StackGraph graph, cfn<address,address,u64,u64> resize,
    u64 parent, u64 child, u32 tail) on cpu requires nonzero(resize) {
    if (graph.edge_count == graph.edges.capacity) {
        graph.edges = grow(resize, graph.edges, size_of<StackParent>());
    }
    address target = row_at(graph.rows, child);
    address edge = at_byte(graph.edges.data, graph.edge_count * size_of<StackParent>());
    unsafe_position<StackParent>(edge) = StackParent(parent, unsafe_position<StackRow>(target).parents, tail);
    graph.edge_count += 1u64;
    unsafe_position<StackRow>(target).parents = graph.edge_count;
    address source = row_at(graph.rows, parent);
    unsafe_position<StackRow>(source).pending += 1u64;
    add_callee(graph, resize, source, unsafe_position<StackRow>(target).frame.name);
}

StackAmount add_amount(StackAmount value, u64 add) on cpu {
    u64 low = value.low + add;
    return StackAmount(low, value.high + (low < value.low ? 1u64 : 0u64));
}

bool less_amount(StackAmount left, StackAmount right) on cpu {
    return left.high < right.high || (left.high == right.high && left.low < right.low);
}

void raise_amount(address row, StackAmount value) on cpu {
    if (less_amount(unsafe_position<StackRow>(row).metric.amount, value)) {
        unsafe_position<StackRow>(row).metric.amount = value;
    }
}

address allocate_text(inout StackGraph graph, cfn<address,address,u64,u64> resize,
    u64 capacity) on cpu requires nonzero(resize) {
    u64 bytes = size_of<StackText>() + capacity;
    address block = allocate(resize, bytes);
    unsafe_position<StackText>(block) = StackText(graph.texts, bytes);
    graph.texts = block;
    return at_byte(block, size_of<StackText>());
}

struct TextCursor { address data; u64 length; };

extern "C" void append_label(address state, address data, u64 length) on cpu {
    TextCursor cursor = unsafe_position<TextCursor>(state);
    u64 index = 0u64;
    while (index < length) {
        unsafe_position<u8>(at_byte(cursor.data, cursor.length + index)) = unsafe_position<u8>(at_byte(data, index));
        index += 1u64;
    }
    unsafe_position<TextCursor>(state).length += length;
}

StackName unresolved_name(inout StackGraph graph, cfn<address,address,u64,u64> resize,
    StackName name) on cpu requires nonzero(resize) {
    address bytes = allocate_text(graph, resize, 18u64 + name.length);
    TextCursor cursor = TextCursor(bytes, 0u64);
    report_text(address_of(cursor), c_function(append_label), "unresolved module ");
    append_label(address_of(cursor), name.data, name.length);
    return StackName(bytes, cursor.length);
}

StackName external_name(inout StackGraph graph, cfn<address,address,u64,u64> resize,
    StackName dll, StackName name) on cpu requires nonzero(resize) {
    address bytes = allocate_text(graph, resize, 10u64 + dll.length + name.length);
    TextCursor cursor = TextCursor(bytes, 0u64);
    report_text(address_of(cursor), c_function(append_label), "external ");
    append_label(address_of(cursor), dll.data, dll.length);
    report_text(address_of(cursor), c_function(append_label), "!");
    append_label(address_of(cursor), name.data, name.length);
    return StackName(bytes, cursor.length);
}

StackName missing_body(inout StackGraph graph, cfn<address,address,u64,u64> resize,
    StackPosition position) on cpu requires nonzero(resize) {
    // The decimal u64 section and u32 offset occupy at most 20 and 10 bytes.
    array<u8,64> bytes;
    TextCursor cursor = TextCursor(address_of(bytes[0]), 0u64);
    report_text(address_of(cursor), c_function(append_label), "unreported native body section ");
    report_amount(address_of(cursor), c_function(append_label), StackAmount(position.section, 0u64));
    report_text(address_of(cursor), c_function(append_label), "+");
    report_amount(address_of(cursor), c_function(append_label), StackAmount(u64(position.start), 0u64));
    address text = allocate_text(graph, resize, cursor.length);
    TextCursor copy = TextCursor(text, 0u64);
    append_label(address_of(copy), cursor.data, cursor.length);
    return StackName(text, copy.length);
}

CombineFrame mapped_frame(StackMap map,u64 index) on cpu {
    let slot=unsafe_address(address_bits(map.frames)+index*size_of<CombineFrame>());
    return unsafe_position<CombineFrame>(slot);
}

StackFrame report_frame(address context,u64 index,StackMap map,StackHost host) on cpu
    requires nonzero(host.frame) {
    if(map.frames==address()){return host.frame(context,index);}
    let combined=mapped_frame(map,index);
    StackFrame frame=host.frame(combined.original,index);
    frame.position=StackPosition(combined.section,u32(combined.start),u32(combined.present));
    return frame;
}

StackCall report_call(address context,u64 index,u64 ordinal,StackMap map,StackHost host) on cpu
    requires nonzero(host.call) {
    if(map.frames==address()){return host.call(context,index,ordinal);}
    let frame=mapped_frame(map,index);
    StackCall call=host.call(frame.original,index,ordinal);
    if(call.kind==StackCallKind::Reference || call.kind==StackCallKind::Tail){
        let slot=unsafe_address(address_bits(map.relocations)+
            (frame.relocation_start+call.relocation)*size_of<CombineRelocation>());
        let target=unsafe_position<CombineRelocation>(slot);
        if(target.target_kind==0u64){
            call.target=StackTarget::Section;
            call.section=target.section;
            call.start=u32(target.value);
        } else {
            call.target=StackTarget::Import;
            call.name=StackName(target.name,target.name_length);
            call.dll=StackName(target.library,target.library_length);
        }
    }
    return call;
}

void build_edges(inout StackGraph graph,address context,u64 frames,u64 symbols,StackMap map,StackHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call)
    requires nonzero(host.symbol) requires nonzero(host.resize) {
    u64 positions = 0u64;
    u64 index = 0u64;
    while (index < frames) {
        StackFrame frame=report_frame(context,index,map,host);
        address row = row_at(graph.rows, index);
        StackMetric metric = StackMetric(StackAmount(u64(frame.local) + 8u64, 0u64), 0, 0, StackBudget::NotSupplied);
        unsafe_position<StackRow>(row) = StackRow(frame, metric, 0u64, 0u64, 0u64, 0u64);
        if (frame.position.present != 0) {
            // The position key borrows the stable StackFrame prefix in this row.
            address position = at_byte(row, size_of<StackName>());
            positions = set_key(graph, host.resize, positions, position_key(position), index, true);
        }
        index += 1u64;
    }
    u64 definitions = 0u64;
    index = 0u64;
    while (index < symbols) {
        StackSymbol symbol = host.symbol(context, index);
        definitions = set_key(graph, host.resize, definitions, name_key(symbol.name), index, true);
        index += 1u64;
    }
    StackName indirect = StackName(address(), 0u64);
    index = 0u64;
    while (index < frames) {
        address row = row_at(graph.rows, index);
        StackFrame frame = unsafe_position<StackRow>(row).frame;
        u64 at = 0u64;
        while (at < frame.calls) {
            StackCall call=report_call(context,index,at,map,host);
            at += 1u64;
            if (call.kind == StackCallKind::Unreported || call.kind == StackCallKind::Indirect) {
                if (call.kind == StackCallKind::Indirect && indirect.length == 0u64) {
                    TextCursor cursor = TextCursor(allocate_text(graph, host.resize, 15u64), 0u64);
                    report_text(address_of(cursor), c_function(append_label), "indirect target");
                    indirect = StackName(cursor.data, cursor.length);
                }
                StackName reason = call.kind == StackCallKind::Unreported ? call.name : indirect;
                add_reason(graph, host.resize, row, reason);
                raise_amount(row, StackAmount(u64(frame.local) + 16u64, 0u64));
                continue;
            }

            StackPosition position = StackPosition(call.section, call.start, 1);
            if (call.target == StackTarget::Symbol) {
                u64 entry = find(graph.forest, definitions, name_key(call.name));
                if (entry == 0u64) {
                    position.present = 0;
                    StackName reason = unresolved_name(graph, host.resize, call.name);
                    add_reason(graph, host.resize, row, reason);
                    add_callee(graph, host.resize, row, call.name);
                } else {
                    StackSymbol definition = host.symbol(context, node_at(graph.forest, entry).value);
                    position = definition.position;
                }
            } else if (call.target == StackTarget::Import) {
                position.present = 0;
                StackName reason = external_name(graph, host.resize, call.dll, call.name);
                add_reason(graph, host.resize, row, reason);
                add_callee(graph, host.resize, row, StackName(at_byte(reason.data, 9u64), reason.length - 9u64));
            }
            if (position.present != 0) {
                u64 entry = find(graph.forest, positions, position_key(address_of(position)));
                if (entry != 0u64) {
                    add_edge(graph, host.resize, index, node_at(graph.forest, entry).value,
                        call.kind == StackCallKind::Tail ? 1 : 0);
                    continue;
                }
                StackName reason = missing_body(graph, host.resize, position);
                add_reason(graph, host.resize, row, reason);
            }
            u64 outgoing = call.kind == StackCallKind::Tail ? 8u64 : 16u64;
            raise_amount(row, StackAmount(u64(frame.local) + outgoing, 0u64));
        }
        index += 1u64;
    }
}

void propagate(inout StackGraph graph, cfn<address,address,u64,u64> resize, u64 frames,
    StackReport input) on cpu requires nonzero(resize) {
    u64 head = 0u64;
    u64 tail = 0u64;
    u64 index = 0u64;
    while (index < frames) {
        if (unsafe_position<StackRow>(row_at(graph.rows, index)).pending == 0u64) {
            unsafe_position<u64>(word_at(graph.ready, tail)) = index;
            tail += 1u64;
        }
        index += 1u64;
    }
    while (head < tail) {
        u64 child = unsafe_position<u64>(word_at(graph.ready, head));
        head += 1u64;
        address row = row_at(graph.rows, child);
        unsafe_position<StackRow>(row).metric.closed = 1;
        StackRow current = unsafe_position<StackRow>(row);
        u64 edge = current.parents;
        while (edge != 0u64) {
            StackParent parent = unsafe_position<StackParent>(at_byte(graph.edges.data, (edge - 1u64) * size_of<StackParent>()));
            address target = row_at(graph.rows, parent.parent);
            u64 local = u64(unsafe_position<StackRow>(target).frame.local) + (parent.tail != 0 ? 0u64 : 8u64);
            raise_amount(target, add_amount(current.metric.amount, local));
            merge_reasons(graph, resize, target, current.reasons);
            unsafe_position<StackRow>(target).pending -= 1u64;
            if (unsafe_position<StackRow>(target).pending == 0u64) {
                unsafe_position<u64>(word_at(graph.ready, tail)) = parent.parent;
                tail += 1u64;
            }
            edge = parent.next;
        }
    }
    index = 0u64;
    while (index < frames) {
        address row = row_at(graph.rows, index);
        StackRow result = unsafe_position<StackRow>(row);
        result.metric.upper = result.metric.closed != 0 && result.reasons == 0u64 ? 1 : 0;
        if (input.has_budget != 0) {
            if (u64(result.frame.local) + 8u64 > input.budget) {
                result.metric.capacity = StackBudget::LocalExceeds;
            } else if (result.metric.upper != 0) {
                result.metric.capacity = result.metric.amount.high == 0u64 && result.metric.amount.low <= input.budget
                    ? StackBudget::UpperFits : StackBudget::UpperExceeds;
            } else {
                result.metric.capacity = StackBudget::Unknown;
            }
        }
        unsafe_position<StackRow>(row).metric = result.metric;
        index += 1u64;
    }
}
void report_text<const N:u32>(address output, cfn<void,address,address,u64> append,
    read array<u8,N> text) on cpu requires nonzero(append) {
    append(output, address_of(text[0]), u64(N));
}

void report_amount(address output, cfn<void,address,address,u64> append,
    StackAmount amount) on cpu requires nonzero(append) {
    array<u8,39> digits;
    address start = address_of(digits[0]);
    u64 cursor = 39u64;
    u64 high = amount.high;
    u64 low = amount.low;
    // Divide the two-word amount by ten, carrying into each 32-bit limb of low.
    while (cursor == 39u64 || high != 0u64 || low != 0u64) {
        u64 upper = ((high % 10u64) << 32) | (low >> 32);
        u64 lower = ((upper % 10u64) << 32) | (low & 4294967295u64);
        cursor -= 1u64;
        unsafe_position<u8>(unsafe_address(address_bits(start) + cursor)) = u8(48u64 + lower % 10u64);
        low = ((upper / 10u64) << 32) | (lower / 10u64);
        high /= 10u64;
    }
    append(output, unsafe_address(address_bits(start) + cursor), 39u64 - cursor);
}

void report_metric(address output, cfn<void,address,address,u64> append,
    StackAmount amount, u32 known) on cpu requires nonzero(append) {
    if (known != 0) { report_amount(output, append, amount); }
    else { report_text(output, append, "unknown"); }
    report_text(output, append, "\t");
}

void write_labels<const N:u32>(BindingForest forest, u64 root, address output,
    cfn<void,address,address,u64> append, read array<u8,N> separator) on cpu requires nonzero(append) {
    u64 current = first(forest, root);
    while (current != 0u64) {
        BindingBytes label = node_at(forest, current).key.first;
        append(output, label.bytes, label.length);
        current = next(forest, current);
        if (current != 0u64) { report_text(output, append, separator); }
    }
}

extern "C" bool report_name_before(address left, address right, address rows) on cpu {
    u64 a = unsafe_position<u64>(left);
    u64 b = unsafe_position<u64>(right);
    StackName first = unsafe_position<StackRow>(row_at(rows, a)).frame.name;
    StackName second = unsafe_position<StackRow>(row_at(rows, b)).frame.name;
    i32 result = compare_name(NameBytes(first.data, first.length), NameBytes(second.data, second.length));
    return result < 0 || (result == 0 && a < b);
}

void release_graph(StackGraph graph, u64 frames, cfn<address,address,u64,u64> resize) on cpu
    requires nonzero(resize) {
    release(resize, graph.forest.nodes, graph.node_capacity * size_of<BindingNode>());
    release(resize, graph.edges.data, graph.edges.capacity * size_of<StackParent>());
    release(resize, graph.ready, frames * size_of<u64>());
    release(resize, graph.rows, frames * size_of<StackRow>());
    address text = graph.texts;
    while (text != address()) {
        StackText block = unsafe_position<StackText>(text);
        release(resize, text, block.bytes);
        text = block.next;
    }
}

extern "C" void report(address context,u64 frames,u64 symbols,StackReport input,
    address output,StackHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.symbol)
    requires nonzero(host.resize) requires nonzero(host.append) {
    StackGraph graph = StackGraph(allocate(host.resize, frames * size_of<StackRow>()),
        allocate(host.resize, frames * size_of<u64>()), BindingForest(address(), 0u64, 0u64, 0u64),
        0u64, StackBuffer(address(), 0u64), 0u64, address());
    build_edges(graph,context,frames,symbols,input.map,host);
    propagate(graph, host.resize, frames, input);
    report_text(output, host.append, "Blink CPU stack report: ");
    host.append(output, input.name.data, input.name.length);
    report_text(output, host.append, "\nTarget: Windows x64; unit: bytes\n");
    report_text(output, host.append, "Each row starts immediately before calling the named function. Local includes saved registers and outgoing argument space, excluding its 8-byte return address. Known path includes return addresses and stops at unreported calls; it is not a bound on the rest of execution.\n");
    report_text(output, host.append, "Upper is available only for a closed, acyclic reported call graph. A reachable cycle has no established finite bound; it does not assert infinite recursion for an actual input.\n");
    if (input.has_reserve != 0) {
        report_text(output, host.append, "PE stack reserve: ");
        report_amount(output, host.append, StackAmount(input.reserve, 0u64));
        report_text(output, host.append, "; nominal image capacity, not the remaining capacity on an arbitrary caller/thread.\n");
    }
    if (input.has_budget != 0) {
        report_text(output, host.append, "Supplied budget: ");
        report_amount(output, host.append, StackAmount(input.budget, 0u64));
        report_text(output, host.append, "; before an independent call to each named function. The caller owns this remaining-capacity declaration.\n");
    }
    if (frames == 0u64) {
        report_text(output, host.append, "No ordinary CPU function frames in this object. Compute/runtime/native library stack is not established.\n");
    }
    if (input.runtime != 0) {
        report_text(output, host.append, "Compute and resource execution belongs to its runtime/thread owner; its native/Rust stack is not established by this report.\n");
    }
    report_text(output, host.append, "\nFunction\tLocal\tKnown path\tUpper\tCapacity comparison\tUnknown / callees\n");

    u64 at = 0u64;
    while (at < frames) {
        unsafe_position<u64>(word_at(graph.ready, at)) = at;
        at += 1u64;
    }
    sort_rows<u64>(graph.ready, frames, graph.rows, c_function(report_name_before));
    at = 0u64;
    while (at < frames) {
        u64 index = unsafe_position<u64>(word_at(graph.ready, at));
        StackRow row = unsafe_position<StackRow>(row_at(graph.rows, index));
        StackFrame frame = row.frame;
        StackMetric metric = row.metric;
        host.append(output, frame.name.data, frame.name.length);
        report_text(output, host.append, "\t");
        report_metric(output, host.append, StackAmount(u64(frame.local), 0u64), 1);
        report_metric(output, host.append, metric.amount, metric.closed);
        report_metric(output, host.append, metric.amount, metric.upper);
        if (metric.capacity == StackBudget::NotSupplied) {
            report_text(output, host.append, "not supplied\t");
        } else if (metric.capacity == StackBudget::LocalExceeds) {
            report_text(output, host.append, "local alone exceeds if entered\t");
        } else if (metric.capacity == StackBudget::UpperFits) {
            report_text(output, host.append, "closed upper fits supplied budget\t");
        } else if (metric.capacity == StackBudget::UpperExceeds) {
            report_text(output, host.append, "upper exceeds; actual path not established\t");
        } else {
            report_text(output, host.append, "unknown\t");
        }

        write_labels(graph.forest, row.reasons, output, host.append, "; ");
        if (metric.closed == 0) {
            if (row.reasons != 0u64) { report_text(output, host.append, "; "); }
            report_text(output, host.append, "recursion reachable; finite bound not established");
        }
        if (row.callees != 0u64) {
            if (row.reasons != 0u64 || metric.closed == 0) { report_text(output, host.append, "; "); }
            report_text(output, host.append, "calls: ");
            write_labels(graph.forest, row.callees, output, host.append, ", ");
        }
        report_text(output, host.append, "\n");
        at += 1u64;
    }
    release_graph(graph, frames, host.resize);
}


extern "C" CombineIssue combined_report(CombineSource source,StackReport input,address output,StackHost host) on cpu
    requires nonzero(source.object) requires nonzero(source.relocation_count)
    requires nonzero(source.section) requires nonzero(source.symbol)
    requires nonzero(source.relocation) requires nonzero(source.frame)
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.symbol)
    requires nonzero(host.resize) requires nonzero(host.append) {
    let workspace=bootstrap.combine::prepare(source,address(),0u64,0);
    let issue=bootstrap.combine::combine_issue(workspace);
    if(issue.error==0u64){
        StackReport mapped=input;
        mapped.map=StackMap(workspace.frames,workspace.relocations);
        report(address(),workspace.frame_count,0u64,mapped,output,host);
    }
    bootstrap.combine::release(workspace.storage);
    return issue;
}
