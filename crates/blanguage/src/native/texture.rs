//! CPU 采样降低为原生标量 IR；每次取样不调用宿主纹理函数。
use super::*;
use std::ffi::c_void;

pub(super) unsafe extern "C" fn descriptor_offset(context: *const c_void, binding: usize) -> u64 {
    let emitter = context.cast::<Emitter<'_>>();
    let textures = unsafe { (*emitter).textures };
    let buffers = unsafe { (*emitter).buffer_count };
    let preceding: usize = textures[..binding].iter().map(|binding| binding.elements() as usize).sum();
    (buffers + preceding) as u64 * u64::from(BUFFER_BYTES)
}

#[allow(dead_code)]
#[derive(Clone, Copy)]
#[repr(u32)]
enum SampleOp {
    Register, Constant, Cast, Bitcast, Select,
    IntegerAdd, IntegerSubtract, FloatAdd, FloatSubtract, Divide,
    Multiply, LessEqual, Equal, Less, GreaterEqual,
    NotEqual, ShiftRight, ShiftLeft, And, Or,
    Power, Minimum, Maximum, Floor, Format,
    AddressMode, Levels,
}

#[allow(dead_code)]
#[derive(Clone, Copy)]
#[repr(u32)]
enum SampleBlock {
    Output, FloatArm, FormatTest, ByteArm, PackedArm,
    FormatArm, PreviousArm, FormatChoice, SrgbArm, Empty,
}

#[allow(dead_code)]
#[repr(u32)]
enum SampleBlockAction { Append, Branch }

#[allow(dead_code)]
#[repr(u32)]
enum SampleReadKind { Size, Float, Byte, Word, Half }

#[repr(C)]
struct SampleRead {
    kind: SampleReadKind,
    block: SampleBlock,
    dimensions: u32,
    level: Reg,
    dst: Reg,
    coordinate: [Reg; 4],
    result: [Reg; 4],
}

#[repr(C)]
struct SampleInstruction {
    block: SampleBlock,
    op: SampleOp,
    dst: Reg,
    a: Reg,
    b: Reg,
    c: Reg,
    scalar: Scalar,
    fresh: u32,
}

#[repr(C)]
struct SampleHost {
    context: *mut c_void,
    instruction: unsafe extern "C" fn(*mut c_void, SampleInstruction),
    read_texture: unsafe extern "C" fn(*mut c_void, SampleRead),
    block: unsafe extern "C" fn(*mut c_void, SampleBlockAction, SampleBlock, SampleBlock, SampleBlock, Reg),
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::texture_sample_ir"]
    fn texture_sample_ir(coordinate: *const Reg, dimensions: u32, lod: Reg, result: *const Reg, first: usize, host: SampleHost);
}

struct Lower<'a> {
    registers: &'a mut Vec<Scalar>,
    origin: std::sync::Arc<GeneratedOrigin>,
    texture: TextureSource,
    blocks: [Vec<Inst>; SampleBlock::Empty as usize + 1],
}

impl Lower<'_> {
    fn emit(&mut self, block: SampleBlock, kind: InstKind) {
        self.blocks[block as usize].push(Inst::generated(kind, self.origin.clone()));
    }
}

