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
