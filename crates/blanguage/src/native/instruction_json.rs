use super::DecodeError;
use iced_x86::{
    ConstantOffsets, Decoder, DecoderOptions, Instruction, InstructionInfo, InstructionInfoFactory,
    MemorySize, OpKind, Register,
};
use std::{ffi::c_void, fmt, fmt::Write, ptr, slice, str};

#[repr(C)]
pub(crate) struct Sink {
    context: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

impl Sink {
    pub(crate) fn borrowed(context: *mut c_void, append: unsafe extern "C" fn(*mut c_void, *const u8, usize)) -> Self {
        Self { context, append }
    }

    pub(in crate::native) fn string(output: &mut String) -> Self {
        Self { context: ptr::from_mut(output).cast(), append: append_string }
    }

    pub(in crate::native) fn append(&self, text: &str) {
        unsafe { (self.append)(self.context, text.as_ptr(), text.len()); }
    }
}

unsafe extern "C" fn append_string(output: *mut c_void, bytes: *const u8, length: usize) {
    // The B encoder emits ASCII or entire UTF-8 spans borrowed from the decoder.
    let fragment = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(bytes, length)) };
    unsafe { &mut *output.cast::<String>() }.push_str(fragment);
}

#[repr(C)]
struct Bytes {
    data: *const u8,
    length: usize,
}

impl Bytes {
    fn new(bytes: &[u8]) -> Self {
        Self { data: bytes.as_ptr(), length: bytes.len() }
    }
}

#[repr(C)]
struct Header {
    bytes: Bytes,
    code: Bytes,
    mnemonic: Bytes,
    encoding: Bytes,
    flow: Bytes,
    offset: usize,
    ip: u64,
    next_ip: u64,
    operands: u32,
}

#[repr(C)]
struct NamedSize {
    name: Bytes,
    bytes: usize,
}

impl NamedSize {
    fn absent() -> Self {
        Self { name: Bytes::new(&[]), bytes: 0 }
    }
}

#[repr(u32)]
enum OperandKind {
    Register,
    Near,
    Far,
    Immediate,
    Memory,
}

#[repr(C)]
struct Operand {
    name: Bytes,
    register: NamedSize,
    bits: u64,
    selector: u32,
    kind: OperandKind,
}

#[repr(C)]
struct Memory {
    segment: NamedSize,
    base: NamedSize,
    index: NamedSize,
    size: NamedSize,
    displacement: u64,
    scale: u32,
    ip_relative: u32,
}

#[repr(C)]
struct MemoryUse {
    access: Bytes,
    address_size: Bytes,
    vsib: u32,
}

#[repr(C)]
struct RegisterUse {
    register: NamedSize,
    access: Bytes,
}

#[repr(C)]
struct Constant {
    offset: usize,
    bytes: Bytes,
}

impl Constant {
    fn new(raw: &[u8], offset: usize, size: usize) -> Self {
        let bytes = if size == 0 { &[] } else { &raw[offset..offset + size] };
        Self { offset, bytes: Bytes::new(bytes) }
    }
}

#[repr(C)]
struct Constants {
    displacement: Constant,
    immediate: Constant,
    immediate2: Constant,
}

#[repr(C)]
struct Modifiers {
    segment: NamedSize,
    op_mask: NamedSize,
    rounding: Bytes,
    prefixes: u32,
    vector: u32,
}

#[repr(C)]
struct Effects {
    registers: usize,
    memory: usize,
    read_flags: u32,
    written_flags: u32,
    cleared_flags: u32,
    set_flags: u32,
    undefined_flags: u32,
}

