module bootstrap.contract_borrow_codec;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

extern "C" void contract_write_address_root(address output,u32 tag,u64 first_u64,u64 second_u64,address first_payload,address second_payload,
    cfn<void,address,address> write_first,cfn<void,address,address> write_second,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    word(tag,output,append);
    if (tag == 0) {
        wide(first_u64,output,append);
        wide(second_u64,output,append);
    } else if (tag == 1 || tag == 3) {
        wide(first_u64,output,append);
    } else {
        if (write_first != cfn<void,address,address>()) { write_first(first_payload,output); }
        if (write_second != cfn<void,address,address>()) { write_second(second_payload,output); }
    }
}

extern "C" ReadStatus contract_read_address_root(Bytes input,inout u64 position,address context,inout u32 tag,inout u64 first_u64,inout u64 second_u64,
    address borrow,address index,address identity,
    cfn<ReadStatus,address,address> read_borrow,cfn<ReadStatus,address,address> read_index,cfn<ReadStatus,address,address> read_identity) on cpu
    requires nonzero(read_borrow) requires nonzero(read_index) requires nonzero(read_identity) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 6u64) { return ReadStatus::ContractAddressRoot; }
    if (raw_tag.value == 0u64) {
        let a = fixed_value(input,position,8);
        if (a.status != ReadStatus::Success) { return a.status; }
        let b = fixed_value(input,position,8);
        if (b.status != ReadStatus::Success) { return b.status; }
        first_u64 = a.value;
        second_u64 = b.value;
    } else if (raw_tag.value == 1u64 || raw_tag.value == 3u64) {
        let a = fixed_value(input,position,8);
        if (a.status != ReadStatus::Success) { return a.status; }
        first_u64 = a.value;
    } else if (raw_tag.value == 2u64 || raw_tag.value == 6u64) {
        let s0 = read_borrow(context,borrow);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_index(context,index);
        if (s1 != ReadStatus::Success) { return s1; }
    } else if (raw_tag.value == 4u64) {
        let s0 = read_borrow(context,borrow);
        if (s0 != ReadStatus::Success) { return s0; }
    } else {
        let s0 = read_identity(context,identity);
        if (s0 != ReadStatus::Success) { return s0; }
    }
    tag = u32(raw_tag.value);
    return ReadStatus::Success;
}

extern "C" void contract_write_relation_op(address output,u32 tag,u32 word_value,u32 has_frame,u64 frame_value,address first_payload,address second_payload,
    cfn<void,address,address> write_first,cfn<void,address,address> write_second,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    word(tag,output,append);
    if (tag == 2) {
        word(word_value,output,append);
        byte(has_frame != 0 ? u8(1) : u8(0),output,append);
        if (has_frame != 0) { wide(frame_value,output,append); }
        return;
    }
    if (write_first != cfn<void,address,address>()) { write_first(first_payload,output); }
    if (tag == 8) {
        byte(has_frame != 0 ? u8(1) : u8(0),output,append);
        if (has_frame != 0) { wide(frame_value,output,append); }
    } else if (write_second != cfn<void,address,address>()) {
        write_second(second_payload,output);
    }
}

