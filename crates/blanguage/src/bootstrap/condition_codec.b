module bootstrap.condition_codec;
import blink.windows.native_rows;
import bootstrap.contract_codec;
import bootstrap.condition_index;
import bootstrap.clause_storage;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

struct RootReferences { address no; address yes; };

address clause_cell(address records, u64 at) on cpu {
    return unsafe_address(address_bits(records) + at * size_of<address>());
}

RootReferences condition_roots(ConditionView source, u64 at) on cpu {
    if (source.slots == 0) {
        return RootReferences(clause_cell(source.records, 0u64), clause_cell(source.records, 1u64));
    }
    address payload = unsafe_position<address>(clause_cell(source.records, at));
    if (payload == address()) { return RootReferences(address(), address()); }
    let condition = clause_source(address_of(payload));
    return RootReferences(condition.left, condition.right);
}

struct RootFeed { ConditionView source; u64 at; address following; };

extern "C" address next_condition_root(address context) on cpu {
    let feed = unsafe_position<RootFeed>(context);
    if (feed.following != address()) {
        unsafe_position<RootFeed>(context).following = address();
        return feed.following;
    }
    u64 at = feed.at;
    while (at < feed.source.width) {
        let roots = condition_roots(feed.source, at);
        at += 1u64;
        if (roots.no != address()) {
            unsafe_position<RootFeed>(context).at = at;
            unsafe_position<RootFeed>(context).following = roots.yes;
            return roots.no;
        }
    }
    return address();
}

void write_wire_facts(address facts, address output, cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let count = unsafe_position<OrderedTree>(facts).count;
    wide(count, output, append);
    FactCursor cursor = fact_tree_cursor(facts);
    u64 at = 0u64;
    while (at < count) {
        let key = fact_tree_next(facts, address_of(cursor), 0);
        numeric_write_fact(key, output, append);
        at += 1u64;
    }
}

void write_condition_node(address graph, u64 index, address output, cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let node = condition_node_at(graph, index);
    word(u32(node.kind), output, append);
    if (node.kind == NodeKind::Facts) {
        write_wire_facts(node.facts, output, append);
    } else if (node.kind == NodeKind::Both || node.kind == NodeKind::Either) {
        wide(node.first, output, append);
        wide(node.second, output, append);
    }
}

extern "C" void encode_conditions(ConditionView source, address output, cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    u64 width = source.width;
    while (width != 0u64 && condition_roots(source, width - 1u64).no == address()) { width -= 1u64; }
    byte(width == 0u64 ? u8(0) : u8(1), output, append);
    if (width == 0u64) { return; }

    RootFeed feed = RootFeed(ConditionView(source.records, width, source.slots), 0u64, address());
    TraversalStack stack = TraversalStack(address(), 0u64, 0u64);
    CanonicalGraph graph = CanonicalGraph(OrderedTree(address(), 0u64, 0u64, 0u64), IdentityTable(address(), 0u64, 0u64));
    clause_postorder_start(stack, address_of(feed), c_function(next_condition_root));
    let index = address_of(graph);
    condition_node_ids(address_of(stack), index, 0);
    traversal_stack_drop(stack);

    byte(u8(3), output, append);
    let count = graph.nodes.count;
    wide(count, output, append);
    u64 at = 0u64;
    while (at < count) {
        write_condition_node(index, at, output, append);
        at += 1u64;
    }
    wide(width, output, append);
    at = 0u64;
    while (at < width) {
        let roots = condition_roots(source, at);
        byte(roots.no == address() ? u8(0) : u8(1), output, append);
        if (roots.no != address()) {
            wide(condition_node_index(index, address_bits(unsafe_position<address>(roots.no))), output, append);
            wide(condition_node_index(index, address_bits(unsafe_position<address>(roots.yes))), output, append);
        }
        at += 1u64;
    }
    condition_graph_drop(index);
}

const u64 PROOF_CONDITION_TRUE = 18446744073709551614u64;
const u64 PROOF_CONDITION_INLINE = 18446744073709551613u64;
const u64 PROOF_CONDITION_FALSE = 18446744073709551612u64;

// A standalone condition encodes trivial true/false in one sentinel word, and non-trivial
// conditions without the five trailing empty proof columns. Legacy zero-prefixed records remain readable.
extern "C" void write_proof_condition(address cases, address output, cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let no = clause_source(clause_cell(cases, 0u64));
    let yes = clause_source(clause_cell(cases, 1u64));
    if (no.kind == 0 && yes.kind == 1 && yes.empty != 0) {
        wide(PROOF_CONDITION_TRUE, output, append);
        return;
    }
    if (no.kind == 1 && no.empty != 0 && yes.kind == 0) {
        wide(PROOF_CONDITION_FALSE, output, append);
        return;
    }
    wide(PROOF_CONDITION_INLINE, output, append);
    encode_conditions(ConditionView(cases, 1u64, 0), output, append);
}

struct WireNode { ReadStatus status; u32 invalid_reference; address payload; };

