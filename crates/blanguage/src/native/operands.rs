//! 指令直接消费分配位置；两地址写入保留右操作数，位复制不改变标量数值。
use super::*;
use allocation::ColorPositions;
use crate::ir::dataflow::{HOST, Host, Span, View};

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct ScalarValueHost {
    pub(super) ir: Host,
    pub(super) context: *const std::ffi::c_void,
    pub(super) positions: ColorPositions,
    pub(super) registers: *const Scalar,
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

pub(super) fn scalar_body_addresses(
    context: *const std::ffi::c_void, positions: ColorPositions, registers: &[Scalar], workgroup: u32, tiles: TileSlots,
) -> IndexedAddressHost {
    IndexedAddressHost::new(
        ScalarValueHost { ir: HOST, context, positions, registers: registers.as_ptr() },
        tiles,
        workgroup,
    )
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::scalar_math_outgoing"]
    pub(super) fn scalar_math_outgoing(operation: u32) -> u64;
}

