module bootstrap.element_proofs;
import bootstrap.clause_storage;
import bootstrap.proof_origins;
import bootstrap.proof_ranges;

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

extern "C" i32 compare_prefix_word(address key,address row) on cpu {
    let a = unsafe_position<u32>(key);
    let b = unsafe_position<u32>(row);
    return a < b ? i32(-1) : a > b ? i32(1) : i32(0);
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

void clear_proof_numeric(ProofRecordColumns fields) on cpu {
    origin_rows_clear(fields.origins);
    condition_slots_clear(fields.conditions);
    proof_range_column_clear(fields.ranges);
    proof_column_clear(fields.nonzero,ProofColumnKind::Nonzero);
    proof_column_clear(fields.domains,ProofColumnKind::Domains);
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
