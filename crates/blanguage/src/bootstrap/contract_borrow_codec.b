module bootstrap.contract_borrow_codec;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;

struct ContractBorrowInline { u32 tag; u32 pad; };
struct ContractAddressLocal { u32 tag; u64 base; u64 len; };
struct ContractAddressIndex { u32 tag; u64 index; };
struct ContractIdentityConstant { u32 tag; u64 bits; };

extern "C" void contract_write_address_root(address source,u64 storage_size,address output,
    cfn<void,address,address> write_storage,cfn<void,address,address> write_index,
    cfn<void,address,address> write_identity,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_storage) requires nonzero(write_index) requires nonzero(write_identity) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let p = address_bits(source) + size_of<ContractBorrowInline>();
    word(tag,output,append);
    if (tag == 0) {
        let local = unsafe_position<ContractAddressLocal>(source);
        wide(local.base,output,append);
        wide(local.len,output,append);
    } else if (tag == 1 || tag == 3) {
        wide(unsafe_position<ContractAddressIndex>(source).index,output,append);
    } else if (tag == 2 || tag == 6) {
        write_storage(unsafe_address(p),output);
        write_index(unsafe_address(p + storage_size),output);
    } else if (tag == 4) {
        write_storage(unsafe_address(p),output);
    } else {
        write_identity(unsafe_address(p),output);
    }
}

extern "C" ReadStatus contract_read_address_root(Bytes input,inout u64 position,address context,address output,
    u64 storage_size,cfn<ReadStatus,address,address> read_borrow,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_identity,cfn<void,address> drop_borrow) on cpu
    requires nonzero(read_borrow) requires nonzero(read_index) requires nonzero(read_identity) requires nonzero(drop_borrow) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 6u64) { return ReadStatus::ContractAddressRoot; }
    let p = address_bits(output) + size_of<ContractBorrowInline>();
    if (raw_tag.value == 0u64) {
        let a = fixed_value(input,position,8);
        if (a.status != ReadStatus::Success) { return a.status; }
        let b = fixed_value(input,position,8);
        if (b.status != ReadStatus::Success) { return b.status; }
        unsafe_position<ContractAddressLocal>(output) = ContractAddressLocal(0,a.value,b.value);
        return ReadStatus::Success;
    } else if (raw_tag.value == 1u64 || raw_tag.value == 3u64) {
        let a = fixed_value(input,position,8);
        if (a.status != ReadStatus::Success) { return a.status; }
        unsafe_position<ContractAddressIndex>(output) = ContractAddressIndex(u32(raw_tag.value),a.value);
        return ReadStatus::Success;
    } else if (raw_tag.value == 2u64 || raw_tag.value == 6u64) {
        let bslot = unsafe_address(p);
        let s0 = read_borrow(context,bslot);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_index(context,unsafe_address(p + storage_size));
        if (s1 != ReadStatus::Success) { drop_borrow(bslot); return s1; }
    } else if (raw_tag.value == 4u64) {
        let s0 = read_borrow(context,unsafe_address(p));
        if (s0 != ReadStatus::Success) { return s0; }
    } else {
        let s0 = read_identity(context,unsafe_address(p));
        if (s0 != ReadStatus::Success) { return s0; }
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
    return ReadStatus::Success;
}

extern "C" void contract_write_relation_op(address source,u64 payload_offset,u64 origin_size,u64 vec_size,address output,
    cfn<void,address,address> write_origin,cfn<void,address,address> write_frame,
    cfn<void,address,address> write_fields,cfn<void,address,address> write_index,
    cfn<void,address,address> write_indices,cfn<void,address,address,u64> append) on cpu
    requires nonzero(payload_offset) requires nonzero(write_origin) requires nonzero(write_frame)
    requires nonzero(write_fields) requires nonzero(write_index) requires nonzero(write_indices) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let p = address_bits(source) + payload_offset;
    word(tag,output,append);
    if (tag == 1) {
        write_origin(unsafe_address(p),output);
    } else if (tag == 2) {
        word(unsafe_position<u32>(unsafe_address(p)),output,append);
        write_frame(unsafe_address(p + size_of<ContractBorrowInline>()),output);
    } else if (tag == 3) {
        write_fields(unsafe_address(p),output);
        let index_offset = ((payload_offset + vec_size + payload_offset - 1u64) / payload_offset) * payload_offset;
        write_index(unsafe_address(address_bits(source) + index_offset),output);
    } else if (tag == 4) {
        write_fields(unsafe_address(p),output);
    } else if (tag == 7) {
        write_indices(unsafe_address(p),output);
    } else if (tag == 8) {
        write_origin(unsafe_address(p),output);
        write_frame(unsafe_address(p + origin_size),output);
    }
}

