//! Windows x64 原生机器码后端。每个阶段编译为独立原生范围函数。
use crate::ir::*;
use super::{BufferAddress,NativeCode,NativeSymbol,Relocation,ContinuationCode,ProgramImage,RangeResult,SortCode,StageCode};
#[path="program.rs"]
pub(crate) mod program;
pub use program::{compile_program, emit};
#[path="structure.rs"]
mod structure;
use structure::{ScalarBodyStatus, ScalarHost};
use crate::ir::dataflow::{self, Node, Span};
pub(crate) use structure::{emit_application, emit_function};
pub use structure::{
    emit_custom_reduce_tail, emit_custom_scan_add, emit_custom_scan_prefix,
    emit_custom_segmented_finish, emit_custom_segmented_prefix,
};
pub use program::{
    emit_compact_scatter, emit_scan_add, emit_segmented_reduce_finish, emit_sort_gather,
    emit_sort_histogram, emit_sort_key, emit_sort_scatter,
};


// Typed instruction storage lent to the B native read scheduler.
mod reads {
    use super::*;
    use crate::ir::dataflow::{self, Node, Span};
    use std::{borrow::Cow, ffi::c_void, ptr, slice, vec::IntoIter};

    enum Remaining<'code> {
        Borrowed(slice::Iter<'code, Inst>),
        Owned(IntoIter<Inst>),
    }

    impl<'code> Remaining<'code> {
        fn len(&self) -> usize {
            match self {
                Self::Borrowed(code) => code.len(),
                Self::Owned(code) => code.len(),
            }
        }

