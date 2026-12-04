//! 发布点切分块内阶段；私有值与共享 word 分别按实际消费者安排生命周期。
use super::*;
use std::{ffi::c_void, mem::MaybeUninit};
#[cfg(feature = "compiler")]
use std::collections::{BTreeMap, BTreeSet};
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum SharedWord {
    Input { binding: usize, word: u32 },
    Published { tile: usize, word: u32 },
}
#[cfg(feature = "compiler")]
#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct TileKey { storage: u64, owner: usize, pub(super) byte: u32 }

#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Default)]
#[repr(C)]
pub(crate) struct TileExtents {
    pub(crate) narrow: usize,
    pub(crate) wide: usize,
}

#[cfg(feature = "compiler")]
#[derive(Default)]
pub(crate) struct PlacedTiles {
    pub(crate) words: dataflow::TileLayout,
    pub(crate) extents: TileExtents,
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct TileLayoutResult { extents: TileExtents, count: usize }

#[cfg(feature = "compiler")]
#[allow(dead_code)]
#[repr(u32)]
enum TileScratch { Rows, Members, Narrow, Wide, Cells }

#[cfg(feature = "compiler")]
#[repr(C)]
struct TileLayoutInput {
    tiles: dataflow::Span,
    groups: dataflow::Span,
    publication_phases: dataflow::Span,
    uses: *mut dataflow::TileUse,
    use_count: usize,
    wide: u32,
    publish: u32,
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct TileLayoutHost {
    ir: dataflow::Host,
    context: *mut c_void,
    reserve: unsafe extern "C" fn(*mut c_void, TileScratch, usize) -> *mut c_void,
    words: unsafe extern "C" fn(*mut c_void, usize) -> *mut dataflow::TilePlacedWord,
}

#[cfg(feature = "compiler")]
struct TileStorage {
    scratch: [Vec<MaybeUninit<u64>>; 5],
    words: dataflow::TileLayout,
}

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.stage_fusion::place_tile"]
    fn place_tile(input: TileLayoutInput, host: TileLayoutHost) -> TileLayoutResult;
}

#[cfg(feature = "compiler")]
unsafe extern "C" fn reserve_tile_storage(context: *mut c_void, bank: TileScratch, count: usize) -> *mut c_void {
    let storage = unsafe { &mut *context.cast::<TileStorage>() };
    let rows = &mut storage.scratch[bank as usize];
    rows.resize_with(count, MaybeUninit::uninit);
    rows.as_mut_ptr().cast()
}

#[cfg(feature = "compiler")]
unsafe extern "C" fn reserve_placed_words(context: *mut c_void, count: usize) -> *mut dataflow::TilePlacedWord {
    let words = unsafe { &mut (*context.cast::<TileStorage>()).words };
    words.reserve_exact(count);
    words.as_mut_ptr()
}


#[cfg(feature = "compiler")]
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u64)]
pub(crate) enum PrivateSlot {
    Register(Reg),
    Local(usize),
}
#[cfg(feature = "compiler")]
pub(crate) struct TilePhase<'a> {
    pub code: &'a [Inst],
    pub step: Option<&'a Inst>,
    pub live_in: Vec<PrivateSlot>,
    pub saved: Vec<PrivateSlot>,
}
#[cfg(feature = "compiler")]
#[derive(Default)]
#[repr(C)]
pub(crate) struct PrivateSlots {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.private_liveness::private_slots_insert"]
    fn insert_private_slot(slots: &mut PrivateSlots, key: PrivateSlot);
    #[link_name = "bootstrap.private_liveness::private_slots_clear"]
    fn clear_private_slots(slots: &mut PrivateSlots);
    #[link_name = "bootstrap.private_liveness::private_slots_write"]
    fn write_private_slots(slots: &PrivateSlots, output: *mut PrivateSlot);
    #[link_name = "bootstrap.private_liveness::private_tile_phases"]
    fn private_tile_phases(code: dataflow::Span, ir: dataflow::Host, context: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, usize, usize, &PrivateSlots),
        save: unsafe extern "C" fn(*mut c_void, &PrivateSlots));
}