#[repr(C)]
struct View {
    context: *mut c_void,
    header: unsafe extern "C" fn(*mut c_void) -> Header,
    operand: unsafe extern "C" fn(*mut c_void, u32) -> Operand,
    operand_memory: unsafe extern "C" fn(*mut c_void, u32) -> Memory,
    operand_access: unsafe extern "C" fn(*mut c_void, u32) -> Bytes,
    constants: unsafe extern "C" fn(*mut c_void) -> Constants,
    modifiers: unsafe extern "C" fn(*mut c_void) -> Modifiers,
    effects: unsafe extern "C" fn(*mut c_void) -> Effects,
    used_register: unsafe extern "C" fn(*mut c_void, usize) -> RegisterUse,
    used_memory: unsafe extern "C" fn(*mut c_void, usize) -> Memory,
    memory_use: unsafe extern "C" fn(*mut c_void, usize) -> MemoryUse,
}

#[repr(u32)]
enum Step {
    End,
    Instruction,
    DecodeFailed,
}

#[repr(u32)]
#[expect(dead_code, reason = "the B writer supplies the ABI discriminants")]
enum Encoding {
    Ready,
    DecodeFailed,
    NoMemory,
}

unsafe extern "C" {
    #[link_name = "bootstrap.artifact_encoding::write_x64_instruction"]
    fn write_instruction(view: View, ordinal: usize, sink: Sink);
    #[link_name = "bootstrap.artifact_encoding::write_x64_instructions"]
    fn write_instructions(context: *mut c_void, next: unsafe extern "C" fn(*mut c_void, Sink, usize) -> Step,
        ip: u64, bytes: usize, sink: Sink) -> Encoding;
}

struct Stream<'a> {
    raw: &'a [u8],
    decoder: Decoder<'a>,
    factory: InstructionInfoFactory,
    names: [String; 4],
    error: Option<DecodeError>,
}

struct Row<'a> {
    raw: &'a [u8],
    offset: usize,
    instruction: &'a Instruction,
    offsets: ConstantOffsets,
    info: &'a InstructionInfo,
    names: &'a mut [String; 4],
}

pub(crate) fn emit(raw: &[u8], ip: u64, sink: Sink) -> Result<(), DecodeError> {
    let mut stream = Stream {
        raw,
        decoder: Decoder::with_ip(64, raw, ip, DecoderOptions::NONE),
        factory: InstructionInfoFactory::new(),
        names: Default::default(),
        error: None,
    };
    let result = unsafe { write_instructions(ptr::from_mut(&mut stream).cast(), next, ip, raw.len(), sink) };
    match result {
        Encoding::Ready => Ok(()),
        Encoding::DecodeFailed => Err(stream.error.expect("decoder supplied the failed instruction")),
        Encoding::NoMemory => Err(DecodeError { offset: stream.decoder.position(), ip: stream.decoder.ip(),
            reason: "could not allocate the x64 instruction observation".into() }),
    }
}

