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
struct NativeOperationRange { start: usize, end: usize, nested: u32 }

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
struct ParallelMachineRange {
    values: [u64; 9],
    kind: u32,
    collective: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct TileBodyHost {
    reads: Span,
    private_slots: Span,
    stack_end: u32,
    observe: unsafe extern "C" fn(Slot, usize, usize, ParallelMachineRange),
}

unsafe extern "C" fn observe_parallel(slot: Slot, start: usize, end: usize, row: ParallelMachineRange) {
    use crate::{ir::TileOp, native::{ParallelRangePart as Part, TileCollectivePart as Collective}};
    const SCALARS: [Scalar; 11] = [
        Scalar::F32, Scalar::U32, Scalar::I32, Scalar::Bool, Scalar::U64, Scalar::I64,
        Scalar::F64, Scalar::U8, Scalar::I8, Scalar::U16, Scalar::I16,
    ];
    const OPERATIONS: [TileOp; 12] = [
        TileOp::ReduceSum, TileOp::ScanExclusiveSum, TileOp::ReduceMin, TileOp::ReduceMax,
        TileOp::ScanExclusiveMin, TileOp::ScanExclusiveMax, TileOp::ReduceBitAnd, TileOp::ReduceBitOr,
        TileOp::ReduceBitXor, TileOp::ScanExclusiveBitAnd, TileOp::ScanExclusiveBitOr, TileOp::ScanExclusiveBitXor,
    ];
    let [a, b, c, d, e, f, g, h, i] = row.values;
    let part = match row.kind {
        0 => Part::Enter { frame_bytes: a as u32 },
        1 => Part::ScalarBounds,
        2 => Part::ScalarSelection { binding: a as usize, offset: b as u32 },
        3 => Part::ScalarAdvance,
        4 => Part::ScalarBackEdge,
        5 => Part::Exit { frame_bytes: a as u32 },
        6 => Part::PacketBounds,
        7 => Part::PacketCollect { binding: a as usize, offset: b as u32 },
        8 => Part::PacketAdvance,
        9 => Part::PacketBackEdge,
        10 => Part::PacketTail,
        11 => Part::TileInputBoundary { width: a as u32 },
        12 => Part::TileInputCopy { binding: a as usize, source_offset: b as u32,
            storage_offset: c as u32, unit_bytes: d as u32 },
        13 => Part::TileBase { storage_offset: a as u32 },
        14 => Part::TilePhaseEnter { phase: a as usize },
        15 => Part::TilePhaseAdvance { phase: a as usize },
        16 => Part::TilePrivatePointer { phase: a as usize, restore: b != 0 },
        17 => Part::TilePrivate { phase: a as usize, restore: b != 0, local: c != 0,
            slot: d as usize, storage_offset: e as u32, scalar: SCALARS[f as usize] },
        18 => Part::TilePublishPointer { tile: a as usize },
        19 => Part::TilePublishLoad { tile: a as usize, word: b as u32, value: c as usize, scalar: SCALARS[d as usize] },
        20 => Part::TilePublishShift { tile: a as usize, word: b as u32, value: c as usize,
            scalar: SCALARS[d as usize], part: e as u32 },
        21 => Part::TilePublishStore { tile: a as usize, word: b as u32, value: c as usize,
            scalar: SCALARS[d as usize], part: e as u32, storage_offset: f as u32, unit_bytes: g as u32 },
        22 => {
            let part = match row.collective {
                0 => Collective::Setup { input_offset: f as u32, output_offset: g as u32,
                    length_offset: h as u32, plane_stride: i as u32 },
                1 => Collective::Identity { bits: f },
                2 => Collective::ScanOutput,
                3 => Collective::Accumulate { input_high_delta: f as u32, loop_start: g as usize },
                4 => Collective::Fill { length_offset: f as u32, loop_start: g as usize },
                _ => unreachable!(),
            };
            Part::TileCollective { tile: a as usize, word: b as u32, result: c as usize,
                scalar: SCALARS[d as usize], operation: OPERATIONS[e as usize], part }
        }
        _ => unreachable!(),
    };
    unsafe { emitter(slot) }.parallel_abi_range(start..end, part);
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct ScalarHost {
    position: unsafe extern "C" fn(Slot) -> usize,
    publish: unsafe extern "C" fn(Slot, *const Inst, NativeOperationRange),
    addresses: operands::IndexedAddressHost,
    reserve: unsafe extern "C" fn(Slot, usize) -> NativeCodeBuffer,
    commit: unsafe extern "C" fn(Slot, usize),
    literals: *mut LiteralUses,
    relocation: unsafe extern "C" fn(Slot, usize, NativeRelocationTarget),
    call_site: unsafe extern "C" fn(Slot, usize, u32),
    tile: TileBodyHost,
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

unsafe extern "C" fn scalar_position(slot: Slot) -> usize {
    unsafe { &*slot.cast::<Emitter<'_>>() }.code.len()
}

unsafe extern "C" fn publish_scalar(slot: Slot, inst: *const Inst, range: NativeOperationRange) {
    let origin = OperationOrigin::from_instruction(unsafe { &*inst });
    unsafe { emitter(slot) }.operation_ranges.push(crate::native::OperationRange {
        start: range.start, end: range.end, includes_nested_operations: range.nested != 0, origin,
    });
}

impl ScalarHost {
    pub(super) unsafe fn new(slot: Slot) -> Self {
        let emitter = slot.cast::<Emitter<'_>>();
        let e = unsafe { &*emitter };
        let tiles = operands::TileSlots::new(e.tiles, &e.frame);
        Self {
            position: scalar_position,
            publish: publish_scalar,
            addresses: operands::scalar_body_addresses(e.allocation.positions, e.registers, e.workgroup, tiles),
            reserve: reserve_scalar,
            commit: commit_scalar,
            literals: unsafe { std::ptr::addr_of_mut!((*emitter).literals) },
            relocation: scalar_relocation,
            call_site: scalar_call_site,
            tile: TileBodyHost { reads: e.tile_reads, private_slots: e.frame.private_slots(),
                stack_end: e.frame.storage.end as u32, observe: observe_parallel },
            abi_scalar_offset: std::mem::offset_of!((Scalar, u32), 0) as u32,
            abi_field_offset: std::mem::offset_of!((Scalar, u32), 1) as u32,
            textures: Span::slice(e.textures),
            buffer_count: e.buffer_count,
        }
    }
}