#[cfg(feature = "compiler")]
impl PrivateSlots {
    pub(crate) fn insert(&mut self, slot: PrivateSlot) {
        unsafe { insert_private_slot(self, slot) }
    }

    fn snapshot(&self) -> Vec<PrivateSlot> {
        let mut output = Vec::with_capacity(self.count);
        unsafe {
            write_private_slots(self, output.as_mut_ptr());
            output.set_len(self.count);
        }
        output
    }
}

#[cfg(feature = "compiler")]
impl FromIterator<PrivateSlot> for PrivateSlots {
    fn from_iter<T: IntoIterator<Item = PrivateSlot>>(source: T) -> Self {
        let mut slots = Self::default();
        for slot in source { slots.insert(slot); }
        slots
    }
}

#[cfg(feature = "compiler")]
impl Drop for PrivateSlots {
    fn drop(&mut self) { unsafe { clear_private_slots(self) } }
}

#[cfg(feature = "compiler")]
impl<'a> TilePhase<'a> {
    pub(crate) fn from_code(code: &'a [Inst]) -> Vec<Self> {
        struct Phases<'a> {
            code: &'a [Inst],
            phases: Vec<TilePhase<'a>>,
            saved: Vec<PrivateSlot>,
        }

        unsafe extern "C" fn emit(context: *mut c_void, begin: usize, end: usize, live: &PrivateSlots) {
            let output = unsafe { &mut *context.cast::<Phases<'_>>() };
            output.phases.push(TilePhase {
                code: &output.code[begin..end],
                step: output.code.get(end),
                live_in: live.snapshot(),
                saved: std::mem::take(&mut output.saved),
            });
        }

        unsafe extern "C" fn save(context: *mut c_void, live: &PrivateSlots) {
            unsafe { &mut *context.cast::<Phases<'_>>() }.saved = live.snapshot();
        }

        let mut output = Phases { code, phases: Vec::new(), saved: Vec::new() };
        unsafe {
            private_tile_phases(dataflow::Span::slice(code), dataflow::HOST,
                std::ptr::from_mut(&mut output).cast(), emit, save);
        }
        output.phases.reverse();
        output.phases
    }
}

#[cfg(feature = "compiler")]
impl PrivateSlot {
    pub(crate) fn scalar<'a>(
        self, registers: &'a [Scalar], locals: &'a BTreeMap<usize, Ty>,
    ) -> &'a Scalar {
        match self {
            Self::Register(reg) => &registers[reg],
            Self::Local(slot) => {
                let (end, ty) = locals.range(slot + 1..).next().unwrap();
                &ty.components[slot + ty.components.len() - end].0
            }
        }
    }
}

