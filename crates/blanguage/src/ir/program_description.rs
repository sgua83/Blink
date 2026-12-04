use super::{tile, Access, InstKind, Program, Target, TileSource};
use std::{collections::BTreeSet, ffi::c_void, fmt, ptr, slice, str};

#[repr(C)]
struct Text {
    data: *const u8,
    length: usize,
}

impl From<&str> for Text {
    fn from(value: &str) -> Self {
        Self { data: value.as_ptr(), length: value.len() }
    }
}

#[repr(C)]
struct Numbers {
    data: *const usize,
    count: usize,
}

impl From<&[usize]> for Numbers {
    fn from(values: &[usize]) -> Self {
        Self { data: values.as_ptr(), count: values.len() }
    }
}

#[derive(Clone, Copy)]
#[repr(C)]
struct Sink {
    context: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

impl Sink {
    fn for_string(output: &mut String) -> Self {
        Self { context: ptr::from_mut(output).cast(), append }
    }
}

impl fmt::Write for Sink {
    fn write_str(&mut self, value: &str) -> fmt::Result {
        unsafe { (self.append)(self.context, value.as_ptr(), value.len()); }
        Ok(())
    }
}

#[repr(C)]
struct Header {
    name: Text,
    source_stages: usize,
    stages: usize,
    buffers: usize,
    uniforms: usize,
    accelerations: usize,
    textures: usize,
    requirements: usize,
    guarantees: usize,
    target: Target,
    uniform_bytes: u32,
    subgroup: u32,
}

#[repr(C)]
struct Buffer {
    name: Text,
    type_name: Text,
    fields: usize,
    access: Access,
    stride: u32,
    count: u32,
    fixed_count: u32,
}

#[repr(C)]
struct Field {
    name: Text,
    type_name: Text,
    offset: u32,
}

#[repr(C)]
struct Texture {
    name: Text,
    dimension: Text,
    format: Text,
    count: u32,
    fixed_count: u32,
    access: Access,
}

#[repr(C)]
struct Relation {
    domain: Text,
    counter: Text,
    offset: u32,
    bytes: u32,
    word: u32,
}

#[repr(C)]
#[derive(Default)]
struct Index {
    binding: usize,
    word: u32,
    present: u32,
}

impl Index {
    fn new(binding: usize, word: u32) -> Self {
        Self { binding, word, present: 1 }
    }
}

#[repr(C)]
struct Stage {
    domain: Text,
    reads: Numbers,
    writes: Numbers,
    registers: usize,
    locals: usize,
    prefix: Index,
    selection: Index,
}

#[repr(C)]
struct TileGroup {
    shared_values: usize,
    phases: usize,
    bytes: u64,
    scratch: u64,
    width: u32,
}

#[repr(C)]
struct Tile {
    binding: Text,
    type_name: Text,
    index: usize,
    word: u32,
    from_input: u32,
}

#[repr(C)]
struct Source {
    context: *const c_void,
    header: unsafe extern "C" fn(*const c_void) -> Header,
    buffer: unsafe extern "C" fn(*const c_void, usize) -> Buffer,
    field: unsafe extern "C" fn(*const c_void, usize, usize) -> Field,
    uniform: unsafe extern "C" fn(*const c_void, usize) -> Field,
    acceleration: unsafe extern "C" fn(*const c_void, usize) -> Text,
    texture: unsafe extern "C" fn(*const c_void, usize) -> Texture,
    relation: unsafe extern "C" fn(*const c_void, u32, usize) -> Relation,
    stage: unsafe extern "C" fn(*const c_void, usize) -> Stage,
    operation: unsafe extern "C" fn(*const c_void, usize, Sink),
    tiles: unsafe extern "C" fn(*const c_void, usize, Sink),
}

unsafe extern "C" {
    #[link_name = "bootstrap.program_description::describe_program"]
    fn describe_program(source: Source, sink: Sink);
    #[link_name = "bootstrap.program_description::describe_tile_group"]
    fn describe_tile_group(sink: Sink, group: TileGroup);
    #[link_name = "bootstrap.program_description::describe_tile"]
    fn describe_tile(sink: Sink, tile: Tile);
}

pub(super) fn describe(program: &Program) -> String {
    let source = Source {
        context: ptr::from_ref(program).cast(),
        header,
        buffer,
        field,
        uniform,
        acceleration,
        texture,
        relation,
        stage,
        operation,
        tiles,
    };
    let mut output = String::new();
    unsafe { describe_program(source, Sink::for_string(&mut output)); }
    output
}

unsafe extern "C" fn append(output: *mut c_void, bytes: *const u8, length: usize) {
    // All pieces come from B's UTF-8 literals, formatted ASCII, or borrowed Rust strings.
    let text = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(bytes, length)) };
    unsafe { &mut *output.cast::<String>() }.push_str(text);
}