extern "C" ReadStatus contract_read_relation_op(Bytes input,inout u64 position,address context,address output,
    u64 payload_offset,u64 origin_size,u64 vec_size,u64 epoch_offset,
    cfn<ReadStatus,address,address> read_frame,cfn<ReadStatus,address,address> read_origin,
    cfn<ReadStatus,address,address> read_fields,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_indices,cfn<void,address> init_epoch,
    cfn<void,address> drop_origin,cfn<void,address> drop_fields) on cpu
    requires nonzero(payload_offset) requires nonzero(read_frame) requires nonzero(read_origin)
    requires nonzero(read_fields) requires nonzero(read_index) requires nonzero(read_indices)
    requires nonzero(init_epoch) requires nonzero(drop_origin) requires nonzero(drop_fields) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 8u64) { return ReadStatus::ContractRelationOp; }
    let base = address_bits(output);
    let p = base + payload_offset;
    if (raw_tag.value == 1u64) {
        let s = read_origin(context,unsafe_address(p));
        if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 2u64) {
        let w = fixed_value(input,position,4);
        if (w.status != ReadStatus::Success) { return w.status; }
        let s = read_frame(context,unsafe_address(p + size_of<ContractBorrowInline>()));
        if (s != ReadStatus::Success) { return s; }
        unsafe_position<u32>(unsafe_address(p)) = u32(w.value);
        init_epoch(unsafe_address(base + epoch_offset));
    } else if (raw_tag.value == 3u64) {
        let fslot = unsafe_address(p);
        let s0 = read_fields(context,fslot);
        if (s0 != ReadStatus::Success) { return s0; }
        let index_offset = ((payload_offset + vec_size + payload_offset - 1u64) / payload_offset) * payload_offset;
        let s1 = read_index(context,unsafe_address(base + index_offset));
        if (s1 != ReadStatus::Success) { drop_fields(fslot); return s1; }
    } else if (raw_tag.value == 4u64) {
        let s = read_fields(context,unsafe_address(p));
        if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 7u64) {
        let s = read_indices(context,unsafe_address(p));
        if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 8u64) {
        let oslot = unsafe_address(p);
        let s0 = read_origin(context,oslot);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_frame(context,unsafe_address(p + origin_size));
        if (s1 != ReadStatus::Success) { drop_origin(oslot); return s1; }
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
    return ReadStatus::Success;
}
extern "C" void contract_write_ownership(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    let kind = unsafe_position<u32>(source);
    u32 tag = 0;
    if (kind == 0) { tag = 2; }
    else if (kind == 2) { tag = 1; }
    word(tag,output,append);
}
extern "C" void contract_write_address_identity(address source,address output,
    cfn<void,address,address> write_ids,cfn<void,address,address> write_storage,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_ids) requires nonzero(write_storage) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let payload = unsafe_address(address_bits(source) + size_of<ContractBorrowInline>());
    byte(u8(tag),output,append);
    if (tag == 0) { wide(unsafe_position<ContractIdentityConstant>(source).bits,output,append); }
    else if (tag == 1) { write_ids(payload,output); }
    else { write_storage(payload,output); }
}

