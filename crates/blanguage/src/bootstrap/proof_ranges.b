module bootstrap.proof_ranges;

import bootstrap.scalar_fold;
import codec.scalar_ranges;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

address range_column_cell(address rows, usize component) on cpu {
    return unsafe_address(address_bits(rows) + component * size_of<ProofRangeStorage>());
}

address proof_range_column_row(address owner, usize component) on cpu {
    return range_column_cell(unsafe_position<ProofRangeColumn>(owner).rows, component);
}

extern "C" void proof_range_column_reserve(address owner, usize width) on cpu {
    ProofRangeColumn column = unsafe_position<ProofRangeColumn>(owner);
    if (width <= column.capacity) { return; }
    let stride = size_of<ProofRangeStorage>();
    let limit = 9223372036854775807u64 / stride;
    if (width > limit) { abort(); return; }
    let doubled = column.capacity + min(column.capacity, limit - column.capacity);
    let capacity = max(width, max(4u64, doubled));
    let bytes = capacity * stride;
    let heap = GetProcessHeap();
    let rows = column.rows == address() ? HeapAlloc(heap, 0, bytes) : HeapReAlloc(heap, 0, column.rows, bytes);
    if (rows == address()) { abort(); return; }
    unsafe_position<ProofRangeColumn>(owner) = ProofRangeColumn(rows, column.count, capacity);
}

address proof_range_column_tail(address owner, usize additional) on cpu {
    let count = unsafe_position<ProofRangeColumn>(owner).count;
    let width = count + additional;
    if (width < count) { abort(); return address(); }
    proof_range_column_reserve(owner, width);
    return proof_range_column_row(owner, count);
}

// The producer writes every reserved cell before publishing the initialized length.
void proof_range_column_commit(address owner, usize additional) on cpu {
    unsafe_position<ProofRangeColumn>(owner).count += additional;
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
    let rows = proof_range_column_resize(owner, 0u64, false);
    if (rows != address()) { HeapFree(GetProcessHeap(), 0, rows); }
    unsafe_position<ProofRangeColumn>(owner) = ProofRangeColumn(address(), 0u64, 0u64);
}
