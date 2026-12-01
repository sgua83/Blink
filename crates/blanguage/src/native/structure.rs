//! Synchronous access to the original x64 emitter and its machine observations.
use super::*;
use std::ffi::c_void;

type Slot = *mut c_void;

unsafe fn emitter<'a, 'b>(slot: Slot) -> &'a mut Emitter<'b> {
    unsafe { &mut *slot.cast() }
}

#[repr(u32)]
#[allow(dead_code)]
pub(super) enum ScalarBodyStatus { Done, Unlowered, Subgroup, RayQuery }

impl ScalarBodyStatus {
    pub(super) fn result(self) -> Result<(), &'static str> {
        match self {
            Self::Done => Ok(()),
            Self::Unlowered => Err("原生操作尚未降低到CPU执行IR"),
            Self::Subgroup => Err("CPU 后端不能执行 GPU subgroup 协作"),
            Self::RayQuery => Err("CPU 后端不能执行硬件光线查询"),
        }
    }
}

#[repr(C)]
pub(super) struct ScalarCursor { start: usize, ranges: usize }

#[repr(u32)]
#[allow(dead_code)]
enum NativeRelocationKind { External, Defined, Print }

#[repr(C)]
struct NativeRelocationTarget {
    first: Span,
    second: Span,
    kind: NativeRelocationKind,
    scalar: Scalar,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct ScalarHost {
    mark: unsafe extern "C" fn(Slot) -> ScalarCursor,
    publish: unsafe extern "C" fn(Slot, *const Inst, ScalarCursor),
    addresses: operands::IndexedAddressHost,
    reserve: unsafe extern "C" fn(Slot, usize) -> NativeCodeBuffer,
    commit: unsafe extern "C" fn(Slot, usize),
    literals: *mut LiteralUses,
    relocation: unsafe extern "C" fn(Slot, usize, NativeRelocationTarget),
    call_site: unsafe extern "C" fn(Slot, usize, u32),
    tile: tile::BodyHost,
    abi_scalar_offset: u32,
    abi_field_offset: u32,
    textures: Span,
    buffer_count: usize,
}

unsafe extern "C" fn reserve_scalar(slot: Slot, count: usize) -> NativeCodeBuffer {
    unsafe { emitter(slot) }.reserve_native_code(count)
}

unsafe extern "C" fn commit_scalar(slot: Slot, end: usize) {
    unsafe { emitter(slot).commit_native_code(end) };
}

fn native_name(name: Span) -> String {
    // The caller lends UTF-8 bytes until this publication finishes.
    unsafe { std::str::from_utf8_unchecked(name.as_slice::<u8>()) }.to_owned()
}

unsafe extern "C" fn scalar_relocation(slot: Slot, offset: usize, target: NativeRelocationTarget) {
    let target = match target.kind {
        NativeRelocationKind::External => NativeSymbol::External(crate::ast::ExternalName {
            library: native_name(target.first), symbol: native_name(target.second),
        }),
        NativeRelocationKind::Defined => NativeSymbol::Function(native_name(target.first)),
        NativeRelocationKind::Print => NativeSymbol::Print(target.scalar),
    };
    unsafe { emitter(slot) }.relocations.push(Relocation { offset, target });
}

unsafe extern "C" fn scalar_call_site(slot: Slot, offset: usize, direct: u32) {
    unsafe { emitter(slot) }.calls.push((direct != 0).then_some(offset));
}

unsafe extern "C" fn mark_scalar(slot: Slot) -> ScalarCursor {
    let e = unsafe { emitter(slot) };
    ScalarCursor { start: e.code.len(), ranges: e.operation_ranges.len() }
}

unsafe extern "C" fn publish_scalar(slot: Slot, inst: *const Inst, cursor: ScalarCursor) {
    unsafe { emitter(slot) }.operation_range(unsafe { &*inst }, cursor.start, cursor.ranges);
}

impl ScalarHost {
    pub(super) unsafe fn new(slot: Slot) -> Self {
        let emitter = slot.cast::<Emitter<'_>>();
        let e = unsafe { &*emitter };
        let tiles = operands::TileSlots::new(e.tiles, &e.frame);
        Self {
            mark: mark_scalar,
            publish: publish_scalar,
            addresses: operands::scalar_body_addresses(e.allocation.positions, e.registers, e.workgroup, tiles),
            reserve: reserve_scalar,
            commit: commit_scalar,
            literals: unsafe { std::ptr::addr_of_mut!((*emitter).literals) },
            relocation: scalar_relocation,
            call_site: scalar_call_site,
            tile: tile::BodyHost::new(e),
            abi_scalar_offset: std::mem::offset_of!((Scalar, u32), 0) as u32,
            abi_field_offset: std::mem::offset_of!((Scalar, u32), 1) as u32,
            textures: Span::slice(e.textures),
            buffer_count: e.buffer_count,
        }
    }
}