extern "C" ReadStatus contract_read_relation_op(Bytes input,inout u64 position,address context,inout u32 tag,inout u32 word_value,inout u32 has_frame,inout u64 frame_value,
    address origin,address fields,address index,address indices,
    cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_fields,
    cfn<ReadStatus,address,address> read_index,cfn<ReadStatus,address,address> read_indices) on cpu
    requires nonzero(read_origin) requires nonzero(read_fields) requires nonzero(read_index) requires nonzero(read_indices) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 8u64) { return ReadStatus::ContractRelationOp; }
    has_frame = 0;
    frame_value = 0u64;
    if (raw_tag.value == 1u64) {
        let s = read_origin(context,origin);
        if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 2u64) {
        let w = fixed_value(input,position,4);
        if (w.status != ReadStatus::Success) { return w.status; }
        word_value = u32(w.value);
        let present = read_boolean(input,position);
        if (present.status != ReadStatus::Success) { return present.status; }
        if (present.value != 0u64) {
            let f = fixed_value(input,position,8);
            if (f.status != ReadStatus::Success) { return f.status; }
            has_frame = 1;
            frame_value = f.value;
        }
    } else if (raw_tag.value == 3u64) {
        let s0 = read_fields(context,fields);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_index(context,index);
        if (s1 != ReadStatus::Success) { return s1; }
    } else if (raw_tag.value == 4u64) {
        let s = read_fields(context,fields);
        if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 7u64) {
        let s = read_indices(context,indices);
        if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 8u64) {
        let s = read_origin(context,origin);
        if (s != ReadStatus::Success) { return s; }
        let present = read_boolean(input,position);
        if (present.status != ReadStatus::Success) { return present.status; }
        if (present.value != 0u64) {
            let f = fixed_value(input,position,8);
            if (f.status != ReadStatus::Success) { return f.status; }
            has_frame = 1;
            frame_value = f.value;
        }
    }
    tag = u32(raw_tag.value);
    return ReadStatus::Success;
}
extern "C" void contract_write_relation_edge(address output,ContractRelationEdgeFields fields,ContractRelationEdgeWriter host) on cpu requires nonzero(host.from) requires nonzero(host.op) requires nonzero(host.when){host.from(fields.from,output);host.op(fields.op,output);host.when(fields.when,output);}
extern "C" ReadStatus contract_read_relation_edge(address context,ContractRelationEdgeFields fields,ContractRelationEdgeReader host) on cpu requires nonzero(host.from) requires nonzero(host.op) requires nonzero(host.when){ReadStatus s0=host.from(context,fields.from);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.op(context,fields.op);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.when(context,fields.when);if(s2!=ReadStatus::Success){return s2;}return ReadStatus::Success;}
extern "C" void contract_write_relation_node(address output,ContractRelationNodeFields fields,ContractRelationNodeWriter host) on cpu requires nonzero(host.seeds) requires nonzero(host.edges){host.seeds(fields.seeds,output);host.edges(fields.edges,output);}
extern "C" ReadStatus contract_read_relation_node(address context,ContractRelationNodeFields fields,ContractRelationNodeReader host) on cpu requires nonzero(host.seeds) requires nonzero(host.edges){ReadStatus s0=host.seeds(context,fields.seeds);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.edges(context,fields.edges);if(s1!=ReadStatus::Success){return s1;}return ReadStatus::Success;}
extern "C" void contract_write_relation_write(address output,ContractRelationWriteFields fields,ContractRelationWriteWriter host) on cpu requires nonzero(host.target) requires nonzero(host.fields) requires nonzero(host.when){host.target(fields.target,output);host.fields(fields.fields,output);host.when(fields.when,output);}
extern "C" ReadStatus contract_read_relation_write(address context,ContractRelationWriteFields fields,ContractRelationWriteReader host) on cpu requires nonzero(host.target) requires nonzero(host.fields) requires nonzero(host.when){ReadStatus s0=host.target(context,fields.target);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.fields(context,fields.fields);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.when(context,fields.when);if(s2!=ReadStatus::Success){return s2;}return ReadStatus::Success;}
extern "C" void contract_write_relation_frame(address output,ContractRelationFrameFields fields,ContractRelationFrameWriter host) on cpu requires nonzero(host.parent) requires nonzero(host.writes){host.parent(fields.parent,output);host.writes(fields.writes,output);}
extern "C" ReadStatus contract_read_relation_frame(address context,ContractRelationFrameFields fields,ContractRelationFrameReader host) on cpu requires nonzero(host.parent) requires nonzero(host.writes){ReadStatus s0=host.parent(context,fields.parent);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.writes(context,fields.writes);if(s1!=ReadStatus::Success){return s1;}return ReadStatus::Success;}
extern "C" void contract_write_relation_graph(address output,ContractRelationGraphFields fields,ContractRelationGraphWriter host) on cpu requires nonzero(host.nodes) requires nonzero(host.variables) requires nonzero(host.frames){host.nodes(fields.nodes,output);host.variables(fields.variables,output);host.frames(fields.frames,output);}
extern "C" ReadStatus contract_read_relation_graph(address context,ContractRelationGraphFields fields,ContractRelationGraphReader host) on cpu requires nonzero(host.nodes) requires nonzero(host.variables) requires nonzero(host.frames){ReadStatus s0=host.nodes(context,fields.nodes);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.variables(context,fields.variables);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.frames(context,fields.frames);if(s2!=ReadStatus::Success){return s2;}return ReadStatus::Success;}
extern "C" void contract_write_ownership(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let kind = unsafe_position<u32>(source);
    u32 tag = 0;
    if (kind == u32(ContractOwnershipKind::Moved)) { tag = 2; }
    else if (kind == u32(ContractOwnershipKind::Borrowed)) { tag = 1; }
    word(tag,output,append);
}
extern "C" void contract_write_address_identity(address output,u32 tag,u64 bits,address payload,
    cfn<void,address,address> write_payload,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    byte(u8(tag),output,append);
    if (tag == 0) { wide(bits,output,append); }
    else if (write_payload != cfn<void,address,address>()) { write_payload(payload,output); }
}