        fn next(&mut self) -> Option<Cow<'code, Inst>> {
            match self {
                Self::Borrowed(code) => code.next().map(Cow::Borrowed),
                Self::Owned(code) => code.next().map(Cow::Owned),
            }
        }
    }

    struct Input<'code, 'schedule> {
        remaining: Remaining<'code>,
        current: Option<Cow<'code, Inst>>,
        expanded: IntoIter<Inst>,
        registers: &'schedule mut Cow<'code, [Scalar]>,
        writes: &'schedule [usize],
    }

    #[repr(C)]
    struct ReadPhases {
        ends: Span,
        instructions: usize,
        registers: usize,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Host {
        ir: dataflow::Host,
        slot_offset: usize,
        slot_stride: usize,
        math_outgoing: unsafe extern "C" fn(u32) -> u64,
        next: unsafe extern "C" fn(*mut Input<'_, '_>, usize) -> Node,
        sample: unsafe extern "C" fn(*mut Input<'_, '_>, dataflow::View) -> usize,
        children: unsafe extern "C" fn(*mut Input<'_, '_>, *mut c_void, ReadChildren) -> Node,
        save: unsafe extern "C" fn(*mut Input<'_, '_>, *mut c_void),
        queued: unsafe extern "C" fn(*const c_void) -> Node,
        emit: unsafe extern "C" fn(*mut Vec<Inst>, *mut c_void, bool),
        append: unsafe extern "C" fn(*mut Input<'_, '_>, *mut Vec<Inst>, bool),
        materialize_prefix: unsafe extern "C" fn(*mut Vec<Inst>, Span, usize),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.x64_instruction::scalar_math_outgoing"]
        fn scalar_math_outgoing(operation: u32) -> u64;
        #[link_name = "bootstrap.x64_instruction::texture_sample_ir"]
        fn texture_sample_ir(coordinate: Span, lod: Reg, result: Span, first_register: usize, host: SampleHost) -> usize;
        #[link_name = "bootstrap.ir_reads::place_read_children"]
        fn place_read_children(context: *mut c_void, scratch: *mut c_void, children: ReadChildren,
            place: unsafe extern "C" fn(*mut c_void, *mut c_void, u32, Span) -> bool) -> bool;
        #[link_name = "bootstrap.ir_reads::place_reads"]
        fn place_reads(input: *mut c_void, pending: *mut Vec<Inst>, original: Span,
            writes: Span, phases: ReadPhases, host: Host) -> bool;
        #[link_name = "bootstrap.ir_reads::place_read_block"]
        fn place_read_block(input: *mut c_void, pending: *mut Vec<Inst>, original: Span,
            scratch: *mut c_void, writes: Span, host: Host) -> bool;
    }

    unsafe extern "C" fn next(input: *mut Input<'_, '_>, tail: usize) -> Node {
        let input = unsafe { &mut *input };
        input.current = input.expanded.next().map(Cow::Owned).or_else(|| {
            if input.remaining.len() == tail { None } else { input.remaining.next() }
        });
        input.current.as_deref().map_or(Node::EMPTY, Node::instruction)
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct InstructionCode { tag: u32, operation: u32 }

    #[repr(C)]
    struct SampleInstruction {
        opcode: InstructionCode,
        dst: Reg,
        a: Reg,
        b: Reg,
        c: Reg,
        scalar: Scalar,
    }

    #[repr(C)]
    struct SampleRead {
        opcode: InstructionCode,
        dimensions: u32,
        level: Reg,
        dst: Reg,
        coordinate: [Reg; 4],
        result: [Reg; 4],
    }

    #[repr(C)]
    struct SampleHost {
        context: *mut c_void,
        blocks: Span,
        register: unsafe extern "C" fn(*mut c_void, Scalar),
        instruction: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>, SampleInstruction),
        read_texture: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>, SampleRead),
        append: unsafe extern "C" fn(*mut Vec<Inst>, *mut Vec<Inst>),
        branch: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>, *mut Vec<Inst>, *mut Vec<Inst>, Reg),
    }

    struct SampleWriter<'a> {
        registers: &'a mut Vec<Scalar>,
        origin: std::sync::Arc<GeneratedOrigin>,
        texture: TextureSource,
    }

    impl SampleWriter<'_> {
        fn push(&self, output: *mut Vec<Inst>, kind: InstKind) {
            unsafe { &mut *output }.push(Inst::generated(kind, self.origin.clone()));
        }
    }

    unsafe extern "C" fn sample_register(context: *mut c_void, scalar: Scalar) {
        unsafe { &mut *context.cast::<SampleWriter<'_>>() }.registers.push(scalar);
    }

    unsafe extern "C" fn sample_instruction(
        context: *mut c_void, output: *mut Vec<Inst>, row: SampleInstruction,
    ) {
        use BinaryOp as Binary;
        use Comparison as Compare;
        const BINARY: [BinaryOp; 19] = [
            Binary::FAdd, Binary::FSub, Binary::FMul, Binary::FDiv, Binary::IAdd, Binary::ISub,
            Binary::IMul, Binary::Compare(Compare::Equal), Binary::Compare(Compare::NotEqual),
            Binary::Compare(Compare::Less), Binary::Compare(Compare::Greater),
            Binary::Compare(Compare::LessEqual), Binary::Compare(Compare::GreaterEqual), Binary::And,
            Binary::Or, Binary::Xor, Binary::ShiftLeft, Binary::ShiftRightLogical, Binary::ShiftRightArithmetic,
        ];
        const UNARY: [UnaryOp; 6] = [
            UnaryOp::FloatNegate, UnaryOp::SignedNegate, UnaryOp::UnsignedNegate,
            UnaryOp::LogicalNot, UnaryOp::BitNot, UnaryOp::Bitcast,
        ];
        const MATH: [MathOp; 13] = [
            MathOp::Abs, MathOp::Floor, MathOp::Sin, MathOp::Cos, MathOp::Pow, MathOp::Exp,
            MathOp::Log, MathOp::Exp2, MathOp::Log2, MathOp::Sqrt, MathOp::Min, MathOp::Max, MathOp::Ceil,
        ];
        let writer = unsafe { &mut *context.cast::<SampleWriter<'_>>() };
        let SampleInstruction { opcode, dst, a, b, c, scalar } = row;
        let operand = opcode.operation as usize;
        let texture = writer.texture;
        let kind = match opcode.tag {
            3 => InstKind::TextureLevels { dst, texture },
            4 => InstKind::TextureAddress { dst, texture },
            5 => InstKind::TextureFormat { dst, texture },
            23 => InstKind::Constant(dst, scalar, a as u64),
            35 => InstKind::Unary { dst, op: UNARY[operand], a },
            36 => InstKind::Binary { dst, op: BINARY[operand], a, b },
            38 => InstKind::Cast { dst, src: a },
            39 => InstKind::Math { dst, op: MATH[operand], args: vec![a, b] },
            40 => InstKind::Select { dst, condition: a, a: b, b: c },
            _ => unsafe { std::hint::unreachable_unchecked() },
        };
        writer.push(output, kind);
    }

    unsafe extern "C" fn sample_read(
        context: *mut c_void, output: *mut Vec<Inst>, row: SampleRead,
    ) {
        use crate::ir::TextureReadWidth as Width;
        let writer = unsafe { &mut *context.cast::<SampleWriter<'_>>() };
        let SampleRead { opcode, dimensions, level, dst, coordinate, result } = row;
        let count = dimensions as usize;
        let texture = writer.texture;
        let kind = match opcode.tag {
            2 => InstKind::TextureSize { result: result[..count].to_vec(), texture, level },
            7 => InstKind::TextureFetch { result, texture, coordinate: coordinate[..count].to_vec(), level },
            6 => {
                let width = match opcode.operation {
                    1 => Width::Byte,
                    2 => Width::Half,
                    4 => Width::Word,
                    _ => unsafe { std::hint::unreachable_unchecked() },
                };
                InstKind::TextureRead { dst, texture, coordinate: coordinate[..count].to_vec(), level, width }
            }
            _ => unsafe { std::hint::unreachable_unchecked() },
        };
        writer.push(output, kind);
    }

    unsafe extern "C" fn append_block(output: *mut Vec<Inst>, source: *mut Vec<Inst>) {
        unsafe { &mut *output }.append(unsafe { &mut *source });
    }

    unsafe extern "C" fn sample_branch(
        context: *mut c_void, output: *mut Vec<Inst>, yes: *mut Vec<Inst>, no: *mut Vec<Inst>, condition: Reg,
    ) {
        let yes = std::mem::take(unsafe { &mut *yes });
        let no = std::mem::take(unsafe { &mut *no });
        unsafe { &mut *context.cast::<SampleWriter<'_>>() }.push(output, InstKind::If { condition, yes, no });
    }

    unsafe extern "C" fn sample(input: *mut Input<'_, '_>, view: dataflow::View) -> usize {
        let input = unsafe { &mut *input };
        let source = unsafe { input.current.as_deref().unwrap_unchecked() };
        let sample = OperationOrigin::from_instruction(source);
        let texture = unsafe { *view.left_as::<TextureSource>() };
        let origin = std::sync::Arc::new(GeneratedOrigin {
            reason: GenerationReason::CpuTextureSample,
            trigger: Some(GenerationAnchor::CpuTextureSample { sample }),
        });
        let mut blocks: [Vec<Inst>; 10] = std::array::from_fn(|_| Vec::new());
        let registers = input.registers.to_mut();
        let first = registers.len();
        let mut writer = SampleWriter { registers, origin, texture };
        let host = SampleHost {
            context: ptr::from_mut(&mut writer).cast(),
            blocks: Span::mutable(&mut blocks),
            register: sample_register,
            instruction: sample_instruction,
            read_texture: sample_read,
            append: append_block,
            branch: sample_branch,
        };
        let count = unsafe { texture_sample_ir(view.second, view.a, view.first, first, host) };
        input.current = None;
        let [output, ..] = blocks;
        input.expanded = output.into_iter();
        count
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ReadChildren {
        tag: u32,
        count: u32,
        test: Reg,
        first: Span,
        second: Span,
    }

    struct ReadChildState<'a, 'code> {
        registers: &'a mut Cow<'code, [Scalar]>,
        writes: &'a [usize],
        original: Cow<'code, Inst>,
        placed: [Option<Vec<Inst>>; 2],
    }

    unsafe extern "C" fn place_child(
        context: *mut c_void, scratch: *mut c_void, index: u32, original: Span,
    ) -> bool {
        let state = unsafe { &mut *context.cast::<ReadChildState<'_, '_>>() };
        let code = match &mut state.original {
            Cow::Borrowed(_) => Cow::Borrowed(unsafe { original.as_slice::<Inst>() }),
            Cow::Owned(inst) => {
                let body = match &mut inst.kind {
                    InstKind::If { yes, no, .. } => if index == 0 { yes } else { no },
                    InstKind::Loop { condition, body, .. } => if index == 0 { condition } else { body },
                    InstKind::Scope(body) => body,
                    _ => unsafe { std::hint::unreachable_unchecked() },
                };
                Cow::Owned(std::mem::take(body))
            }
        };
        let placed = place_block(code, state.registers, state.writes, |input, pending, original, writes| unsafe {
            place_read_block(input.cast(), pending, original, scratch, writes, HOST)
        });
        if let Cow::Owned(code) = placed {
            state.placed[index as usize] = Some(code);
            true
        } else {
            false
        }
    }

    unsafe extern "C" fn children(input: *mut Input<'_, '_>, scratch: *mut c_void, view: ReadChildren) -> Node {
        let input = unsafe { &mut *input };
        let mut state = ReadChildState {
            original: unsafe { input.current.take().unwrap_unchecked() },
            registers: input.registers,
            writes: input.writes,
            placed: [None, None],
        };
        let changed = unsafe { place_read_children(ptr::from_mut(&mut state).cast(), scratch, view, place_child) };
        let mut inst = state.original;
        if changed {
            let [first, second] = state.placed;
            let materialize = |code: Option<Vec<Inst>>, original: Span| {
                code.unwrap_or_else(|| unsafe { original.as_slice::<Inst>() }.to_vec())
            };
            let first = materialize(first, view.first);
            let kind = match view.tag {
                41 => InstKind::If { condition: view.test, yes: first, no: materialize(second, view.second) },
                42 => InstKind::Loop { test: view.test, condition: first, body: materialize(second, view.second) },
                45 => InstKind::Scope(first),
                _ => unsafe { std::hint::unreachable_unchecked() },
            };
            inst = Cow::Owned(match inst {
                Cow::Borrowed(original) => Inst {
                    kind,
                    float_preserve: original.float_preserve,
                    source_site: original.source_site.clone(),
                    generated_origin: original.generated_origin.clone(),
                },
                Cow::Owned(mut original) => {
                    original.kind = kind;
                    original
                }
            });
        }
        Node::instruction(input.current.insert(inst))
    }

    // The B scheduler owns the storage and initializes a row before making it live.
    // It may relocate a row between calls. Views borrow the payload only until emission.
    unsafe extern "C" fn save<'code>(input: *mut Input<'code, '_>, row: *mut c_void) {
        let instruction = unsafe { (&mut *input).current.take().unwrap_unchecked() };
        unsafe { row.cast::<Cow<'code, Inst>>().write(instruction) };
    }

    unsafe extern "C" fn queued(row: *const c_void) -> Node {
        let instruction = unsafe { &*row.cast::<Cow<'_, Inst>>() };
        Node::instruction(instruction)
    }

    unsafe extern "C" fn emit(output: *mut Vec<Inst>, row: *mut c_void, owned: bool) {
        let instruction = unsafe { row.cast::<Cow<'_, Inst>>().read() };
        if owned { unsafe { &mut *output }.push(instruction.into_owned()); }
    }

    unsafe extern "C" fn append(input: *mut Input<'_, '_>, output: *mut Vec<Inst>, owned: bool) {
        let instruction = unsafe { (&mut *input).current.take().unwrap_unchecked() };
        if owned { unsafe { &mut *output }.push(instruction.into_owned()); }
    }

    unsafe extern "C" fn materialize_prefix(output: *mut Vec<Inst>, original: Span, count: usize) {
        let prefix = &unsafe { original.as_slice::<Inst>() }[..count];
        unsafe { &mut *output }.extend_from_slice(prefix);
    }

    type ReadSlot = Cow<'static, Inst>;
    // Win64 HeapAlloc and HeapReAlloc return 16-byte aligned storage.
    const _: () = assert!(align_of::<ReadSlot>() <= 16);
    const SLOT_OFFSET: usize = align_of::<ReadSlot>();

    const HOST: Host = Host {
        ir: dataflow::HOST,
        slot_offset: SLOT_OFFSET,
        slot_stride: SLOT_OFFSET + size_of::<ReadSlot>(),
        math_outgoing: scalar_math_outgoing,
        next, sample, children, save, queued, emit, append, materialize_prefix,
    };

    pub(super) fn place<'code>(
        code: &'code [Inst], registers: &'code [Scalar], writes: &[usize],
    ) -> (Cow<'code, [Inst]>, Cow<'code, [Scalar]>) {
        let mut registers = Cow::Borrowed(registers);
        let code = place_outer(Cow::Borrowed(code), &mut registers, writes, &mut []);
        (code, registers)
    }

    pub(super) fn place_phases(
        code: &mut Vec<Inst>, registers: &mut Vec<Scalar>, writes: &[usize], phase_ends: &mut [usize],
    ) {
        let mut scalars = Cow::Owned(std::mem::take(registers));
        *code = place_outer(Cow::Owned(std::mem::take(code)), &mut scalars, writes, phase_ends).into_owned();
        *registers = scalars.into_owned();
    }

    fn place_outer<'code>(
        code: Cow<'code, [Inst]>, registers: &mut Cow<'code, [Scalar]>, writes: &[usize], phase_ends: &mut [usize],
    ) -> Cow<'code, [Inst]> {
        let phases = ReadPhases {
            ends: Span::mutable(phase_ends), instructions: code.len(), registers: registers.len(),
        };
        place_block(code, registers, writes, |input, pending, original, writes| unsafe {
            place_reads(input.cast(), pending, original, writes, phases, HOST)
        })
    }

    fn place_block<'code>(
        code: Cow<'code, [Inst]>, registers: &mut Cow<'code, [Scalar]>, writes: &[usize],
        schedule: impl FnOnce(*mut Input<'code, '_>, *mut Vec<Inst>, Span, Span) -> bool,
    ) -> Cow<'code, [Inst]> {
        let (remaining, original) = match code {
            Cow::Borrowed(code) => (Remaining::Borrowed(code.iter()), Some(code)),
            Cow::Owned(code) => (Remaining::Owned(code.into_iter()), None),
        };
        let mut input = Input {
            remaining, current: None, expanded: Vec::new().into_iter(), registers, writes,
        };
        let mut output = Vec::new();
        let source = original.map_or(Span::EMPTY, Span::slice);
        if schedule(ptr::from_mut(&mut input), &mut output, source, Span::slice(writes)) {
            Cow::Owned(output)
        } else {
            // An unchanged block has the same complete borrowed instruction sequence.
            Cow::Borrowed(unsafe { original.unwrap_unchecked() })
        }
    }
}

const BUFFER_BYTES: u32 = std::mem::size_of::<BufferAddress>() as u32;
const BUFFER_STRIDE: u32 = std::mem::offset_of!(BufferAddress, stride) as u32;

#[repr(C)]
struct UnwindOperation {
    offset: u8,
    reg: u8,
    kind: u16,
    amount: u32,
}

#[repr(C)]
struct FrameOutput {
    code: *mut u8,
    operations: *mut UnwindOperation,
}

#[repr(C)]
struct FrameEntry {
    length: usize,
    probe_field: usize,
    operations: usize,
    prolog: u8,
}

#[repr(C)]
struct RangeFrameHost {
    reserve: unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize) -> FrameOutput,
    publish: unsafe extern "C" fn(*mut std::ffi::c_void, FrameEntry),
}

