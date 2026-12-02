//! Explicit deployment export; original build inputs remain in the source artifact.
use std::path::Path;
type Error = Box<dyn std::error::Error>;
type Result<T> = std::result::Result<T, Error>;

pub fn export(source: &Path, output: &Path) -> Result<()> {
    let length = blanguage::build::write_execution_image(source, output)
        .map_err(|error| error as Box<dyn std::error::Error>)?;
    let mut result = String::from("{\"kind\":\"execution_image_export\",");
    crate::json::path(&mut result, "source_path", source);
    result.push(',');
    crate::json::path(&mut result, "output_path", output);
    result.push_str(&format!(",\"byte_length\":{}}}", length));
    println!("{result}");
    Ok(())
}

use blanguage::{
    Compiler,
    ast::Target,
    ir::{Operation, Program, interface_layout_json},
    native::{self, ContinuationCode, NativeCode, NativeSymbol, Relocation, StageCode},
    spirv::{self, ShaderCode, TerminalScan},
};
use std::{ffi::c_void, io, ptr, slice};

#[path = "native/relocation_view.rs"]
mod relocation_view;
use relocation_view::{RelocationRow, relocation};

type GpuImage<'a> = spirv::ProgramImage<&'a Program>;
type CpuImage<'a> = native::ProgramImage<&'a Program>;

#[repr(C)]
#[derive(Clone, Copy)]
struct Span {
    data: *const c_void,
    length: usize,
}

impl Span {
    fn new<T>(items: &[T]) -> Self {
        Self {
            data: items.as_ptr().cast(),
            length: items.len(),
        }
    }

    fn absent() -> Self {
        Self {
            data: ptr::null(),
            length: 0,
        }
    }

    fn words(items: Option<&[u32]>) -> Self {
        items.map_or_else(Self::absent, Self::new)
    }

    // The item type and lifetime are those of the original borrowed slice.
    unsafe fn as_slice<'a, T>(self) -> &'a [T] {
        unsafe { slice::from_raw_parts(self.data.cast(), self.length) }
    }
}

#[repr(C)]
struct GpuStage {
    main: Span,
    tail: Span,
    scan_add: Span,
    dispatch: Span,
    selector: Span,
    finish_name: Span,
    finish: Span,
    shared_bytes: u64,
}

#[repr(C)]
struct GpuAdditional {
    sort: Span,
    segmented_single_group: Span,
    terminal_root: Span,
    terminal_tail: Span,
}

#[repr(u32)]
enum CpuContinuation {
    None,
    ReductionTail,
    ScanAdd,
    CompactScatter,
    SegmentedFinish,
    Scan,
}

#[repr(C)]
struct CpuStage {
    main: *const NativeCode,
    continuation: CpuContinuation,
    first: *const NativeCode,
    second: *const NativeCode,
    custom_scan: bool,
    initialize: Span,
    histogram: *const NativeCode,
    scatter: *const NativeCode,
    gather: *const NativeCode,
}

// B selects the next payload and borrows its bytes during its synchronous write.
#[repr(u32)]
#[expect(dead_code, reason = "the B command module supplies the ABI discriminants")]
enum FileContent {
    Native,
    NativeJson,
    Layout,
    LayoutJson,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct OutputDirectory {
    data: *const u16,
    length: usize,
}

impl OutputDirectory {
    pub(crate) const MISSING: Self = Self { data: ptr::null(), length: 0 };

    pub(crate) fn new(units: &[u16]) -> Self {
        Self { data: units.as_ptr(), length: units.len() - 1 }
    }
}

#[repr(C)]
struct ExportPayload {
    bytes: Span,
    ready: u32,
}

#[repr(C)]
struct ExportHost {
    context: *mut c_void,
    directory: OutputDirectory,
    open_image: unsafe extern "C" fn(*mut c_void, Target) -> Span,
    close_image: unsafe extern "C" fn(*mut c_void),
    gpu_stage: unsafe extern "C" fn(*const c_void, usize) -> GpuStage,
    append_layout: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    gpu_additional: unsafe extern "C" fn(*const c_void, usize) -> GpuAdditional,
    gpu_sort_shader: unsafe extern "C" fn(Span, usize) -> Span,
    cpu_stage: unsafe extern "C" fn(*const c_void, usize) -> CpuStage,
    cpu_initializer: unsafe extern "C" fn(Span, usize) -> *const NativeCode,
    relocations: unsafe extern "C" fn(*const NativeCode) -> Span,
    relocation: unsafe extern "C" fn(*const Relocation, usize) -> RelocationRow,
    spirv_error: unsafe extern "C" fn(*mut c_void, u64, Span),
    render: unsafe extern "C" fn(*mut c_void, FileContent, Span) -> ExportPayload,
    io_error: unsafe extern "C" fn(*mut c_void, u32, u32),
}

unsafe extern "C" {
    #[link_name = "bootstrap.cli::export_program"]
    fn export_program(
        target: Target,
        name: Span,
        ordinal: usize,
        host: ExportHost,
    );
}

struct Export<'a> {
    compiler: &'a Compiler,
    program: &'a Program,
    layout: String,
    image: *mut Option<ExportedImage<'a>>,
    material: Vec<u8>,
    error: Option<Error>,
}