extern "C" ReadStatus contract_read_address_identity(Bytes input,inout u64 position,address context,
    inout u32 tag,inout u64 bits,address ids,address borrow,
    cfn<ReadStatus,address,address> read_ids,cfn<ReadStatus,address,address> read_borrow) on cpu
    requires nonzero(read_ids) requires nonzero(read_borrow) {
    let raw_tag = fixed_value(input,position,1);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 2u64) { return ReadStatus::ContractAddressIdentity; }
    if (raw_tag.value == 0u64) {
        let raw_bits = fixed_value(input,position,8);
        if (raw_bits.status != ReadStatus::Success) { return raw_bits.status; }
        bits = raw_bits.value;
    } else if (raw_tag.value == 1u64) {
        let s = read_ids(context,ids);
        if (s != ReadStatus::Success) { return s; }
    } else {
        let s = read_borrow(context,borrow);
        if (s != ReadStatus::Success) { return s; }
    }
    tag = u32(raw_tag.value);
    return ReadStatus::Success;
}
extern "C" void contract_write_address_origin(address output,ContractAddressOriginFields fields,ContractAddressOriginWriter host) on cpu requires nonzero(host.root) requires nonzero(host.layout) requires nonzero(host.base) requires nonzero(host.words) requires nonzero(host.writable) requires nonzero(host.initialized){host.root(fields.root,output);host.layout(fields.layout,output);host.base(fields.base,output);host.words(fields.words,output);host.writable(fields.writable,output);host.initialized(fields.initialized,output);}
extern "C" ReadStatus contract_read_address_origin(address context,ContractAddressOriginFields fields,ContractAddressOriginReader host) on cpu requires nonzero(host.root) requires nonzero(host.layout) requires nonzero(host.base) requires nonzero(host.words) requires nonzero(host.writable) requires nonzero(host.initialized){ReadStatus s0=host.root(context,fields.root);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.layout(context,fields.layout);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.base(context,fields.base);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.words(context,fields.words);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.writable(context,fields.writable);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.initialized(context,fields.initialized);if(s5!=ReadStatus::Success){return s5;}return ReadStatus::Success;}
extern "C" void contract_write_borrow_source(address output,u32 tag,u32 word_value,
    address p0,address p1,address p2,address p3,address p4,
    cfn<void,address,address> w0,cfn<void,address,address> w1,cfn<void,address,address> w2,
    cfn<void,address,address> w3,cfn<void,address,address> w4,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    word(tag,output,append);
    if (w0 != cfn<void,address,address>()) { w0(p0,output); }
    if (tag == 8) {
        word(word_value,output,append);
        return;
    }
    if (w1 != cfn<void,address,address>()) { w1(p1,output); }
    if (w2 != cfn<void,address,address>()) { w2(p2,output); }
    if (w3 != cfn<void,address,address>()) { w3(p3,output); }
    if (w4 != cfn<void,address,address>()) { w4(p4,output); }
}
struct ContractRelationEntry { address graph; u64 reference; };
struct ContractRelationRow { OrderedNode links; ContractRelationEntry relation; };
extern "C" void contract_write_borrow_source_relation(address output,address relations,address graph,u64 root,
    cfn<i32,address,address> compare,cfn<void,address,address> write,
    cfn<void,address> release,cfn<void,address,address,u64> append) on cpu
    requires nonzero(compare) requires nonzero(write) requires nonzero(release) requires nonzero(append) {
    let stride = size_of<ContractRelationRow>();
    let found = ordered_tree_seek(relations,stride,graph,compare);
    if (found.entry != address()) {
        word(root == 0u64 ? 12 : 14,output,append);
        wide(unsafe_position<ContractRelationEntry>(found.entry).reference,output,append);
        if (root != 0u64) { wide(root,output,append); }
        release(graph);
        return;
    }

    // Nested definitions take their numbers before the graph that owns them.
    word(root == 0u64 ? 9 : 13,output,append);
    write(graph,output);
    if (root != 0u64) { wide(root,output,append); }
    let reference = unsafe_position<OrderedTree>(relations).count;
    let placement = ordered_tree_seek(relations,stride,graph,compare);
    if (placement.entry != address()) {
        let previous = unsafe_position<ContractRelationEntry>(placement.entry);
        unsafe_position<ContractRelationEntry>(placement.entry) = ContractRelationEntry(previous.graph,reference);
        release(graph);
    } else {
        let row = ordered_tree_insert_slot(relations,stride,placement.parent,placement.order);
        unsafe_position<ContractRelationEntry>(row) = ContractRelationEntry(graph,reference);
    }
}
void save_decoded_relation(address relations,address graph) on cpu {
    let row = ordered_tree_prepare(relations,size_of<address>());
    unsafe_position<address>(row) = graph;
    unsafe_position<OrderedTree>(relations).count += 1u64;
}
extern "C" void contract_clear_relations(address relations,u32 indexed,cfn<void,address> release) on cpu
    requires nonzero(release) {
    let tree = unsafe_position<OrderedTree>(relations);
    let stride = indexed != 0 ? size_of<ContractRelationRow>() : size_of<address>();
    u64 index = 0u64;
    while (index < tree.count) {
        let row = ordered_tree_row(tree.records,stride,index+1u64);
        let graph = indexed != 0 ? unsafe_position<ContractRelationRow>(row).relation.graph
            : unsafe_position<address>(row);
        release(graph);
        index += 1u64;
    }
    fact_tree_clear(relations);
}
extern "C" ReadStatus contract_read_ownership(Bytes input,inout u64 position,inout ContractOwnershipKind kind) on cpu {
    let tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value == 0u64) { kind = ContractOwnershipKind::Owned; }
    else if (tag.value == 1u64) { kind = ContractOwnershipKind::Borrowed; }
    else if (tag.value == 2u64) { kind = ContractOwnershipKind::Moved; }
    else { return ReadStatus::ContractOwnership; }
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_borrow_source(Bytes input,inout u64 position,address context,address relations,
    inout u32 tag,inout u32 word_value,inout address out_graph,inout u64 out_root,
    address id,address indices,address origin,address first_borrow,address second_borrow,
    address fields,address index,address outputs,address guards,address completions,address projection,
    cfn<ReadStatus,address,address> read_id,cfn<ReadStatus,address,address> read_indices,
    cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_borrow,
    cfn<ReadStatus,address,address> read_fields,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_outputs,cfn<ReadStatus,address,address> read_guards,
    cfn<ReadStatus,address,address> read_completions,cfn<ReadStatus,address,address> read_projection,
    cfn<DecodedContractRelation,address> read_relation) on cpu
    requires nonzero(read_id) requires nonzero(read_indices) requires nonzero(read_origin)
    requires nonzero(read_borrow) requires nonzero(read_fields) requires nonzero(read_index)
    requires nonzero(read_outputs) requires nonzero(read_guards) requires nonzero(read_completions)
    requires nonzero(read_projection) requires nonzero(read_relation) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value == 0u64) {
        let s = read_id(context,id); if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 1u64) {
        let s0 = read_id(context,id); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_indices(context,indices); if (s1 != ReadStatus::Success) { return s1; }
    } else if (raw_tag.value == 2u64 || raw_tag.value == 3u64 || raw_tag.value == 4u64) {
    } else if (raw_tag.value == 5u64) {
        let s = read_origin(context,origin); if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 6u64) {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_fields(context,fields); if (s1 != ReadStatus::Success) { return s1; }
        let s2 = read_index(context,index); if (s2 != ReadStatus::Success) { return s2; }
    } else if (raw_tag.value == 7u64) {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_fields(context,fields); if (s1 != ReadStatus::Success) { return s1; }
    } else if (raw_tag.value == 8u64) {
        let s0 = read_origin(context,origin); if (s0 != ReadStatus::Success) { return s0; }
        let w = fixed_value(input,position,4); if (w.status != ReadStatus::Success) { return w.status; }
        word_value = u32(w.value);
    } else if (raw_tag.value == 9u64 || raw_tag.value == 13u64) {
        let definition = read_relation(context);
        if (definition.status != ReadStatus::Success) { return definition.status; }
        save_decoded_relation(relations,definition.graph);
        u64 root = 0u64;
        if (raw_tag.value == 13u64) {
            let decoded_root = fixed_value(input,position,8);
            if (decoded_root.status != ReadStatus::Success) { return decoded_root.status; }
            root = decoded_root.value;
        }
        out_graph = definition.graph;
        out_root = root;
        tag = 9;
        return ReadStatus::Success;
    } else if (raw_tag.value == 10u64) {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_outputs(context,outputs); if (s1 != ReadStatus::Success) { return s1; }
        let s2 = read_borrow(context,second_borrow); if (s2 != ReadStatus::Success) { return s2; }
        let s3 = read_guards(context,guards); if (s3 != ReadStatus::Success) { return s3; }
        let s4 = read_completions(context,completions); if (s4 != ReadStatus::Success) { return s4; }
    } else if (raw_tag.value == 11u64) {
        let s0 = read_borrow(context,first_borrow); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_projection(context,projection); if (s1 != ReadStatus::Success) { return s1; }
    } else if (raw_tag.value == 12u64 || raw_tag.value == 14u64) {
        let reference = fixed_value(input,position,8);
        if (reference.status != ReadStatus::Success) { return reference.status; }
        let tree = unsafe_position<OrderedTree>(relations);
        if (reference.value >= tree.count) { return ReadStatus::ContractBorrowSource; }
        u64 root = 0u64;
        if (raw_tag.value == 14u64) {
            let decoded_root = fixed_value(input,position,8);
            if (decoded_root.status != ReadStatus::Success) { return decoded_root.status; }
            root = decoded_root.value;
        }
        let row = ordered_tree_row(tree.records,size_of<address>(),reference.value+1u64);
        out_graph = unsafe_position<address>(row);
        out_root = root;
        tag = 9;
        return ReadStatus::Success;
    } else {
        return ReadStatus::ContractBorrowSource;
    }
    tag = u32(raw_tag.value);
    return ReadStatus::Success;
}