#[repr(C)]
#[derive(Default)]
struct LiteralUses {
    data: *mut std::ffi::c_void,
    count: usize,
    capacity: usize,
}

impl Drop for LiteralUses {
    fn drop(&mut self) {
        unsafe { release_literal_uses(self) }
    }
}

#[repr(C)]
struct TailStorage {
    image: *mut u8,
    regions: *mut super::Region,
    unwind: *mut u8,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct TailReferenceHost {
    reserve: unsafe extern "C" fn(*mut NativeLeaf, usize) -> *mut usize,
    publish: unsafe extern "C" fn(*mut NativeLeaf, usize, usize),
}

#[repr(C)]
struct TailHost {
    reserve: unsafe extern "C" fn(*mut NativeLeaf, usize, usize, usize, usize) -> TailStorage,
    references: TailReferenceHost,
}

unsafe extern "C" fn reserve_tail(
    context: *mut NativeLeaf, bytes: usize, regions: usize, references: usize, unwind: usize,
) -> TailStorage {
    let output = unsafe { &mut *context };
    output.bytes.reserve_exact(bytes);
    output.regions.reserve_exact(regions);
    output.references.reserve_exact(references);
    output.unwind.reserve_exact(unwind);
    TailStorage {
        image: output.bytes.as_mut_ptr(),
        regions: output.regions.as_mut_ptr(),
        unwind: output.unwind.as_mut_ptr(),
    }
}

unsafe extern "C" fn reserve_tail_fields(context: *mut NativeLeaf, count: usize) -> *mut usize {
    let fields = unsafe { &mut (*context).reference_fields };
    fields.reserve_exact(count);
    fields.as_mut_ptr()
}

unsafe extern "C" fn publish_tail_reference(context: *mut NativeLeaf, target: usize, count: usize) {
    let output = unsafe { &mut *context };
    // B has initialized exactly this final field range before publication.
    unsafe { output.reference_fields.set_len(count) };
    let rel32_fields = std::mem::take(&mut output.reference_fields);
    output.references.push(super::TailReference { target, rel32_fields });
}

const TAIL_REFERENCE_HOST: TailReferenceHost = TailReferenceHost {
    reserve: reserve_tail_fields,
    publish: publish_tail_reference,
};

#[repr(C)]
struct CodeTail {
    end: usize,
    region_count: usize,
    unwind_bytes: usize,
    function_end: usize,
    stack_bytes: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::release_literal_uses"]
    fn release_literal_uses(uses: &LiteralUses);
    #[link_name = "bootstrap.x64_instruction::finish_tail"]
    fn finish_tail(end: usize, stack_bytes: u32, probe: usize, literals: &LiteralUses, operations: Span, prolog: u8,
        context: *mut NativeLeaf, host: TailHost) -> CodeTail;
    #[link_name = "bootstrap.native_entries::emit_map_entry"]
    fn emit_map_entry(input: MapRangeInput, host: MapRangeHost, source: MapEntrySource) -> RangeBodyProduct;
}

#[repr(C)]
struct LeafOutput {
    image: *mut u8,
    unwind: *mut u8,
}

#[repr(C)]
struct CollectiveLeafOutput {
    range: LeafOutput,
    regions: *mut super::Region,
}

#[derive(Default)]
struct NativeLeaf {
    bytes: Vec<u8>,
    unwind: Vec<u8>,
    regions: Vec<super::Region>,
    references: Vec<super::TailReference>,
    reference_fields: Vec<usize>,
}

impl NativeLeaf {
    fn new() -> Self { Self::default() }

