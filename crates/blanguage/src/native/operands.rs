//! 指令直接消费分配位置；两地址写入保留右操作数，位复制不改变标量数值。
use super::*;
use allocation::Location;
use crate::builtin_types::ScalarEncoding;
use crate::ir::dataflow::{HOST, Host, Span, View};

const NO_INDEX: u8 = u8::MAX;

#[repr(u8)]
enum MoveKind { Gpr, Xmm, Memory, Immediate }

#[repr(C)]
pub(super) struct MoveLocation {
    value: u64,
    kind: MoveKind,
    base: u8,
    index: u8,
    shift: u8,
}

impl From<Location> for MoveLocation {
    fn from(location: Location) -> Self {
        let (kind, base, value) = match location {
            Location::Gpr(reg) => (MoveKind::Gpr, reg, 0),
            Location::Xmm(reg) => (MoveKind::Xmm, reg, 0),
            Location::Immediate(bits) => (MoveKind::Immediate, 0, bits),
            Location::Stack(offset) => (MoveKind::Memory, 4, u64::from(offset)),
        };
        Self { value, kind, base, index: NO_INDEX, shift: 0 }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct ScalarValueHost {
    pub(super) ir: Host,
    pub(super) context: *const std::ffi::c_void,
    pub(super) location: unsafe extern "C" fn(*const std::ffi::c_void, Reg) -> MoveLocation,
    pub(super) scalar: unsafe extern "C" fn(*const std::ffi::c_void, Reg) -> ScalarEncoding,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct TileSlots {
    tiles: Span,
    placed: Span,
}

impl TileSlots {
    pub(super) fn new(tiles: &[Tile], frame: &Frame) -> Self {
        Self { tiles: Span::slice(tiles), placed: frame.shared_words() }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct IndexedAddressHost {
    values: ScalarValueHost,
    tiles: TileSlots,
    buffer_bytes: u32,
    stride_field: u32,
    workgroup: u32,
}

impl IndexedAddressHost {
    fn new(values: ScalarValueHost, tiles: TileSlots, workgroup: u32) -> Self {
        Self { values, tiles, buffer_bytes: BUFFER_BYTES, stride_field: BUFFER_STRIDE, workgroup }
    }
}

pub(super) fn scalar_body_addresses(context: *const std::ffi::c_void, workgroup: u32, tiles: TileSlots) -> IndexedAddressHost {
    IndexedAddressHost::new(
        ScalarValueHost { ir: HOST, context, location: body_value_location, scalar: body_value_scalar },
        tiles,
        workgroup,
    )
}

pub(super) unsafe extern "C" fn scalar_body_local(context: *const std::ffi::c_void, local: usize) -> MoveLocation {
    let allocation = unsafe { &(*context.cast::<Emitter<'_>>()).allocation };
    allocation.location(PrivateSlot::Local(local)).into()
}

pub(super) unsafe extern "C" fn body_value_location(context: *const std::ffi::c_void, reg: Reg) -> MoveLocation {
    let allocation = unsafe { &(*context.cast::<Emitter<'_>>()).allocation };
    allocation.location(PrivateSlot::Register(reg)).into()
}

pub(super) unsafe extern "C" fn body_value_scalar(context: *const std::ffi::c_void, reg: Reg) -> ScalarEncoding {
    let registers = unsafe { (*context.cast::<Emitter<'_>>()).registers };
    registers[reg].into()
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::scalar_math_outgoing"]
    pub(super) fn scalar_math_outgoing(operation: u32) -> u64;
}

impl Emitter<'_> {
    pub(super) fn location(&self, r: Reg) -> Location {
        self.allocation.location(PrivateSlot::Register(r))
    }
}
