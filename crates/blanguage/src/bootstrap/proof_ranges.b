module bootstrap.proof_ranges;

import bootstrap.proof_range_storage;
import bootstrap.proof_columns;
import codec.scalar_ranges;

address range_column_cell(address rows, usize component) on cpu {
    return unsafe_address(address_bits(rows) + component * size_of<ProofRangeStorage>());
}

address proof_range_column_row(address owner, usize component) on cpu {
    return range_column_cell(unsafe_position<ProofRangeColumn>(owner).rows, component);
}

extern "C" void proof_range_column_reserve(address owner, usize width) on cpu {
    proof_column_reserve(owner, width, size_of<ProofRangeStorage>());
}

address proof_range_column_tail(address owner, usize additional) on cpu {
    return proof_column_tail(owner, additional, size_of<ProofRangeStorage>());
}

void proof_range_column_commit(address owner, usize additional) on cpu {
    proof_column_commit(owner, additional);
}

extern "C" address proof_range_column_resize(address owner, usize width, bool full) on cpu {
    proof_range_column_reserve(owner, width);
    let column = unsafe_position<ProofRangeColumn>(owner);
    usize at = width;
    while (at < column.count) {
        proof_range_drop(range_column_cell(column.rows, at));
        at += 1u64;
    }
    let fill = full ? ProofRangeStorage(1u64, BitRange(0u64, 18446744073709551615u64))
        : ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    at = column.count;
    while (at < width) {
        unsafe_position<ProofRangeStorage>(range_column_cell(column.rows, at)) = fill;
        at += 1u64;
    }
    unsafe_position<ProofRangeColumn>(owner).count = width;
    return column.rows;
}

extern "C" void proof_range_column_push(address owner, address source) on cpu {
    let cell = proof_range_column_tail(owner, 1u64);
    unsafe_position<ProofRangeStorage>(cell) = unsafe_position<ProofRangeStorage>(source);
    unsafe_position<ProofRangeStorage>(source) = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    proof_range_column_commit(owner, 1u64);
}

extern "C" void proof_range_column_copy(address source, address output) on cpu {
    let column = unsafe_position<ProofRangeColumn>(source);
    let rows = proof_range_column_tail(output, column.count);
    usize at = 0u64;
    while (at < column.count) {
        proof_range_clone(range_column_cell(column.rows, at), range_column_cell(rows, at));
        at += 1u64;
    }
    proof_range_column_commit(output, column.count);
}

extern "C" void proof_range_column_repeat(address output, address source, usize width) on cpu {
    let rows = proof_range_column_tail(output, width);
    usize at = 0u64;
    while (at < width) {
        proof_range_clone(source, range_column_cell(rows, at));
        at += 1u64;
    }
    proof_range_column_commit(output, width);
}

extern "C" void proof_range_column_clear(address owner) on cpu {
    proof_range_column_resize(owner, 0u64, false);
    proof_column_release_storage(owner);
}

extern "C" ProofRangeSpan proof_range_column_span(address owner) on cpu {
    let column = unsafe_position<ProofRangeColumn>(owner);
    // An empty slice borrows the aligned column address for its zero bytes.
    return ProofRangeSpan(column.count == 0u64 ? owner : column.rows, column.count);
}