    fn storage(&mut self) -> LeafStorage { LeafStorage::new(std::ptr::from_mut(self)) }

    unsafe fn finish(&mut self, facts: CodeTail) -> NativeCode {
        unsafe {
            self.complete(facts, Vec::new(), Vec::new(),
                super::CodeSources::Emitted { operation_ranges: None, function_abi: None })
        }
    }

    unsafe fn complete(
        &mut self, facts: CodeTail, relocations: Vec<Relocation>, calls: Vec<Option<usize>>,
        sources: super::CodeSources,
    ) -> NativeCode {
        unsafe {
            self.bytes.set_len(facts.end);
            self.regions.set_len(facts.region_count);
            self.unwind.set_len(facts.unwind_bytes);
        }
        NativeCode {
            bytes: std::mem::take(&mut self.bytes),
            relocations,
            stack_bytes: facts.stack_bytes,
            calls,
            function_end: facts.function_end,
            unwind: std::mem::take(&mut self.unwind),
            tail_regions: Some(std::mem::take(&mut self.regions)),
            tail_references: Some(std::mem::take(&mut self.references)),
            sources,
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct LeafStorage {
    context: *mut NativeLeaf,
    reserve: unsafe extern "C" fn(*mut NativeLeaf, usize, usize) -> CollectiveLeafOutput,
    references: TailReferenceHost,
}

impl LeafStorage {
    fn new(context: *mut NativeLeaf) -> Self {
        Self { context, reserve: reserve_leaf, references: TAIL_REFERENCE_HOST }
    }
}

unsafe extern "C" fn reserve_leaf(leaf: *mut NativeLeaf, bytes: usize, regions: usize) -> CollectiveLeafOutput {
    let leaf = unsafe { &mut *leaf };
    leaf.bytes.reserve(bytes);
    leaf.unwind.reserve(20);
    leaf.regions.reserve_exact(regions);
    CollectiveLeafOutput {
        range: LeafOutput { image: leaf.bytes.as_mut_ptr(), unwind: leaf.unwind.as_mut_ptr() },
        regions: leaf.regions.as_mut_ptr(),
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct ColorLayout { end: u64, gpr: u32, xmm: u32 }

#[repr(C)]
#[derive(Clone, Copy)]
struct ColorPositions { rows: Span, registers: usize }

#[repr(C)]
#[derive(Clone, Copy)]
struct SavedLayout { gpr_base: u64, xmm_base: u64, gpr: u32, xmm: u32 }

#[repr(C)]
#[derive(Clone, Copy)]
struct FrameSaveLayout { saved: SavedLayout, count: usize, end: u64 }

#[repr(C)]
#[derive(Clone, Copy)]
struct ScalarValueHost {
    ir: dataflow::Host,
    positions: ColorPositions,
    registers: *const Scalar,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct TileSlots { tiles: Span, placed: Span }

#[repr(C)]
#[derive(Clone, Copy)]
struct IndexedAddressHost {
    values: ScalarValueHost,
    tiles: TileSlots,
    buffer_bytes: u32,
    stride_field: u32,
    workgroup: u32,
}

#[repr(C)]
struct GraphRequest {
    code: Span,
    registers: Span,
    local_slots: usize,
    locals: *mut std::ffi::c_void,
    live: *mut PrivateSlots,
    empty: *const PrivateSlots,
}

#[repr(C)]
struct GraphHost {
    ir: dataflow::Host,
    next_local: unsafe extern "C" fn(*mut std::ffi::c_void) -> Span,
}

#[repr(C)]
struct LocalLayout { offsets: Span, size: u32, alignment: u32 }

#[repr(C)]
struct EntryFrameSource {
    request: *const GraphRequest,
    graph: GraphHost,
    locals: *const std::ffi::c_void,
    local_layout: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LocalLayout,
    tiles: Span,
    shared: Span,
    workgroup: u32,
    buffer_bytes: u32,
    stride_field: u32,
}

#[repr(C)]
struct TileEntryPhases {
    count: usize,
    context: *const std::ffi::c_void,
    live: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> Span,
    scalar: unsafe extern "C" fn(*const std::ffi::c_void, PrivateSlot) -> Scalar,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct EntryFrame {
    graph: *mut std::ffi::c_void,
    scalar: ColorLayout,
    storage: FrameSaveLayout,
    data_end: u64,
    private_slots: Span,
    addresses: IndexedAddressHost,
    uses_r15: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_entries::prepare_scalar_frame"]
    fn prepare_scalar_frame(source: EntryFrameSource, inputs: Span, outputs: Span) -> EntryFrame;
    #[link_name = "bootstrap.native_entries::prepare_map_frame"]
    fn prepare_map_frame(source: EntryFrameSource, tile_scope: u32, phases: TileEntryPhases) -> EntryFrame;
    #[link_name = "bootstrap.native_entries::release_entry_frame"]
    fn release_entry_frame(frame: EntryFrame);
}

unsafe extern "C" fn next_graph_local(context: *mut std::ffi::c_void) -> Span {
    let types = unsafe { &mut *context.cast::<std::collections::btree_map::Values<'_, usize, Ty>>() };
    types.next().map_or(Span::EMPTY, |ty| Span::field(&ty.components, |component| &component.0))
}

unsafe extern "C" fn local_layout(locals: *const std::ffi::c_void, end: usize) -> LocalLayout {
    let declarations = unsafe { &*locals.cast::<std::collections::BTreeMap<usize, Ty>>() };
    let ty = &declarations[&end];
    LocalLayout { offsets: Span::field(&ty.components, |component| &component.1),
        size: ty.size, alignment: ty.align }
}

struct TileFacts<'a, 'code> {
    registers: &'a [Scalar],
    locals: &'a std::collections::BTreeMap<usize, Ty>,
    phases: &'a [TilePhase<'code>],
}

unsafe extern "C" fn tile_frame_live(context: *const std::ffi::c_void, phase: usize) -> Span {
    let facts = unsafe { &*context.cast::<TileFacts<'_, '_>>() };
    Span::slice(&facts.phases[phase].live_in)
}

unsafe extern "C" fn tile_frame_scalar(context: *const std::ffi::c_void, key: PrivateSlot) -> Scalar {
    let facts = unsafe { &*context.cast::<TileFacts<'_, '_>>() };
    *key.scalar(facts.registers, facts.locals)
}

struct NativeFrame<'a> {
    result: EntryFrame,
    _tile_shared: dataflow::TileLayout,
    borrowed: std::marker::PhantomData<(&'a [Scalar], &'a [Tile])>,
}

impl<'a> NativeFrame<'a> {
    fn prepare(
        code: &[Inst], registers: &'a [Scalar], locals: &std::collections::BTreeMap<usize, Ty>,
        live: &mut PrivateSlots, tiles: &'a [Tile], workgroup: u32, mut shared: dataflow::TileLayout,
        produce: impl FnOnce(EntryFrameSource) -> EntryFrame,
    ) -> Self {
        let mut types = locals.values();
        let empty = PrivateSlots::default();
        let request = GraphRequest {
            code: Span::slice(code), registers: Span::slice(registers),
            local_slots: locals.last_key_value().map_or(0, |(&end, _)| end),
            locals: std::ptr::from_mut(&mut types).cast(), live, empty: &empty,
        };
        let source = EntryFrameSource {
            request: &request,
            graph: GraphHost { ir: dataflow::HOST, next_local: next_graph_local },
            locals: std::ptr::from_ref(locals).cast(), local_layout,
            tiles: Span::slice(tiles), shared: Span::mutable(&mut shared), workgroup,
            buffer_bytes: BUFFER_BYTES, stride_field: BUFFER_STRIDE,
        };
        let result = produce(source);
        Self { result, _tile_shared: shared, borrowed: std::marker::PhantomData }
    }

    fn scalar(
        code: &[Inst], registers: &'a [Scalar], locals: &std::collections::BTreeMap<usize, Ty>,
        mut live: PrivateSlots, inputs: &[Reg], outputs: &[Reg],
    ) -> Self {
        Self::prepare(code, registers, locals, &mut live, &[], Stage::DEFAULT_WORKGROUP_WIDTH, Vec::new(),
            |source| unsafe { prepare_scalar_frame(source, Span::slice(inputs), Span::slice(outputs)) })
    }

    fn take_graph(&mut self) -> *mut std::ffi::c_void {
        std::mem::replace(&mut self.result.graph, std::ptr::null_mut())
    }
}

impl Drop for NativeFrame<'_> {
    fn drop(&mut self) {
        unsafe { release_entry_frame(self.result) };
    }
}

struct Emitter<'a> {
    tile_reads: Span,
    code: Vec<u8>,
    unwind: Vec<UnwindOperation>,
    prolog: u8,
    probe: usize,
    relocations: Vec<Relocation>,
    calls: Vec<Option<usize>>,
    operation_ranges: Vec<super::OperationRange>,
    function_abi: Option<super::FunctionAbi>,
    literals: LiteralUses,
    range_origin: OperationOrigin,
    buffer_count: usize,
    textures: &'a [TextureBinding],
    frame: NativeFrame<'a>,
}
impl<'a> Emitter<'a> {
    fn entry(frame: NativeFrame<'a>, function_abi: Option<super::FunctionAbi>,
        textures: &'a [TextureBinding], buffer_count: usize) -> Self {
        Self {
            code: Vec::new(), relocations: Vec::new(), calls: Vec::new(),
            unwind: Vec::new(), prolog: 0, probe: 0, literals: LiteralUses::default(),
            operation_ranges: Vec::new(), function_abi, frame,
            tile_reads: Span::EMPTY, range_origin: OperationOrigin::default(), buffer_count, textures,
        }
    }

    // Literal bytes belong to this code image, after all returning instructions
    // and any local helpers. Their references move with the same image.
    fn finish(mut self, stack_bytes: u32) -> NativeCode {
        let mut output = NativeLeaf { bytes: std::mem::take(&mut self.code), ..NativeLeaf::default() };
        let facts = unsafe {
            finish_tail(output.bytes.len(), stack_bytes, self.probe, &self.literals, Span::slice(&self.unwind),
                self.prolog, std::ptr::from_mut(&mut output),
                TailHost { reserve: reserve_tail, references: TAIL_REFERENCE_HOST })
        };
        unsafe {
            output.complete(facts, self.relocations, self.calls, super::CodeSources::Emitted {
                operation_ranges: Some(self.operation_ranges), function_abi: self.function_abi,
            })
        }
    }
    fn reserve_frame(&mut self, code_bytes: usize, operations: usize) -> FrameOutput {
        self.code.reserve(code_bytes);
        self.unwind.reserve(operations);
        FrameOutput {
            code: self.code.as_mut_ptr(), operations: self.unwind.as_mut_ptr(),
        }
    }
    unsafe fn publish_frame(&mut self, entry: FrameEntry) {
        unsafe {
            self.code.set_len(entry.length);
            self.unwind.set_len(entry.operations);
        }
        self.probe = entry.probe_field;
        self.prolog = entry.prolog;
    }
    fn bytes(&mut self, b: &[u8]) {
        self.code.extend_from_slice(b);
    }
    fn abi_range(&mut self, start: usize, kind: super::AbiRangeKind) {
        self.record_abi_range(start..self.code.len(), kind);
    }
    fn record_abi_range(&mut self, range: std::ops::Range<usize>, kind: super::AbiRangeKind) {
        if let Some(abi) = &mut self.function_abi {
            abi.ranges.push(super::AbiRange { start: range.start, end: range.end, kind });
        }
    }
    fn parallel_abi_range(&mut self, range: std::ops::Range<usize>, part: super::ParallelRangePart) {
        self.record_abi_range(range, super::AbiRangeKind::ParallelRange { part, origin: self.range_origin.clone() });
    }
}
/// 所有范围共用RangeEntry：buffers、uniforms、end、begin、output，返回执行状态。
/// 算法输出（包括计数）只写第五参数，map及无摘要续阶段不读取该指针。
#[repr(C)]
struct MapRangeInput {
    code: Span,
    inputs: Span,
    phase_count: usize,
    binding: usize,
    word: u32,
    selected: u32,
    tile_scope: u32,
    storage: FrameSaveLayout,
    data_end: u64,
}

#[repr(C)]
struct MapEntrySource {
    graph: MapRangeSlot,
    scalar: ColorLayout,
    strides: Span,
    written: Span,
}

#[repr(C)]
pub(super) struct NativeCodeBuffer { image: *mut u8, end: usize }

impl NativeCodeBuffer {
    fn reserve(code: &mut Vec<u8>, count: usize) -> Self {
        code.reserve(count);
        Self { image: code.as_mut_ptr(), end: code.len() }
    }
}

#[repr(C)]
struct TilePhaseView { code: Span, step: Node, live_in: Span, saved: Span }

type MapRangeSlot = *mut std::ffi::c_void;

#[repr(C)]
struct RangeBodyProduct {
    stack_bytes: u32,
    status: ScalarBodyStatus,
    oversized: u32,
}

impl RangeBodyProduct {
    fn finish(self, emitter: Emitter<'_>, oversized: &'static str) -> Result<NativeCode, &'static str> {
        if self.oversized != 0 {
            return Err(oversized);
        }
        self.status.result()?;
        Ok(emitter.finish(self.stack_bytes))
    }
}

#[repr(C)]
struct MapRangeHost {
    emitter: MapRangeSlot,
    plan: *const std::ffi::c_void,
    frame: RangeFrameHost,
    scalar: ScalarHost,
    phase: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> TilePhaseView,
}

const RANGE_FRAME_HOST: RangeFrameHost = RangeFrameHost {
    reserve: reserve_range_frame,
    publish: publish_range_frame,
};

unsafe extern "C" fn reserve_range_frame(slot: MapRangeSlot, code_bytes: usize, operations: usize) -> FrameOutput {
    unsafe { &mut *slot.cast::<Emitter<'_>>() }.reserve_frame(code_bytes, operations)
}

unsafe extern "C" fn publish_range_frame(slot: MapRangeSlot, entry: FrameEntry) {
    unsafe { (&mut *slot.cast::<Emitter<'_>>()).publish_frame(entry) };
}

impl Emitter<'_> {
    pub(super) fn reserve_native_code(&mut self, count: usize) -> NativeCodeBuffer {
        NativeCodeBuffer::reserve(&mut self.code, count)
    }

    pub(super) unsafe fn commit_native_code(&mut self, end: usize) {
        unsafe { self.code.set_len(end) };
    }
}

unsafe extern "C" fn map_range_phase(plan: *const std::ffi::c_void, index: usize) -> TilePhaseView {
    let phases = unsafe { &*plan.cast::<Vec<TilePhase<'_>>>() };
    let phase = &phases[index];
    TilePhaseView {
        code: Span::slice(phase.code),
        step: phase.step.map_or(Node::EMPTY, Node::instruction),
        live_in: Span::slice(&phase.live_in),
        saved: Span::slice(&phase.saved),
    }
}

fn emit_map(
    program: &Program, index: usize, inputs: &crate::ir::dataflow::InputFragments,
    reads: &[crate::ir::dataflow::TileUse], layout: crate::ir::dataflow::TileLayout,
) -> Result<NativeCode, &'static str> {
    let stage = &program.stages[index];
    let (code, registers) = reads::place(&stage.code, &stage.registers, &stage.writes);
    let tile_width = stage.tile_workgroup_width_for(&code);
    let tile_scope = tile_width.is_some();
    let workgroup = tile_width.unwrap_or(Stage::DEFAULT_WORKGROUP_WIDTH);
    let phases = if tile_scope { TilePhase::from_code(&code) } else { Vec::new() };
    let mut live = PrivateSlots::default();
    let facts = TileFacts { registers: &registers, locals: &stage.locals, phases: &phases };
    let frame = NativeFrame::prepare(&code, &registers, &stage.locals, &mut live, &stage.tiles, workgroup, layout,
        |source| unsafe {
            prepare_map_frame(source, u32::from(tile_scope), TileEntryPhases {
                count: phases.len(), context: std::ptr::from_ref(&facts).cast(),
                live: tile_frame_live, scalar: tile_frame_scalar,
            })
        });
    let mut e = Emitter {
        tile_reads: Span::slice(reads),
        unwind: Vec::new(),
        prolog: 0,
        probe: 0,
        code: Vec::new(),
        relocations: Vec::new(),
        calls: Vec::new(),
        operation_ranges: Vec::new(),
        function_abi: Some(super::FunctionAbi { definition: None, instance: None, ranges: Vec::new() }),
        literals: LiteralUses::default(),
        range_origin: OperationOrigin {
            source_site: stage.operation_source.clone(),
            generated_origin: stage.generated_origin.clone(),
        },
        buffer_count: program.buffers.len(),
        textures: &program.textures,
        frame,
    };
    let (binding, word, selected) = stage.selection.map_or((0, 0, 0), |selection| {
        (selection.binding, selection.word, 1)
    });
    let input = MapRangeInput {
        code: Span::slice(&code),
        inputs: Span::slice(inputs),
        phase_count: phases.len(),
        binding, word, selected, tile_scope: u32::from(tile_scope),
        storage: e.frame.result.storage, data_end: e.frame.result.data_end,
    };
    let graph = e.frame.take_graph();
    let emitter = std::ptr::from_mut(&mut e).cast();
    let emitted = unsafe {
        emit_map_entry(input, MapRangeHost {
            emitter,
            plan: std::ptr::from_ref(&phases).cast(),
            frame: RANGE_FRAME_HOST,
            scalar: ScalarHost::new(emitter),
            phase: map_range_phase,
        }, MapEntrySource {
            graph,
            scalar: e.frame.result.scalar,
            strides: Span::field(&program.buffers, |buffer| &buffer.stride),
            written: Span::slice(&stage.writes),
        })
    };
    emitted.finish(e, "原生 tile 栈帧超过 x64 范围函数 ABI")
}
