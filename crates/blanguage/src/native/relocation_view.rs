use super::{NativeSymbol, Relocation};
use std::ffi::c_void;

#[repr(C)]
pub(super) struct BorrowedBytes {
    data: *const c_void,
    length: usize,
}

impl BorrowedBytes {
    pub(super) fn new<T>(items: &[T]) -> Self {
        Self { data: items.as_ptr().cast(), length: items.len() }
    }
}

#[repr(u32)]
enum RelocationKind {
    Print,
    External,
    Function,
}

#[repr(C)]
pub(super) struct RelocationRow {
    first: BorrowedBytes,
    second: BorrowedBytes,
    offset: usize,
    kind: RelocationKind,
    scalar: u32,
}

pub(super) unsafe extern "C" fn relocation(rows: *const Relocation, index: usize) -> RelocationRow {
    let row = unsafe { &*rows.add(index) };
    let (kind, scalar, first, second) = match &row.target {
        NativeSymbol::Print(scalar) => (RelocationKind::Print, *scalar as u32, "", ""),
        NativeSymbol::External(name) => (RelocationKind::External, 0, name.library.as_str(), name.symbol.as_str()),
        NativeSymbol::Function(name) => (RelocationKind::Function, 0, name.as_str(), ""),
    };
    RelocationRow {
        first: BorrowedBytes::new(first.as_bytes()),
        second: BorrowedBytes::new(second.as_bytes()),
        offset: row.offset,
        kind,
        scalar,
    }
}