extern "C" ReadStatus contract_read_address_identity(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_ids,cfn<ReadStatus,address,address> read_borrow) on cpu
    requires nonzero(read_ids) requires nonzero(read_borrow) {
    let raw_tag = fixed_value(input,position,1);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 2u64) { return ReadStatus::ContractAddressIdentity; }
    let payload = unsafe_address(address_bits(output) + size_of<ContractBorrowInline>());
    if (raw_tag.value == 0u64) {
        let raw_bits = fixed_value(input,position,8);
        if (raw_bits.status != ReadStatus::Success) { return raw_bits.status; }
        unsafe_position<ContractIdentityConstant>(output) = ContractIdentityConstant(0,raw_bits.value);
        return ReadStatus::Success;
    } else if (raw_tag.value == 1u64) {
        let s = read_ids(context,payload);
        if (s != ReadStatus::Success) { return s; }
    } else {
        let s = read_borrow(context,payload);
        if (s != ReadStatus::Success) { return s; }
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
    return ReadStatus::Success;
}
extern "C" void contract_write_borrow_source(address source,u64 payload_offset,u64 id_size,u64 vec_size,address output,
    cfn<void,address,address> write_id,cfn<void,address,address> write_indices,
    cfn<void,address,address> write_origin,cfn<void,address,address> write_borrow,
    cfn<void,address,address> write_fields,cfn<void,address,address> write_index,
    cfn<void,address,address> write_outputs,cfn<void,address,address> write_guards,
    cfn<void,address,address> write_completions,cfn<void,address,address> write_projection,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(payload_offset) requires nonzero(write_id) requires nonzero(write_indices) requires nonzero(write_origin)
    requires nonzero(write_borrow) requires nonzero(write_fields) requires nonzero(write_index)
    requires nonzero(write_outputs) requires nonzero(write_guards) requires nonzero(write_completions)
    requires nonzero(write_projection) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let base = address_bits(source);
    let p = base + payload_offset;
    let ptr_size = size_of<address>();
    word(tag,output,append);
    if (tag == 0) {
        write_id(unsafe_address(p),output);
    } else if (tag == 1) {
        write_id(unsafe_address(p),output);
        write_indices(unsafe_address(p + id_size),output);
    } else if (tag == 5) {
        write_origin(unsafe_address(p),output);
    } else if (tag == 6) {
        write_borrow(unsafe_address(p),output);
        write_fields(unsafe_address(p + ptr_size),output);
        let index_offset = ((payload_offset + ptr_size + vec_size + payload_offset - 1u64) / payload_offset) * payload_offset;
        write_index(unsafe_address(base + index_offset),output);
    } else if (tag == 7) {
        write_borrow(unsafe_address(p),output);
        write_fields(unsafe_address(p + ptr_size),output);
    } else if (tag == 8) {
        write_origin(unsafe_address(p),output);
        word(unsafe_position<u32>(unsafe_address(p + ptr_size)),output,append);
    } else if (tag == 10) {
        write_borrow(unsafe_address(p),output);
        write_outputs(unsafe_address(p + ptr_size),output);
        write_borrow(unsafe_address(p + ptr_size + vec_size),output);
        write_guards(unsafe_address(p + ptr_size + ptr_size + vec_size),output);
        write_completions(unsafe_address(p + ptr_size + ptr_size + vec_size + vec_size),output);
    } else if (tag == 11) {
        write_borrow(unsafe_address(p),output);
        write_projection(unsafe_address(p + ptr_size),output);
    }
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
extern "C" ReadStatus contract_read_ownership(Bytes input,inout u64 position,address output) on cpu {
    let tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    u32 kind = 1;
    if (tag.value == 0u64) { kind = 1; }
    else if (tag.value == 1u64) { kind = 2; }
    else if (tag.value == 2u64) { kind = 0; }
    else { return ReadStatus::ContractOwnership; }
    unsafe_position<u32>(output) = kind;
    return ReadStatus::Success;
}
extern "C" ReadStatus contract_read_borrow_source(Bytes input,inout u64 position,address context,address relations,
    address output,u64 payload_offset,u64 id_size,u64 vec_size,inout address out_graph,inout u64 out_root,
    cfn<ReadStatus,address,address> read_id,cfn<ReadStatus,address,address> read_indices,
    cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_borrow,
    cfn<ReadStatus,address,address> read_fields,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_outputs,cfn<ReadStatus,address,address> read_guards,
    cfn<ReadStatus,address,address> read_completions,cfn<ReadStatus,address,address> read_projection,
    cfn<DecodedContractRelation,address> read_relation,
    cfn<void,address> drop_origin,cfn<void,address> drop_borrow,cfn<void,address> drop_fields,
    cfn<void,address> drop_outputs,cfn<void,address> drop_guards) on cpu
    requires nonzero(payload_offset) requires nonzero(read_id) requires nonzero(read_indices) requires nonzero(read_origin)
    requires nonzero(read_borrow) requires nonzero(read_fields) requires nonzero(read_index)
    requires nonzero(read_outputs) requires nonzero(read_guards) requires nonzero(read_completions)
    requires nonzero(read_projection) requires nonzero(read_relation)
    requires nonzero(drop_origin) requires nonzero(drop_borrow) requires nonzero(drop_fields)
    requires nonzero(drop_outputs) requires nonzero(drop_guards) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    let base = address_bits(output);
    let p = base + payload_offset;
    let ptr_size = size_of<address>();
    out_graph = address();
    if (raw_tag.value == 0u64) {
        let s = read_id(context,unsafe_address(p)); if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 1u64) {
        let s0 = read_id(context,unsafe_address(p)); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_indices(context,unsafe_address(p + id_size)); if (s1 != ReadStatus::Success) { return s1; }
    } else if (raw_tag.value == 2u64 || raw_tag.value == 3u64 || raw_tag.value == 4u64) {
    } else if (raw_tag.value == 5u64) {
        let s = read_origin(context,unsafe_address(p)); if (s != ReadStatus::Success) { return s; }
    } else if (raw_tag.value == 6u64) {
        let bslot = unsafe_address(p);
        let fslot = unsafe_address(p + ptr_size);
        let s0 = read_borrow(context,bslot); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_fields(context,fslot); if (s1 != ReadStatus::Success) { drop_borrow(bslot); return s1; }
        let index_offset = ((payload_offset + ptr_size + vec_size + payload_offset - 1u64) / payload_offset) * payload_offset;
        let s2 = read_index(context,unsafe_address(base + index_offset));
        if (s2 != ReadStatus::Success) { drop_fields(fslot); drop_borrow(bslot); return s2; }
    } else if (raw_tag.value == 7u64) {
        let bslot = unsafe_address(p);
        let s0 = read_borrow(context,bslot); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_fields(context,unsafe_address(p + ptr_size));
        if (s1 != ReadStatus::Success) { drop_borrow(bslot); return s1; }
    } else if (raw_tag.value == 8u64) {
        let oslot = unsafe_address(p);
        let s0 = read_origin(context,oslot); if (s0 != ReadStatus::Success) { return s0; }
        let w = fixed_value(input,position,4);
        if (w.status != ReadStatus::Success) { drop_origin(oslot); return w.status; }
        unsafe_position<u32>(unsafe_address(p + ptr_size)) = u32(w.value);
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
        return ReadStatus::Success;
    } else if (raw_tag.value == 10u64) {
        let cslot = unsafe_address(p);
        let oslot = unsafe_address(p + ptr_size);
        let islot = unsafe_address(p + ptr_size + vec_size);
        let gslot = unsafe_address(p + ptr_size + ptr_size + vec_size);
        let mslot = unsafe_address(p + ptr_size + ptr_size + vec_size + vec_size);
        let s0 = read_borrow(context,cslot); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_outputs(context,oslot); if (s1 != ReadStatus::Success) { drop_borrow(cslot); return s1; }
        let s2 = read_borrow(context,islot);
        if (s2 != ReadStatus::Success) { drop_outputs(oslot); drop_borrow(cslot); return s2; }
        let s3 = read_guards(context,gslot);
        if (s3 != ReadStatus::Success) { drop_borrow(islot); drop_outputs(oslot); drop_borrow(cslot); return s3; }
        let s4 = read_completions(context,mslot);
        if (s4 != ReadStatus::Success) { drop_guards(gslot); drop_borrow(islot); drop_outputs(oslot); drop_borrow(cslot); return s4; }
    } else if (raw_tag.value == 11u64) {
        let tslot = unsafe_address(p);
        let s0 = read_borrow(context,tslot); if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_projection(context,unsafe_address(p + ptr_size));
        if (s1 != ReadStatus::Success) { drop_borrow(tslot); return s1; }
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
        return ReadStatus::Success;
    } else {
        return ReadStatus::ContractBorrowSource;
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
    return ReadStatus::Success;
}