unsafe extern "C" fn header(program: *const c_void) -> Header {
    let program = unsafe { &*program.cast::<Program>() };
    let capabilities = program.subgroup_capabilities();
    let subgroup = u32::from(capabilities.basic)
        | (u32::from(capabilities.vote) << 1)
        | (u32::from(capabilities.arithmetic) << 2)
        | (u32::from(capabilities.ballot) << 3)
        | (u32::from(capabilities.shuffle) << 4)
        | (u32::from(capabilities.shuffle_relative) << 5)
        | (u32::from(capabilities.extended_types) << 6);
    Header {
        name: program.name.as_str().into(),
        source_stages: program.source_stages,
        stages: program.stages.len(),
        buffers: program.buffers.len(),
        uniforms: program.uniforms.len(),
        accelerations: program.accelerations.len(),
        textures: program.textures.len(),
        requirements: program.prefix_requirements.len(),
        guarantees: program.prefix_guarantees.len(),
        target: program.target,
        uniform_bytes: program.uniform_bytes,
        subgroup,
    }
}

unsafe extern "C" fn buffer(program: *const c_void, index: usize) -> Buffer {
    let value = &unsafe { &*program.cast::<Program>() }.buffers[index];
    Buffer {
        name: value.name.as_str().into(),
        type_name: value.ty.name.as_str().into(),
        fields: value.ty.fields.len(),
        access: value.access,
        stride: value.stride,
        count: value.count.unwrap_or_default(),
        fixed_count: u32::from(value.count.is_some()),
    }
}

unsafe extern "C" fn field(program: *const c_void, index: usize, field: usize) -> Field {
    let value = &unsafe { &*program.cast::<Program>() }.buffers[index];
    let (name, offset, ty) = &value.ty.fields[field];
    Field { name: name.as_str().into(), type_name: ty.name.as_str().into(), offset: *offset }
}

unsafe extern "C" fn uniform(program: *const c_void, index: usize) -> Field {
    let value = &unsafe { &*program.cast::<Program>() }.uniforms[index];
    Field { name: value.name.as_str().into(), type_name: value.ty.name.as_str().into(), offset: value.offset }
}

unsafe extern "C" fn acceleration(program: *const c_void, index: usize) -> Text {
    unsafe { &*program.cast::<Program>() }.accelerations[index].as_str().into()
}

unsafe extern "C" fn texture(program: *const c_void, index: usize) -> Texture {
    let value = &unsafe { &*program.cast::<Program>() }.textures[index];
    Texture {
        name: value.name.as_str().into(),
        dimension: value.dimension().name().into(),
        format: value.format.map_or("", |format| format.name()).into(),
        access: if value.writable() { Access::Write } else { Access::Read },
        count: value.count.unwrap_or_default(),
        fixed_count: u32::from(value.count.is_some()),
    }
}

unsafe extern "C" fn relation(program: *const c_void, guarantee: u32, index: usize) -> Relation {
    let program = unsafe { &*program.cast::<Program>() };
    let values = if guarantee == 0 { &program.prefix_requirements } else { &program.prefix_guarantees };
    let value = &values[index];
    let (offset, bytes) = value.domain_layout(&program.buffers);
    Relation {
        domain: program.buffers[value.domain].name.as_str().into(),
        counter: program.buffers[value.count.binding].name.as_str().into(),
        offset,
        bytes,
        word: value.count.word,
    }
}

unsafe extern "C" fn stage(program: *const c_void, index: usize) -> Stage {
    let program = unsafe { &*program.cast::<Program>() };
    let value = &program.stages[index];
    Stage {
        domain: program.buffers[value.domain].name.as_str().into(),
        reads: value.reads.as_slice().into(),
        writes: value.writes.as_slice().into(),
        registers: value.registers.len(),
        locals: value.locals.len(),
        prefix: value.prefix.map_or_else(Index::default, |prefix| Index::new(prefix.binding, prefix.word)),
        selection: value.selection.map_or_else(Index::default, |selection| Index::new(selection.binding, selection.word)),
    }
}

unsafe extern "C" fn operation(program: *const c_void, index: usize, mut output: Sink) {
    use fmt::Write;
    // The original IR owns the detailed Debug representation of collective definitions.
    write!(output, "{:?}", unsafe { &*program.cast::<Program>() }.stages[index].operation).unwrap();
}

unsafe extern "C" fn tiles(program: *const c_void, index: usize, output: Sink) {
    let program = unsafe { &*program.cast::<Program>() };
    let stage = &program.stages[index];
    let mut used = BTreeSet::new();
    if !tile::inspect_tile_uses(&stage.code, !stage.tiles.is_empty(), Some(&mut used)) {
        return;
    }
    let width = stage.tiles[0].width;
    let scratch = stage.tile_scratch_bytes_for(width);
    let phases = stage.code.iter().filter(|inst| matches!(&inst.kind,
        InstKind::TilePublish(_) | InstKind::TileCollective(_) | InstKind::TileBarrier)).count() + 1;
    unsafe { describe_tile_group(output, TileGroup {
        shared_values: used.len(), phases, bytes: stage.tile_data_bytes_for(width) + scratch, scratch, width,
    }); }
    for index in used {
        let value = &stage.tiles[index];
        let (binding, word, from_input) = match value.source {
            TileSource::Input { binding, word } => (program.buffers[binding].name.as_str(), word, 1),
            TileSource::Published => ("", 0, 0),
        };
        unsafe { describe_tile(output, Tile {
            binding: binding.into(), type_name: value.ty.name.as_str().into(), index, word, from_input,
        }); }
    }
}
