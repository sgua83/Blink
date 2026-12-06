module bootstrap.proof_columns;

import bootstrap.ordered_tree;
import bootstrap.proof_facts;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" void RtlMoveMemory(address output, address input, u64 bytes) on cpu from "KERNEL32.dll";

address proof_column_position(address rows, usize component, usize stride) on cpu {
    return unsafe_address(address_bits(rows) + component * stride);
}

extern "C" void proof_column_reserve(address owner, usize width, usize stride) on cpu requires nonzero(stride) {
    let column = unsafe_position<ProofColumn>(owner);
    if (width <= column.capacity) { return; }
    let limit = 9223372036854775807u64 / stride;
    if (width > limit) { abort(); return; }
    let doubled = column.capacity + min(column.capacity, limit - column.capacity);
    let capacity = max(width, max(4u64, doubled));
    let bytes = capacity * stride;
    let heap = GetProcessHeap();
    let rows = column.rows == address() ? HeapAlloc(heap, 0, bytes) : HeapReAlloc(heap, 0, column.rows, bytes);
    if (rows == address()) { abort(); return; }
    unsafe_position<ProofColumn>(owner) = ProofColumn(rows, column.count, capacity);
}

extern "C" address proof_column_tail(address owner, usize additional, usize stride) on cpu requires nonzero(stride) {
    let count = unsafe_position<ProofColumn>(owner).count;
    let width = count + additional;
    if (width < count) { abort(); return address(); }
    proof_column_reserve(owner, width, stride);
    return proof_column_position(unsafe_position<ProofColumn>(owner).rows, count, stride);
}

// The producer initializes each reserved row before publishing it to the consumer.
extern "C" void proof_column_commit(address owner, usize additional) on cpu {
    unsafe_position<ProofColumn>(owner).count += additional;
}

void proof_column_release_storage(address owner) on cpu {
    let rows = unsafe_position<ProofColumn>(owner).rows;
    if (rows != address()) { HeapFree(GetProcessHeap(), 0, rows); }
    unsafe_position<ProofColumn>(owner) = ProofColumn(address(), 0u64, 0u64);
}

ProofRecordColumns proof_record_columns(address proof) on cpu {
    return ProofRecordColumns(
        address_of(unsafe_position<ProofRecord>(proof).origins),
        address_of(unsafe_position<ProofRecord>(proof).conditions),
        address_of(unsafe_position<ProofRecord>(proof).ranges),
        address_of(unsafe_position<ProofRecord>(proof).nonzero),
        address_of(unsafe_position<ProofRecord>(proof).domains),
        address_of(unsafe_position<ProofRecord>(proof).views),
        address_of(unsafe_position<ProofRecord>(proof).addresses));
}

void initialize_proof_record(address proof) on cpu {
    let tree = OrderedTree(address(), 0u64, 0u64, 0u64);
    let column = ProofColumn(address(), 0u64, 0u64);
    unsafe_position<ProofRecord>(proof) = ProofRecord(tree, tree, column, column, column, column, column);
}

address proof_column_domain(address rows, usize component) on cpu {
    return proof_column_position(rows, component, size_of<OrderedTree>());
}

extern "C" address proof_column_resize(address owner, ProofColumnKind kind, usize width) on cpu {
    let stride = kind == ProofColumnKind::Domains ? size_of<OrderedTree>() : size_of<u8>();
    proof_column_reserve(owner, width, stride);
    let column = unsafe_position<ProofColumn>(owner);
    if (kind == ProofColumnKind::Domains) {
        usize at = width;
        while (at < column.count) {
            fact_tree_clear(proof_column_domain(column.rows, at));
            at += 1u64;
        }
        at = column.count;
        while (at < width) {
            unsafe_position<OrderedTree>(proof_column_domain(column.rows, at)) = OrderedTree(address(), 0u64, 0u64, 0u64);
            at += 1u64;
        }
    } else {
        usize at = column.count;
        while (at < width) {
            unsafe_position<u8>(proof_column_position(column.rows, at, stride)) = u8(0);
            at += 1u64;
        }
    }
    unsafe_position<ProofColumn>(owner).count = width;
    return column.rows;
}

extern "C" void proof_column_push(address owner, address source, usize stride) on cpu requires nonzero(stride) {
    let cell = proof_column_tail(owner, 1u64, stride);
    RtlMoveMemory(cell, source, stride);
    proof_column_commit(owner, 1u64);
}