unsafe extern "C" fn sample_instruction(context: *mut c_void, instruction: SampleInstruction) {
    let lower = unsafe { &mut *context.cast::<Lower<'_>>() };
    let SampleInstruction { block, op, dst, a, b, c, scalar, fresh } = instruction;
    if fresh != 0 {
        lower.registers.push(scalar);
    }
    let binary = |op| InstKind::Binary { dst, op, a, b };
    let compare = |op| binary(BinaryOp::Compare(op));
    let math = |op| InstKind::Math { dst, op, args: vec![a, b] };
    let texture = lower.texture;
    let kind = match op {
        SampleOp::Register => return,
        SampleOp::Constant => InstKind::Constant(dst, scalar, a as u64),
        SampleOp::Cast => InstKind::Cast { dst, src: a },
        SampleOp::Bitcast => InstKind::Unary { dst, op: UnaryOp::Bitcast, a },
        SampleOp::Select => InstKind::Select { dst, condition: a, a: b, b: c },
        SampleOp::IntegerAdd => binary(BinaryOp::IAdd),
        SampleOp::FloatAdd => binary(BinaryOp::FAdd),
        SampleOp::IntegerSubtract => binary(BinaryOp::ISub),
        SampleOp::FloatSubtract => binary(BinaryOp::FSub),
        SampleOp::Divide => binary(BinaryOp::FDiv),
        SampleOp::Multiply => binary(BinaryOp::FMul),
        SampleOp::LessEqual => compare(Comparison::LessEqual),
        SampleOp::Equal => compare(Comparison::Equal),
        SampleOp::Less => compare(Comparison::Less),
        SampleOp::GreaterEqual => compare(Comparison::GreaterEqual),
        SampleOp::NotEqual => compare(Comparison::NotEqual),
        SampleOp::ShiftRight => binary(BinaryOp::ShiftRightLogical),
        SampleOp::ShiftLeft => binary(BinaryOp::ShiftLeft),
        SampleOp::And => binary(BinaryOp::And),
        SampleOp::Or => binary(BinaryOp::Or),
        SampleOp::Power => math(MathOp::Pow),
        SampleOp::Minimum => math(MathOp::Min),
        SampleOp::Maximum => math(MathOp::Max),
        SampleOp::Floor => math(MathOp::Floor),
        SampleOp::Format => InstKind::TextureFormat { dst, texture },
        SampleOp::AddressMode => InstKind::TextureAddress { dst, texture },
        SampleOp::Levels => InstKind::TextureLevels { dst, texture },
    };
    lower.emit(block, kind);
}

unsafe extern "C" fn sample_read(context: *mut c_void, read: SampleRead) {
    let lower = unsafe { &mut *context.cast::<Lower<'_>>() };
    let count = read.dimensions as usize;
    let coordinate = || read.coordinate[..count].to_vec();
    let texture = lower.texture;
    let level = read.level;
    let width = match read.kind {
        SampleReadKind::Size => {
            lower.emit(read.block, InstKind::TextureSize { result: read.result[..count].to_vec(), texture, level });
            return;
        }
        SampleReadKind::Float => {
            lower.emit(read.block, InstKind::TextureFetch { result: read.result, texture, coordinate: coordinate(), level });
            return;
        }
        SampleReadKind::Byte => crate::ir::TextureReadWidth::Byte,
        SampleReadKind::Half => crate::ir::TextureReadWidth::Half,
        SampleReadKind::Word => crate::ir::TextureReadWidth::Word,
    };
    lower.registers.push(Scalar::U32);
    lower.emit(read.block, InstKind::TextureRead { dst: read.dst, texture, coordinate: coordinate(), level, width });
}

unsafe extern "C" fn sample_block(
    context: *mut c_void, action: SampleBlockAction, block: SampleBlock, first: SampleBlock, second: SampleBlock, condition: Reg,
) {
    let lower = unsafe { &mut *context.cast::<Lower<'_>>() };
    match action {
        SampleBlockAction::Append => {
            let source = std::mem::take(&mut lower.blocks[first as usize]);
            lower.blocks[block as usize].extend(source);
        }
        SampleBlockAction::Branch => {
            let yes = std::mem::take(&mut lower.blocks[first as usize]);
            let no = std::mem::take(&mut lower.blocks[second as usize]);
            lower.emit(block, InstKind::If { condition, yes, no });
        }
    }
}

pub(super) fn sample(
    registers: &mut Vec<Scalar>, texture: TextureSource, coordinate: &[Reg],
    lod: Reg, result: &[Reg; 4], source: OperationOrigin,
) -> Vec<Inst> {
    let origin = std::sync::Arc::new(GeneratedOrigin {
        reason: GenerationReason::CpuTextureSample,
        trigger: Some(GenerationAnchor::CpuTextureSample { sample: source }),
    });
    let first = registers.len();
    let mut lower = Lower {
        registers, origin, texture,
        blocks: std::array::from_fn(|_| Vec::new()),
    };
    let host = SampleHost {
        context: std::ptr::from_mut(&mut lower).cast(), instruction: sample_instruction,
        read_texture: sample_read, block: sample_block,
    };
    unsafe {
        texture_sample_ir(coordinate.as_ptr(), coordinate.len() as u32, lod, result.as_ptr(), first, host);
    }
    let [output, ..] = lower.blocks;
    output
}