#[repr(C)]
struct StorageHost {
    tiles: dataflow::Span,
    registers: dataflow::Span,
    fields: dataflow::Host,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct TileGroup {
    storage: u64,
    owner: usize,
    first: u32,
    end: u32,
}

type StorageRead = unsafe extern "C" fn(*mut c_void, u64, usize, u32, i64);

#[repr(C)]
struct StorageLayout {
    publication_phases: *mut i64,
    group_storage: *mut c_void,
    reserve_groups: unsafe extern "C" fn(*mut c_void, usize) -> *mut c_void,
}

#[repr(C)]
struct StorageOutput {
    context: *mut c_void,
    read: StorageRead,
    layout: StorageLayout,
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct TileUsageInput {
    code: dataflow::Span,
    source: StorageHost,
    layout: StorageLayout,
    first_phase: i64,
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct TileUsageOutput {
    context: *mut c_void,
    reserve: unsafe extern "C" fn(*mut c_void, usize) -> *mut dataflow::TileUse,
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct TileUsageResult { storage: StorageFacts, count: usize }

#[repr(C)]
pub(super) struct StorageFacts { pub(super) preserve: u32, pub(super) group_count: usize }

unsafe extern "C" {
    #[link_name = "codec.type_layout::storage_facts"]
    fn b_storage_facts(code: dataflow::Span, host: StorageHost, phase: i64, output: StorageOutput) -> StorageFacts;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.stage_fusion::collect_tile_usage"]
    fn b_collect_tile_usage(input: TileUsageInput, output: TileUsageOutput) -> TileUsageResult;
}

unsafe extern "C" fn reserve_tile_groups(storage: *mut c_void, count: usize) -> *mut c_void {
    let groups = unsafe { &mut *storage.cast::<Vec<MaybeUninit<TileGroup>>>() };
    groups.resize_with(count, MaybeUninit::uninit);
    groups.as_mut_ptr().cast()
}

fn storage_host(stage: &Stage) -> StorageHost {
    StorageHost {
        tiles: dataflow::Span::slice(&stage.tiles),
        registers: dataflow::Span::slice(&stage.registers),
        fields: dataflow::HOST,
    }
}

impl StorageLayout {
    fn new(publication_phases: *mut i64, group_storage: *mut c_void) -> Self {
        Self { publication_phases, group_storage, reserve_groups: reserve_tile_groups }
    }
}

#[cfg(feature = "compiler")]
unsafe extern "C" fn reserve_tile_reads(context: *mut c_void, count: usize) -> *mut dataflow::TileUse {
    let reads = unsafe { &mut *context.cast::<Vec<dataflow::TileUse>>() };
    reads.reserve_exact(count);
    reads.as_mut_ptr()
}

#[cfg(feature = "compiler")]
pub(super) fn storage_usage(
    stage: &Stage, layout: Option<(&mut [i64], &mut Vec<MaybeUninit<TileGroup>>)>,
) -> (Vec<dataflow::TileUse>, StorageFacts) {
    let (first_phase, layout) = layout.map_or_else(
        || (-1, StorageLayout::new(std::ptr::null_mut(), std::ptr::null_mut())),
        |(phases, groups)| (0, StorageLayout::new(phases.as_mut_ptr(), std::ptr::from_mut(groups).cast())),
    );
    let mut reads = Vec::new();
    let input = TileUsageInput {
        code: dataflow::Span::slice(&stage.code), source: storage_host(stage), layout, first_phase,
    };
    let output = TileUsageOutput { context: std::ptr::from_mut(&mut reads).cast(), reserve: reserve_tile_reads };
    let result = unsafe { b_collect_tile_usage(input, output) };
    // The collector initializes exactly the prefix it returns.
    unsafe { reads.set_len(result.count); }
    (reads, result.storage)
}

impl Tile {
    pub(crate) fn shared_word(&self, tile: usize, word: u32) -> SharedWord {
        match self.source {
            TileSource::Input {
                binding,
                word: base,
            } => SharedWord::Input {
                binding,
                word: base + word,
            },
            TileSource::Published => SharedWord::Published { tile, word },
        }
    }
}
impl Stage {
    pub fn storage_words(&self) -> BTreeSet<SharedWord> {
        let mut words = BTreeSet::new();
        if !self.tiles.is_empty() {
            unsafe extern "C" fn read(context: *mut c_void, storage: u64, owner: usize, word: u32, _phase: i64) {
                let words = unsafe { &mut *context.cast::<BTreeSet<SharedWord>>() };
                words.insert(if storage == 0 {
                    SharedWord::Input { binding: owner, word }
                } else {
                    SharedWord::Published { tile: owner, word }
                });
            }
            let output = StorageOutput {
                context: std::ptr::from_mut(&mut words).cast(), read,
                layout: StorageLayout::new(std::ptr::null_mut(), std::ptr::null_mut()),
            };
            unsafe { b_storage_facts(dataflow::Span::slice(&self.code), storage_host(self), -1, output); }
        }
        words
    }

    pub fn shared_word(&self, tile: usize, word: u32) -> SharedWord {
        self.tiles[tile].shared_word(tile, word)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn tile_phases(&self) -> Vec<TilePhase<'_>> {
        TilePhase::from_code(&self.code)
    }
    // (实际单元类型，所属类型平面的槽，单元内字节)；CPU继续使用原u32字流。
    #[cfg(feature = "compiler")]
    pub(crate) fn tile_layout(
        &self, wide: bool,
    ) -> (PlacedTiles, dataflow::InputFragments, Vec<dataflow::TileUse>) {
        self.place_tile_layout(wide, true)
    }

    #[cfg(feature = "compiler")]
    fn place_tile_layout(
        &self, wide: bool, publish: bool,
    ) -> (PlacedTiles, dataflow::InputFragments, Vec<dataflow::TileUse>) {
        if self.tiles.is_empty() {
            return (PlacedTiles::default(), Vec::new(), Vec::new());
        }
        let dataflow::LayoutFacts { reads: mut uses, publication_phases, groups } = dataflow::tile_layout_facts(self);
        // Vulkan normalizes the layout input to cells after the exact reads are consumed.
        let inputs = if publish { dataflow::input_fragments(self, &uses) } else { Vec::new() };
        let mut storage = TileStorage {
            scratch: Default::default(), words: Vec::new(),
        };
        let input = TileLayoutInput {
            tiles: dataflow::Span::slice(&self.tiles), groups: dataflow::Span::slice(&groups),
            publication_phases: dataflow::Span::slice(&publication_phases),
            uses: uses.as_mut_ptr(), use_count: uses.len(), wide: u32::from(wide), publish: u32::from(publish),
        };
        let result = unsafe {
            place_tile(input, TileLayoutHost {
                ir: dataflow::HOST, context: std::ptr::from_mut(&mut storage).cast(),
                reserve: reserve_tile_storage, words: reserve_placed_words,
            })
        };
        // B initialized and compacted precisely this prefix of the output storage.
        unsafe { storage.words.set_len(result.count); }
        (PlacedTiles { words: storage.words, extents: result.extents }, inputs, uses)
    }


    #[cfg(feature = "compiler")]
    pub fn tile_data_bytes(&self) -> u64 {
        self.tile_data_bytes_for(self.workgroup_width())
    }
    #[cfg(feature = "compiler")]
    pub(super) fn tile_data_bytes_for(&self, width: u32) -> u64 {
        let words = self.place_tile_layout(false, false).0.extents.narrow;
        words as u64 * u64::from(width) * 4
    }
    pub fn tile_scratch_bytes(&self) -> u64 {
        // A stage with a contributing collective uses the original tile width.
        let width = self.tiles.first().map_or(Self::DEFAULT_WORKGROUP_WIDTH, |tile| tile.width);
        self.tile_scratch_bytes_for(width)
    }
    pub(super) fn tile_scratch_bytes_for(&self, width: u32) -> u64 {
        unsafe {
            tile_scratch_bytes(width, dataflow::Span::slice(&self.code),
                dataflow::Span::slice(&self.registers), dataflow::HOST)
        }
    }
    #[cfg(feature = "compiler")]
    pub fn tile_bytes(&self) -> u64 {
        let width = self.workgroup_width();
        self.tile_data_bytes_for(width) + self.tile_scratch_bytes_for(width)
    }
}

pub(super) fn inspect_tile_uses(code: &[Inst], has_tiles: bool, output: Option<&mut BTreeSet<usize>>) -> bool {
    let output = output.map_or(std::ptr::null_mut(), |set| std::ptr::from_mut(set).cast());
    // Both the original code and the optional set are lent through this synchronous query.
    unsafe { b_tile_uses(dataflow::Span::slice(code), u32::from(has_tiles), dataflow::HOST, output, include_tile) != 0 }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::tile_uses"]
    fn b_tile_uses(code: dataflow::Span, has_tiles: u32, host: dataflow::Host, output: *mut c_void,
        include: unsafe extern "C" fn(*mut c_void, usize)) -> u32;
}

unsafe extern "C" fn include_tile(output: *mut c_void, tile: usize) {
    unsafe { &mut *output.cast::<BTreeSet<usize>>() }.insert(tile);
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::tile_scratch_bytes"]
    fn tile_scratch_bytes(width: u32, code: dataflow::Span, registers: dataflow::Span,
        host: dataflow::Host) -> u64;
}
