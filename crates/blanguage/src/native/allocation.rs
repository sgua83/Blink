//! 按结构化 IR 活跃性着色；调用跨越值使用 ABI 保留寄存器，溢出槽按干涉复用。
use super::*;
use crate::ir::dataflow::{Span, TileLayout};
use std::{collections::{BTreeMap, btree_map}, ffi::c_void, ptr};

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(super) struct ColorLayout {
    end: u64,
    gpr: u32,
    xmm: u32,
}

#[repr(C)]
pub(super) struct Allocation {
    pub(super) positions: ColorPositions,
    layout: ColorLayout,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct ColorPositions {
    rows: Span,
    registers: usize,
}
pub(super) struct PacketAllocation {
    pub(super) positions: ColorPositions,
    layout: ColorLayout,
}
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(super) struct SavedLayout {
    gpr_base: u64,
    xmm_base: u64,
    gpr: u32,
    xmm: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct FrameSaveLayout {
    saved: SavedLayout,
    count: usize,
    pub(super) end: u64,
}

#[repr(C)]
struct TileFrameSource {
    phases: usize,
    registers: usize,
    slots: usize,
    context: *const c_void,
    live: unsafe extern "C" fn(*const c_void, usize) -> Span,
    scalar: unsafe extern "C" fn(*const c_void, PrivateSlot) -> Scalar,
}

#[repr(C)]
struct TileFrameLayout { end: u64, private_slots: Span }

struct TileFacts<'a, 'code> {
    registers: &'a [Scalar],
    locals: &'a BTreeMap<usize, Ty>,
    phases: &'a [TilePhase<'code>],
}

unsafe extern "C" fn tile_frame_live(context: *const c_void, phase: usize) -> Span {
    let facts = unsafe { &*context.cast::<TileFacts<'_, '_>>() };
    Span::slice(&facts.phases[phase].live_in)
}

unsafe extern "C" fn tile_frame_scalar(context: *const c_void, key: PrivateSlot) -> Scalar {
    let facts = unsafe { &*context.cast::<TileFacts<'_, '_>>() };
    *key.scalar(facts.registers, facts.locals)
}

unsafe extern "C" {
    #[link_name = "bootstrap.frame_layout::frame_save_layout"]
    fn frame_save_layout(scalar: ColorLayout, packet: ColorLayout) -> FrameSaveLayout;
    #[link_name = "bootstrap.frame_layout::tile_frame"]
    fn tile_frame(data_end: u64, width: u64, shared: Span, source: TileFrameSource) -> TileFrameLayout;
    #[link_name = "bootstrap.frame_layout::drop_tile_private"]
    fn drop_tile_private(placed: Span);
}

pub(super) struct Frame {
    pub(super) storage: FrameSaveLayout,
    tile_shared: TileLayout,
    tile_private: Span,
}
pub(super) struct Graph {
    pub(super) state: *mut c_void,
    pub(super) needs_r15: bool,
}
#[repr(C)]
struct GraphHost {
    ir: crate::ir::dataflow::Host,
    next_local: unsafe extern "C" fn(*mut c_void) -> Span,
}

#[repr(C)]
struct GraphRequest {
    code: Span,
    registers: Span,
    local_slots: usize,
    locals: *mut c_void,
    live: *mut PrivateSlots,
    empty: *const PrivateSlots,
}

#[repr(C)]
struct GraphBuilt {
    state: *mut c_void,
    uses_r15: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.coloring::graph_create"]
    fn graph_create(request: &GraphRequest, host: GraphHost) -> GraphBuilt;
    #[link_name = "bootstrap.coloring::graph_phase_interference"]
    fn graph_phase_interference(graph: *mut c_void, live: Span);
    #[link_name = "bootstrap.native_entries::prepare_function_graph"]
    fn prepare_function_graph(request: &GraphRequest, inputs: Span, outputs: Span, host: GraphHost) -> GraphBuilt;
}

unsafe extern "C" fn next_graph_local(context: *mut c_void) -> Span {
    let types = unsafe { &mut *context.cast::<btree_map::Values<'_, usize, Ty>>() };
    types.next().map_or(Span::EMPTY, |ty| Span::field(&ty.components, |component| &component.0))
}

impl Graph {
    pub(super) fn for_function(
        code: &[Inst], scalars: &[Scalar], locals: &BTreeMap<usize, Ty>, inputs: &[Reg], outputs: &[Reg],
    ) -> Self {
        Self::build(code, scalars, locals, PrivateSlots::default(), Some((inputs, outputs)))
    }

    pub(super) fn with_live(
        code: &[Inst],
        scalars: &[Scalar],
        locals: &BTreeMap<usize, Ty>,
        live: PrivateSlots,
    ) -> Self {
        Self::build(code, scalars, locals, live, None)
    }

    fn build(
        code: &[Inst], scalars: &[Scalar], locals: &BTreeMap<usize, Ty>, mut live: PrivateSlots,
        function: Option<(&[Reg], &[Reg])>,
    ) -> Self {
        let mut types = locals.values();
        let empty = PrivateSlots::default();
        let request = GraphRequest {
            code: Span::slice(code), registers: Span::slice(scalars),
            local_slots: locals.last_key_value().map_or(0, |(&end, _)| end),
            locals: ptr::from_mut(&mut types).cast(), live: &mut live, empty: &empty,
        };
        let host = GraphHost { ir: crate::ir::dataflow::HOST, next_local: next_graph_local };
        let built = unsafe {
            match function {
                Some((inputs, outputs)) => prepare_function_graph(&request, Span::slice(inputs), Span::slice(outputs), host),
                None => graph_create(&request, host),
            }
        };
        Self { state: built.state, needs_r15: built.uses_r15 != 0 }
    }

    pub(super) fn tile_interference(&mut self, phases: &[TilePhase<'_>]) {
        // 前一阶段的出站保存槽属于后一阶段的入口活跃集合。
        for phase in phases {
            unsafe { graph_phase_interference(self.state, Span::slice(&phase.live_in)); }
        }
    }
}

impl Drop for Graph {
    fn drop(&mut self) {
        unsafe { graph_release(self.state); }
    }
}

#[repr(C)]
struct LocalLayout {
    offsets: Span,
    size: u32,
    alignment: u32,
}

unsafe extern "C" fn local_layout(locals: *const c_void, end: usize) -> LocalLayout {
    let declarations = unsafe { &*locals.cast::<BTreeMap<usize, Ty>>() };
    let ty = &declarations[&end];
    LocalLayout {
        offsets: Span::field(&ty.components, |component| &component.1),
        size: ty.size,
        alignment: ty.align,
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.coloring::color_places_drop"]
    fn color_places_drop(places: Span);
    #[link_name = "bootstrap.coloring::graph_release"]
    fn graph_release(graph: *mut c_void);
    #[link_name = "bootstrap.coloring::finish_scalar"]
    fn finish_scalar(graph: *mut c_void, mode: u32, locals: *const c_void,
        local_layout: unsafe extern "C" fn(*const c_void, usize) -> LocalLayout) -> Allocation;
}
impl Allocation {
    pub fn new(
        locals: &std::collections::BTreeMap<usize, Ty>, graph: &mut Graph, tile_scope: bool,
    ) -> Self {
        // All entry and tile interference has now been collected. Packet coloring
        // borrows these same ordered rows after scalar coloring returns.
        unsafe { finish_scalar(graph.state, u32::from(tile_scope),
            ptr::from_ref(locals).cast(), local_layout) }
    }
}
impl Drop for Allocation {
    fn drop(&mut self) {
        unsafe { color_places_drop(self.positions.rows) };
    }
}
impl PacketAllocation {
    // The result transfers the B color table and all its initialized rows.
    pub(super) unsafe fn from_b(registers: usize, locations: Span, layout: ColorLayout) -> Self {
        Self { positions: ColorPositions { rows: locations, registers }, layout }
    }
}
impl Drop for PacketAllocation {
    fn drop(&mut self) {
        unsafe { color_places_drop(self.positions.rows) };
    }
}
impl Frame {
    pub fn layout_tile(
        &mut self, allocation: &Allocation, registers: &[Scalar], locals: &BTreeMap<usize, Ty>,
        workgroup: u32, phases: &[TilePhase<'_>], mut shared: TileLayout,
    ) -> u64 {
        let facts = TileFacts { registers, locals, phases };
        let source = TileFrameSource {
            phases: phases.len(), registers: allocation.positions.registers,
            slots: allocation.positions.rows.count, context: ptr::from_ref(&facts).cast(),
            live: tile_frame_live, scalar: tile_frame_scalar,
        };
        let layout = unsafe { tile_frame(self.storage.end, u64::from(workgroup), Span::mutable(&mut shared), source) };
        self.tile_private = layout.private_slots;
        self.tile_shared = shared;
        layout.end
    }

    pub(super) fn shared_words(&self) -> Span {
        Span::slice(&self.tile_shared)
    }

    pub(super) fn private_slots(&self) -> Span {
        self.tile_private
    }

    pub fn new(scalar: &Allocation, packet: Option<&PacketAllocation>) -> Self {
        let packet_layout = packet.map_or(ColorLayout::default(), |allocation| allocation.layout);
        Self {
            storage: unsafe { frame_save_layout(scalar.layout, packet_layout) },
            tile_shared: Vec::new(),
            tile_private: Span::EMPTY,
        }
    }
}
impl Drop for Frame {
    fn drop(&mut self) {
        unsafe { drop_tile_private(self.tile_private) };
    }
}