unsafe extern "C" fn next(context: *mut c_void, sink: Sink, ordinal: usize) -> Step {
    let stream = unsafe { &mut *context.cast::<Stream<'_>>() };
    if !stream.decoder.can_decode() {
        return Step::End;
    }
    let offset = stream.decoder.position();
    let instruction = stream.decoder.decode();
    if instruction.is_invalid() {
        stream.error = Some(DecodeError { offset, ip: instruction.ip(), reason: format!("{:?}", stream.decoder.last_error()) });
        return Step::DecodeFailed;
    }
    let mut row = Row {
        raw: &stream.raw[offset..stream.decoder.position()],
        offset,
        instruction: &instruction,
        offsets: stream.decoder.get_constant_offsets(&instruction),
        info: stream.factory.info(&instruction),
        names: &mut stream.names,
    };
    let view = View {
        context: ptr::from_mut(&mut row).cast(),
        header,
        operand,
        operand_memory,
        operand_access,
        constants,
        modifiers,
        effects,
        used_register,
        used_memory,
        memory_use,
    };
    unsafe { write_instruction(view, ordinal, sink) };
    Step::Instruction
}

fn name(storage: &mut String, value: impl fmt::Debug) -> Bytes {
    storage.clear();
    write!(storage, "{value:?}").unwrap();
    Bytes::new(storage.as_bytes())
}

fn register(storage: &mut String, value: Register) -> NamedSize {
    if value == Register::None {
        NamedSize::absent()
    } else {
        NamedSize { name: name(storage, value), bytes: value.size() }
    }
}

fn memory(storage: &mut [String; 4], segment: Register, base: Register, index: Register, size: MemorySize,
    displacement: u64, scale: u32, ip_relative: bool) -> Memory {
    Memory {
        segment: register(&mut storage[0], segment),
        base: register(&mut storage[1], base),
        index: register(&mut storage[2], index),
        size: NamedSize { name: name(&mut storage[3], size), bytes: size.size() },
        displacement,
        scale,
        ip_relative: u32::from(ip_relative),
    }
}

unsafe extern "C" fn header(context: *mut c_void) -> Header {
    let row = unsafe { &mut *context.cast::<Row<'_>>() };
    let instruction = row.instruction;
    Header {
        bytes: Bytes::new(row.raw),
        code: name(&mut row.names[0], instruction.code()),
        mnemonic: name(&mut row.names[1], instruction.mnemonic()),
        encoding: name(&mut row.names[2], instruction.encoding()),
        flow: name(&mut row.names[3], instruction.flow_control()),
        offset: row.offset,
        ip: instruction.ip(),
        next_ip: instruction.next_ip(),
        operands: instruction.op_count(),
    }
}

unsafe extern "C" fn operand(context: *mut c_void, index: u32) -> Operand {
    let row = unsafe { &mut *context.cast::<Row<'_>>() };
    let instruction = row.instruction;
    let kind = instruction.op_kind(index);
    let mut value = Operand { name: name(&mut row.names[0], kind), register: NamedSize::absent(), bits: 0,
        selector: 0, kind: OperandKind::Memory };
    value.kind = match kind {
        OpKind::Register => {
            value.register = register(&mut row.names[1], instruction.op_register(index));
            OperandKind::Register
        }
        OpKind::NearBranch16 | OpKind::NearBranch32 | OpKind::NearBranch64 => {
            value.bits = instruction.near_branch_target();
            OperandKind::Near
        }
        OpKind::FarBranch16 | OpKind::FarBranch32 => {
            value.selector = u32::from(instruction.far_branch_selector());
            value.bits = if kind == OpKind::FarBranch16 { u64::from(instruction.far_branch16()) }
                else { u64::from(instruction.far_branch32()) };
            OperandKind::Far
        }
        OpKind::Immediate8 | OpKind::Immediate8_2nd | OpKind::Immediate16 | OpKind::Immediate32 | OpKind::Immediate64
        | OpKind::Immediate8to16 | OpKind::Immediate8to32 | OpKind::Immediate8to64 | OpKind::Immediate32to64 => {
            value.bits = instruction.immediate(index);
            OperandKind::Immediate
        }
        OpKind::Memory | OpKind::MemorySegSI | OpKind::MemorySegESI | OpKind::MemorySegRSI
        | OpKind::MemorySegDI | OpKind::MemorySegEDI | OpKind::MemorySegRDI
        | OpKind::MemoryESDI | OpKind::MemoryESEDI | OpKind::MemoryESRDI => OperandKind::Memory,
    };
    value
}

unsafe extern "C" fn operand_memory(context: *mut c_void, index: u32) -> Memory {
    let row = unsafe { &mut *context.cast::<Row<'_>>() };
    let instruction = row.instruction;
    let kind = instruction.op_kind(index);
    let (base, segment) = match kind {
        OpKind::MemorySegSI => (Register::SI, instruction.memory_segment()),
        OpKind::MemorySegESI => (Register::ESI, instruction.memory_segment()),
        OpKind::MemorySegRSI => (Register::RSI, instruction.memory_segment()),
        OpKind::MemorySegDI => (Register::DI, instruction.memory_segment()),
        OpKind::MemorySegEDI => (Register::EDI, instruction.memory_segment()),
        OpKind::MemorySegRDI => (Register::RDI, instruction.memory_segment()),
        OpKind::MemoryESDI => (Register::DI, Register::ES),
        OpKind::MemoryESEDI => (Register::EDI, Register::ES),
        OpKind::MemoryESRDI => (Register::RDI, Register::ES),
        _ => (instruction.memory_base(), instruction.memory_segment()),
    };
    let explicit = kind == OpKind::Memory;
    let ip_relative = explicit && instruction.is_ip_rel_memory_operand();
    let displacement = if ip_relative { instruction.ip_rel_memory_address() }
        else if explicit { instruction.memory_displacement64() }
        else { 0 };
    memory(row.names, segment, base, if explicit { instruction.memory_index() } else { Register::None },
        instruction.memory_size(), displacement, if explicit { instruction.memory_index_scale() } else { 1 }, ip_relative)
}

unsafe extern "C" fn operand_access(context: *mut c_void, index: u32) -> Bytes {
    let row = unsafe { &mut *context.cast::<Row<'_>>() };
    name(&mut row.names[0], row.info.op_access(index))
}

unsafe extern "C" fn constants(context: *mut c_void) -> Constants {
    let row = unsafe { &*context.cast::<Row<'_>>() };
    let offsets = row.offsets;
    Constants {
        displacement: Constant::new(row.raw, offsets.displacement_offset(), offsets.displacement_size()),
        immediate: Constant::new(row.raw, offsets.immediate_offset(), offsets.immediate_size()),
        immediate2: Constant::new(row.raw, offsets.immediate_offset2(), offsets.immediate_size2()),
    }
}

unsafe extern "C" fn modifiers(context: *mut c_void) -> Modifiers {
    let row = unsafe { &mut *context.cast::<Row<'_>>() };
    let instruction = row.instruction;
    Modifiers {
        segment: register(&mut row.names[0], instruction.segment_prefix()),
        op_mask: register(&mut row.names[1], instruction.op_mask()),
        rounding: name(&mut row.names[2], instruction.rounding_control()),
        prefixes: u32::from(instruction.has_lock_prefix())
            | (u32::from(instruction.has_rep_prefix()) << 1)
            | (u32::from(instruction.has_repne_prefix()) << 2)
            | (u32::from(instruction.has_xacquire_prefix()) << 3)
            | (u32::from(instruction.has_xrelease_prefix()) << 4),
        vector: u32::from(instruction.zeroing_masking())
            | (u32::from(instruction.is_broadcast()) << 1)
            | (u32::from(instruction.suppress_all_exceptions()) << 2),
    }
}

unsafe extern "C" fn effects(context: *mut c_void) -> Effects {
    let row = unsafe { &*context.cast::<Row<'_>>() };
    let instruction = row.instruction;
    Effects {
        registers: row.info.used_registers().len(),
        memory: row.info.used_memory().len(),
        read_flags: instruction.rflags_read(),
        written_flags: instruction.rflags_written(),
        cleared_flags: instruction.rflags_cleared(),
        set_flags: instruction.rflags_set(),
        undefined_flags: instruction.rflags_undefined(),
    }
}

unsafe extern "C" fn used_register(context: *mut c_void, index: usize) -> RegisterUse {
    let row = unsafe { &mut *context.cast::<Row<'_>>() };
    let value = row.info.used_registers()[index];
    RegisterUse {
        register: register(&mut row.names[0], value.register()),
        access: name(&mut row.names[1], value.access()),
    }
}

unsafe extern "C" fn used_memory(context: *mut c_void, index: usize) -> Memory {
    let row = unsafe { &mut *context.cast::<Row<'_>>() };
    let value = row.info.used_memory()[index];
    memory(row.names, value.segment(), value.base(), value.index(), value.memory_size(),
        value.displacement(), value.scale(), false)
}

unsafe extern "C" fn memory_use(context: *mut c_void, index: usize) -> MemoryUse {
    let row = unsafe { &mut *context.cast::<Row<'_>>() };
    let value = row.info.used_memory()[index];
    MemoryUse { access: name(&mut row.names[0], value.access()),
        address_size: name(&mut row.names[1], value.address_size()), vsib: value.vsib_size() }
}
