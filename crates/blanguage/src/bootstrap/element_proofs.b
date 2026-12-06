module bootstrap.element_proofs;

address prefix_field_row(PrefixFieldTree fields, OrderedTree tree, usize position) on cpu {
    return unsafe_address(address_bits(tree.records) + (position - 1u64) * fields.stride + size_of<OrderedNode>());
}

address prefix_field_value(PrefixFieldTree tree, address row) on cpu {
    return row == address() ? address() : unsafe_address(address_bits(row) + tree.value);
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

extern "C" void RtlMoveMemory(address output, address input, u64 bytes) on cpu from "KERNEL32.dll";

extern "C" void write_element_proofs(PrefixFieldTree fields, address output,
    cfn<void,address,address> write_proof, cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_proof) requires nonzero(append) {
    let tree = unsafe_position<OrderedTree>(fields.owner);
    wide(tree.count, output, append);
    FactCursor cursor = ordered_tree_cursor(fields.owner, fields.stride);
    address row = ordered_tree_step(fields.owner, fields.stride, address_of(cursor), 0);
    while (row != address()) {
        wide(unsafe_position<u64>(row), output, append);
        write_proof(prefix_field_value(fields, row), output);
        row = ordered_tree_step(fields.owner, fields.stride, address_of(cursor), 0);
    }
}

extern "C" ReadStatus read_element_proofs(PrefixFieldTree fields, Bytes input, address position,
    address context, address scratch, u64 proof_size, cfn<ReadStatus,address,address> read_proof,
    cfn<void,address> drop_proof) on cpu
    requires nonzero(fields.stride) requires nonzero(read_proof) requires nonzero(drop_proof) {
    let count = fixed_value(input, unsafe_position<u64>(position), 8);
    if (count.status != ReadStatus::Success) { return count.status; }
    u64 index = 0u64;
    while (index < count.value) {
        let binding = fixed_value(input, unsafe_position<u64>(position), 8);
        if (binding.status != ReadStatus::Success) { return binding.status; }
        let status = read_proof(context, scratch);
        if (status != ReadStatus::Success) { return status; }

        let slot = element_proof_slot(fields, binding.value, 1);
        let proof = prefix_field_value(fields, slot.row);
        if (slot.inserted == 0) { drop_proof(proof); }
        RtlMoveMemory(proof, scratch, proof_size);
        index += 1u64;
    }
    return ReadStatus::Success;
}
