//! Synchronous access to the original x64 emitter and its machine observations.
use super::*;
use super::external::{abi_component, AbiComponent, NativeReference};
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

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct ScalarHost {
    mark: unsafe extern "C" fn(Slot) -> ScalarCursor,
    publish: unsafe extern "C" fn(Slot, *const Inst, ScalarCursor),
    addresses: operands::IndexedAddressHost,
    local: unsafe extern "C" fn(*const c_void, usize) -> MoveLocation,
    reserve: unsafe extern "C" fn(Slot, usize) -> NativeCodeBuffer,
    commit: unsafe extern "C" fn(Slot, usize),
    literal: unsafe extern "C" fn(Slot, usize, Bits, u32),
    reference: unsafe extern "C" fn(Slot, NativeReference),
    tile: tile::BodyHost,
    call_component: AbiComponent,
    texture_offset: unsafe extern "C" fn(*const c_void, usize) -> u64,
}

unsafe extern "C" fn reserve_scalar(slot: Slot, count: usize) -> NativeCodeBuffer {
    unsafe { emitter(slot) }.reserve_native_code(count)
}

unsafe extern "C" fn commit_scalar(slot: Slot, end: usize) {
    unsafe { emitter(slot).commit_native_code(end) };
}

unsafe extern "C" fn scalar_literal(slot: Slot, at: usize, bits: Bits, wide: u32) {
    unsafe { emitter(slot) }.record_literal_at(at, (bits, wide != 0));
}

unsafe extern "C" fn scalar_reference(slot: Slot, reference: NativeReference) {
    unsafe { emitter(slot) }.record_reference(reference);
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
        let e = unsafe { &*slot.cast::<Emitter<'_>>() };
        let tiles = operands::TileSlots::new(e.tiles, &e.frame);
        Self {
            mark: mark_scalar,
            publish: publish_scalar,
            addresses: operands::scalar_body_addresses(slot, e.workgroup, tiles),
            local: operands::scalar_body_local,
            reserve: reserve_scalar,
            commit: commit_scalar,
            literal: scalar_literal,
            reference: scalar_reference,
            tile: tile::BodyHost::new(e),
            call_component: abi_component,
            texture_offset: texture::descriptor_offset,
        }
    }
}