pub fn program(
    compiler: &Compiler,
    program: &Program,
    directory: OutputDirectory,
    ordinal: usize,
    layout: String,
) -> Result<()> {
    let name = program.name().as_bytes();
    let mut image = None;
    let mut export = Export {
        compiler,
        program,
        layout,
        image: ptr::from_mut(&mut image),
        material: Vec::new(),
        error: None,
    };
    // B only borrows these objects synchronously. The image outlives every
    // shader and machine code borrow and is released before the next target.
    unsafe {
        export_program(
            program.target(),
            Span::new(name),
            ordinal,
            host(ptr::from_mut(&mut export).cast(), directory),
        );
    }
    export.error.map_or(Ok(()), Err)
}

fn host(context: *mut c_void, directory: OutputDirectory) -> ExportHost {
    ExportHost {
        context,
        directory,
        open_image,
        close_image,
        gpu_stage,
        append_layout,
        gpu_additional,
        gpu_sort_shader,
        cpu_stage,
        cpu_initializer,
        relocations,
        relocation,
        spirv_error,
        render,
        io_error,
    }
}

enum ExportedImage<'a> { Gpu(GpuImage<'a>), Cpu(CpuImage<'a>) }

unsafe extern "C" fn open_image(context: *mut c_void, target: Target) -> Span {
    let export = unsafe { &mut *context.cast::<Export>() };
    let image = match target {
        Target::Gpu => export.compiler.spirv(export.program).map(ExportedImage::Gpu),
        Target::Cpu => export.compiler.native(export.program).map(ExportedImage::Cpu),
        Target::Compute => unreachable!("the export owner requests one concrete target"),
    };
    match image {
        Ok(image) => match unsafe { &mut *export.image }.insert(image) {
            ExportedImage::Gpu(image) => Span { data: ptr::from_ref(image).cast(), length: image.stages().len() },
            ExportedImage::Cpu(image) => Span { data: ptr::from_ref(image).cast(), length: image.stages().len() },
        },
        Err(error) => {
            export.error = Some(io::Error::other(error).into());
            Span::absent()
        }
    }
}

unsafe extern "C" fn close_image(context: *mut c_void) {
    let export = unsafe { &*context.cast::<Export>() };
    unsafe { *export.image = None; }
}

unsafe extern "C" fn append_layout(context: *mut c_void, data: *const u8, length: usize) {
    let export = unsafe { &mut *context.cast::<Export>() };
    let text = unsafe { std::str::from_utf8_unchecked(slice::from_raw_parts(data, length)) };
    export.layout.push_str(text);
}

unsafe extern "C" fn gpu_stage(image: *const c_void, index: usize) -> GpuStage {
    let image = unsafe { &*image.cast::<GpuImage>() };
    let stage = &image.stages()[index];
    let (finish_name, finish) = match &stage.finish {
        Some((name, words)) => (Span::new(name.as_bytes()), Span::new(words)),
        None => (Span::absent(), Span::absent()),
    };
    GpuStage {
        main: Span::new(&stage.main),
        tail: Span::words(stage.tail.as_deref()),
        scan_add: Span::words(stage.scan_add.as_deref()),
        dispatch: Span::words(stage.dispatch.as_deref()),
        selector: Span::words(stage.selector.as_deref()),
        finish_name,
        finish,
        shared_bytes: image.program().stages()[index].shared_bytes(),
    }
}

unsafe extern "C" fn gpu_additional(image: *const c_void, index: usize) -> GpuAdditional {
    let image = unsafe { &*image.cast::<GpuImage>() };
    let plan = image.program();
    let shaders = image.stages()[index].additional_shaders(plan, &plan.stages()[index]);
    let [terminal_root, terminal_tail] = shaders.terminal_scans.map(|entry| match entry {
        Some(TerminalScan::Alternate(shader)) => Span::new(&shader.words),
        _ => Span::absent(),
    });
    GpuAdditional {
        sort: Span::new(shaders.sort),
        segmented_single_group: Span::words(
            shaders
                .segmented_single_group
                .map(|shader| shader.words.as_slice()),
        ),
        terminal_root,
        terminal_tail,
    }
}

unsafe extern "C" fn gpu_sort_shader(shaders: Span, index: usize) -> Span {
    let shaders = unsafe { shaders.as_slice::<ShaderCode>() };
    Span::new(&shaders[index].words)
}

unsafe extern "C" fn cpu_stage(image: *const c_void, index: usize) -> CpuStage {
    let image = unsafe { &*image.cast::<CpuImage>() };
    match &image.stages()[index] {
        StageCode::Element {
            main, continuation, ..
        } => {
            use CpuContinuation as Kind;
            let (continuation, first, second) = match continuation {
                None => (Kind::None, ptr::null(), ptr::null()),
                Some(ContinuationCode::ReductionTail(code)) => {
                    (Kind::ReductionTail, ptr::from_ref(code), ptr::null())
                }
                Some(ContinuationCode::ScanAdd(code)) => {
                    (Kind::ScanAdd, ptr::from_ref(code), ptr::null())
                }
                Some(ContinuationCode::CompactScatter(code)) => {
                    (Kind::CompactScatter, ptr::from_ref(code), ptr::null())
                }
                Some(ContinuationCode::SegmentedFinish(code)) => {
                    (Kind::SegmentedFinish, ptr::from_ref(code), ptr::null())
                }
                Some(ContinuationCode::Scan { prefix, apply, .. }) => {
                    (Kind::Scan, ptr::from_ref(prefix), ptr::from_ref(apply))
                }
            };
            CpuStage {
                main,
                continuation,
                first,
                second,
                custom_scan: matches!(
                    image.program().stages()[index].operation,
                    Operation::CustomScan(_)
                ),
                initialize: Span::absent(),
                histogram: ptr::null(),
                scatter: ptr::null(),
                gather: ptr::null(),
            }
        }
        StageCode::Sort(sort) => CpuStage {
            main: ptr::null(),
            continuation: CpuContinuation::None,
            first: ptr::null(),
            second: ptr::null(),
            custom_scan: false,
            initialize: Span::new(&sort.initialize),
            histogram: &sort.histogram,
            scatter: &sort.scatter,
            gather: &sort.gather,
        },
    }
}

unsafe extern "C" fn cpu_initializer(codes: Span, index: usize) -> *const NativeCode {
    let codes = unsafe { codes.as_slice::<NativeCode>() };
    &codes[index]
}

unsafe extern "C" fn relocations(code: *const NativeCode) -> Span {
    Span::new(&unsafe { &*code }.relocations)
}

unsafe extern "C" fn spirv_error(context: *mut c_void, word_offset: u64, reason: Span) {
    let export = unsafe { &mut *context.cast::<Export>() };
    let reason = unsafe { std::str::from_utf8_unchecked(reason.as_slice()) };
    export.error = Some(spirv::DecodeError {
        offset_words: (word_offset != u64::MAX).then_some(word_offset as usize),
        reason: reason.to_owned(),
    }.into());
}

pub(crate) fn output_error(kind: u32, status: u32) -> io::Error {
    if kind == 3 {
        io::Error::new(io::ErrorKind::WriteZero, "failed to write whole buffer")
    } else {
        io::Error::from_raw_os_error(status as i32)
    }
}

unsafe extern "C" fn io_error(context: *mut c_void, kind: u32, status: u32) {
    let export = unsafe { &mut *context.cast::<Export>() };
    export.error = Some(output_error(kind, status).into());
}

impl Export<'_> {
    fn generated(&mut self, text: String) -> Span {
        self.material = text.into_bytes();
        Span::new(&self.material)
    }
}

unsafe extern "C" fn render(context: *mut c_void, content: FileContent, data: Span) -> ExportPayload {
    let export = unsafe { &mut *context.cast::<Export>() };
    let code = data.data.cast::<NativeCode>();
    let bytes = match content {
        FileContent::Native => Span::new(&unsafe { &*code }.bytes),
        FileContent::NativeJson => match unsafe { &*code }.code_json(0) {
            Ok(text) => export.generated(text),
            Err(error) => {
                export.error = Some(error.into());
                return ExportPayload { bytes: Span::absent(), ready: 0 };
            }
        },
        FileContent::Layout => Span::new(export.layout.as_bytes()),
        FileContent::LayoutJson => export.generated(interface_layout_json(export.program)),
    };
    ExportPayload { bytes, ready: 1 }
}