void copy_proof_column_cell(ProofColumnKind kind, address source, address target) on cpu {
    if (kind == ProofColumnKind::Domains) {
        unsafe_position<OrderedTree>(target) = OrderedTree(address(), 0u64, 0u64, 0u64);
        domain_tree_copy(source, target);
    } else {
        unsafe_position<u8>(target) = unsafe_position<u8>(source);
    }
}

extern "C" void proof_column_copy(address source, address output, ProofColumnKind kind) on cpu {
    let column = unsafe_position<ProofColumn>(source);
    let stride = kind == ProofColumnKind::Domains ? size_of<OrderedTree>() : size_of<u8>();
    let rows = proof_column_tail(output, column.count, stride);
    usize at = 0u64;
    while (at < column.count) {
        copy_proof_column_cell(kind, proof_column_position(column.rows, at, stride), proof_column_position(rows, at, stride));
        at += 1u64;
    }
    proof_column_commit(output, column.count);
}

extern "C" void proof_column_repeat(address output, ProofColumnKind kind, address source, usize width) on cpu {
    let stride = kind == ProofColumnKind::Domains ? size_of<OrderedTree>() : size_of<u8>();
    let rows = proof_column_tail(output, width, stride);
    usize at = 0u64;
    while (at < width) {
        copy_proof_column_cell(kind, source, proof_column_position(rows, at, stride));
        at += 1u64;
    }
    proof_column_commit(output, width);
}

extern "C" void proof_column_clear(address owner, ProofColumnKind kind) on cpu {
    proof_column_resize(owner, kind, 0u64);
    proof_column_release_storage(owner);
}

extern "C" void proof_owned_column_resize(address owner, usize width, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.empty) requires nonzero(rows.drop) {
    proof_column_reserve(owner, width, rows.stride);
    let column = unsafe_position<ProofColumn>(owner);
    usize at = width;
    while (at < column.count) {
        rows.drop(proof_column_position(column.rows, at, rows.stride));
        at += 1u64;
    }
    at = column.count;
    while (at < width) {
        rows.empty(proof_column_position(column.rows, at, rows.stride));
        at += 1u64;
    }
    unsafe_position<ProofColumn>(owner).count = width;
}

extern "C" void proof_owned_column_copy(address source, address output, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.copy) {
    let column = unsafe_position<ProofColumn>(source);
    let target = proof_column_tail(output, column.count, rows.stride);
    usize at = 0u64;
    while (at < column.count) {
        rows.copy(proof_column_position(column.rows, at, rows.stride), proof_column_position(target, at, rows.stride));
        at += 1u64;
    }
    proof_column_commit(output, column.count);
}

void proof_owned_column_copy_row(address owner, usize component, address output, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.copy) requires nonzero(rows.empty) {
    let column = unsafe_position<ProofColumn>(owner);
    if (component < column.count) {
        rows.copy(proof_column_position(column.rows, component, rows.stride), output);
    } else {
        rows.empty(output);
    }
}

void proof_owned_column_reset_row(address owner, usize component, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.empty) requires nonzero(rows.drop) {
    let column = unsafe_position<ProofColumn>(owner);
    if (component < column.count) {
        let row = proof_column_position(column.rows, component, rows.stride);
        rows.drop(row);
        rows.empty(row);
    }
}

void proof_owned_column_replace_row(address owner, usize component, address output, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.copy) requires nonzero(rows.empty) requires nonzero(rows.drop) {
    rows.drop(output);
    proof_owned_column_copy_row(owner, component, output, rows);
}

void proof_owned_column_move_row(address owner, usize component, address output, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.empty) requires nonzero(rows.drop) {
    let column = unsafe_position<ProofColumn>(owner);
    rows.drop(output);
    if (component < column.count) {
        let original = proof_column_position(column.rows, component, rows.stride);
        RtlMoveMemory(output, original, rows.stride);
        rows.empty(original);
    } else {
        rows.empty(output);
    }
}

extern "C" void proof_owned_column_repeat(address output, address source, usize width, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.copy) {
    let target = proof_column_tail(output, width, rows.stride);
    usize at = 0u64;
    while (at < width) {
        rows.copy(source, proof_column_position(target, at, rows.stride));
        at += 1u64;
    }
    proof_column_commit(output, width);
}

extern "C" void proof_owned_column_clear(address owner, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.empty) requires nonzero(rows.drop) {
    proof_owned_column_resize(owner, 0u64, rows);
    proof_column_release_storage(owner);
}