WireNode read_wire_facts(Bytes input, inout u64 position) on cpu {
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return WireNode(count.status, 0, address()); }
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    let output = address_of(facts);
    u64 at = 0u64;
    while (at < count.value) {
        let key = fact_tree_prepare_key(output);
        let status = numeric_read_fact(input, position, key);
        if (status != ReadStatus::Success) {
            fact_tree_clear(output);
            return WireNode(status, 0, address());
        }
        fact_tree_insert(output, key);
        at += 1u64;
    }
    return WireNode(ReadStatus::Success, 0, checked_clause_facts(output));
}

WireNode read_wire_pair(Bytes input, inout u64 position, address nodes, StoredClauseKind kind, u32 resolve) on cpu {
    let left = fixed_value(input, position, 8);
    if (left.status != ReadStatus::Success) { return WireNode(left.status, 0, address()); }
    let right = fixed_value(input, position, 8);
    if (right.status != ReadStatus::Success) { return WireNode(right.status, 0, address()); }
    let table = unsafe_position<OrderedTree>(nodes);
    if (left.value >= table.count || right.value >= table.count) {
        return WireNode(ReadStatus::Success, 1, address());
    }
    if (resolve == 0) { return WireNode(ReadStatus::Success, 0, address()); }
    let no = unsafe_position<address>(clause_cell(table.records, left.value));
    let yes = unsafe_position<address>(clause_cell(table.records, right.value));
    clause_retain(no);
    clause_retain(yes);
    return WireNode(ReadStatus::Success, 0, clause_pair(kind, 0, no, yes));
}

WireNode read_wire_node(Bytes input, inout u64 position, address nodes, u32 resolve) on cpu {
    let tag = fixed_value(input, position, 4);
    if (tag.status != ReadStatus::Success) { return WireNode(tag.status, 0, address()); }
    if (tag.value == 0u64) { return WireNode(ReadStatus::Success, 0, clause_impossible()); }
    if (tag.value == 1u64) { return read_wire_facts(input, position); }
    if (tag.value == 2u64) { return read_wire_pair(input, position, nodes, StoredClauseKind::Both, resolve); }
    if (tag.value == 3u64) { return read_wire_pair(input, position, nodes, StoredClauseKind::Either, resolve); }
    return WireNode(ReadStatus::ConditionNode, 0, address());
}

ConditionRead decode_nodes(Bytes input, inout u64 position, address nodes, u64 count) on cpu {
    u32 invalid = 0;
    u64 at = 0u64;
    while (at < count) {
        let node = read_wire_node(input, position, nodes, u32(invalid == 0));
        if (node.status != ReadStatus::Success) { return ConditionRead(node.status, 0); }
        invalid = invalid | node.invalid_reference;
        condition_slots_push(nodes, node.payload);
        at += 1u64;
    }
    return ConditionRead(ReadStatus::Success, invalid);
}

WireNode read_wire_root(Bytes input, inout u64 position, address nodes, u32 resolve) on cpu {
    let active = read_boolean(input, position);
    if (active.status != ReadStatus::Success || active.value == 0u64) {
        return WireNode(active.status, 0, address());
    }
    return read_wire_pair(input, position, nodes, StoredClauseKind::Condition, resolve);
}

ConditionRead decode_roots(Bytes input, inout u64 position, address nodes, address output) on cpu {
    let width = fixed_value(input, position, 8);
    if (width.status != ReadStatus::Success) { return ConditionRead(width.status, 0); }
    u32 invalid = 0;
    u64 at = 0u64;
    while (at < width.value) {
        let root = read_wire_root(input, position, nodes, u32(invalid == 0));
        if (root.status != ReadStatus::Success) { return ConditionRead(root.status, 0); }
        invalid = invalid | root.invalid_reference;
        condition_slots_push(output, root.payload);
        at += 1u64;
    }
    return ConditionRead(ReadStatus::Success, invalid);
}

extern "C" ConditionRead decode_conditions(Bytes input, inout u64 position, address output) on cpu {
    let active = read_boolean(input, position);
    if (active.status != ReadStatus::Success || active.value == 0u64) { return ConditionRead(active.status, 0); }
    let version = fixed_value(input, position, 1);
    if (version.status != ReadStatus::Success) { return ConditionRead(version.status, 0); }
    if (version.value != 3u64) { return ConditionRead(ReadStatus::ConditionVersion, 0); }
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return ConditionRead(count.status, 0); }
    OrderedTree nodes = OrderedTree(address(), 0u64, 0u64, 0u64);
    let owner = address_of(nodes);
    ConditionRead result = decode_nodes(input, position, owner, count.value);
    if (result.wire == ReadStatus::Success && result.invalid_reference == 0) {
        result = decode_roots(input, position, owner, output);
    }
    condition_slots_clear(owner);
    return result;
}

// A standalone condition carries one pair of clause roots in the proof wire layout.
ReadStatus read_empty_proof_columns(Bytes input, inout u64 position, u64 count) on cpu {
    u64 index = 0u64;
    while (index < count) {
        let column = fixed_value(input, position, 8);
        if (column.status != ReadStatus::Success) { return column.status; }
        if (column.value != 0u64) { return ReadStatus::Condition; }
        index += 1u64;
    }
    return ReadStatus::Success;
}

extern "C" ConditionRead read_proof_condition(Bytes input, inout u64 position, address output) on cpu {
    let header = fixed_value(input, position, 8);
    if (header.status != ReadStatus::Success) { return ConditionRead(header.status, 0); }
    if (header.value == PROOF_CONDITION_TRUE || header.value == PROOF_CONDITION_FALSE) {
        OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
        let impossible = clause_impossible();
        let unconditional = checked_clause_facts(address_of(empty));
        if (header.value == PROOF_CONDITION_TRUE) {
            unsafe_position<array<address,2>>(output) = array<address,2>(impossible, unconditional);
        } else {
            unsafe_position<array<address,2>>(output) = array<address,2>(unconditional, impossible);
        }
        return ConditionRead(ReadStatus::Success, 0);
    }
    let legacy = header.value == 0u64;
    if (!legacy && header.value != PROOF_CONDITION_INLINE) {
        return ConditionRead(ReadStatus::Condition, 0);
    }

    OrderedTree slots = OrderedTree(address(), 0u64, 0u64, 0u64);
    let owner = address_of(slots);
    ConditionRead result = decode_conditions(input, position, owner);
    if (result.wire == ReadStatus::Success && result.invalid_reference == 0) {
        if (legacy) {
            result.wire = read_empty_proof_columns(input, position, 5u64);
        }
        if (result.wire == ReadStatus::Success) {
            address payload = address();
            if (slots.count == 1u64) {
                payload = unsafe_position<address>(clause_cell(slots.records, 0u64));
            }
            if (payload == address()) {
                result.wire = ReadStatus::Condition;
            } else {
                let source = clause_source(address_of(payload));
                let no = unsafe_position<address>(source.left);
                let yes = unsafe_position<address>(source.right);
                clause_retain(no);
                clause_retain(yes);
                unsafe_position<array<address,2>>(output) = array<address,2>(no, yes);
            }
        }
    }
    condition_slots_clear(owner);
    return result;
}

extern "C" void encode_borrow_sources(address tree,u64 stride,u64 path,address output,
    cfn<void,address,address> write_source,cfn<void,address,address,u64> append) on cpu
    requires nonzero(stride) requires nonzero(write_source) requires nonzero(append) {
    let count=unsafe_position<OrderedTree>(tree).count;
    wide(count,output,append);
    if(count==0u64){return;}
    let absent=clause_impossible();
    address unconditional=address();
    FactCursor cursor=ordered_tree_cursor(tree,stride);
    u64 index=0u64;
    while(index<count){
        let source=ordered_tree_step(tree,stride,address_of(cursor),0);
        write_source(source,output);
        address positive=unsafe_position<address>(unsafe_address(address_bits(source)+path));
        if(unsafe_position<u32>(source)==3){
            if(unconditional==address()){
                OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
                unconditional=clause_facts(address_of(empty));
            }
            positive=unconditional;
        }
        // An imported borrow observes its source's positive path. The other
        // slot keeps the ordinary condition field readable by existing tools.
        let roots=array<address,2>(absent,positive);
        write_proof_condition(address_of(roots),output,append);
        index+=1u64;
    }
    if(unconditional!=address()){clause_release(unconditional);}
    clause_release(absent);
}

extern "C" ReadStatus decode_borrow_sources(Bytes input,inout u64 position,address context,
    address output,usize stride,usize condition_offset,usize key_size,address scratch,
    inout u32 invalid_reference,cfn<ReadStatus,address,address> read_source,
    cfn<i32,address,address> compare,cfn<void,address> drop_source) on cpu
    requires nonzero(stride) requires nonzero(key_size)
    requires nonzero(read_source) requires nonzero(compare) requires nonzero(drop_source) {
    let count=fixed_value(input,position,8);
    if(count.status!=ReadStatus::Success){return count.status;}
    u64 index=0u64;
    while(index<count.value){
        let status=read_source(context,scratch);
        if(status!=ReadStatus::Success){return status;}
        array<address,2> cases=array<address,2>(address(),address());
        let path=read_proof_condition(input,position,address_of(cases));
        if(path.invalid_reference!=0){
            drop_source(scratch);
            invalid_reference=1;
            return ReadStatus::RustError;
        }
        if(path.wire!=ReadStatus::Success){
            drop_source(scratch);
            return path.wire;
        }
        clause_release(cases[0]);
        let place=ordered_tree_seek(output,stride,scratch,compare);
        if(place.entry!=address()){
            drop_source(scratch);
            address cond_slot=unsafe_address(address_bits(place.entry)+condition_offset);
            clause_release(unsafe_position<address>(cond_slot));
            unsafe_position<address>(cond_slot)=cases[1];
        }else{
            let slot=ordered_tree_insert_slot(output,stride,place.parent,place.order);
            copy_bytes(slot,scratch,u64(key_size));
            unsafe_position<address>(unsafe_address(address_bits(slot)+condition_offset))=cases[1];
        }
        index+=1u64;
    }
    return ReadStatus::Success;
}
