//! CPU range material and observation queries use the B artifact encoder.
use super::{Compilation, Result, hash};
use crate::{native::{CodeSources, NativeCode, Region, RegionKind, SavedSources, TailReference}, resource};
use crate::codec::{Decode, Encode, Writer, record, variants};
use std::{ffi::c_void, ops::Range, path::Path, ptr};

struct CodeRanges {
    identity: [u8; 32],
    tails: Vec<Region>,
    references: Option<Vec<TailReference>>,
    sources: SavedSources,
}
record!(CodeRanges { identity, tails, references, sources });
variants!(RegionKind { 0=>StackProbe, 1=>Alignment, 2=>Literal });
record!(Region { end, kind });

#[repr(C)]
struct Bytes { data: *const u8, length: usize }

impl Bytes {
    fn from_slice<T>(values: &[T]) -> Self {
        Self { data: values.as_ptr().cast(), length: values.len() }
    }
}

#[repr(C)]
struct Sink {
    context: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

#[repr(u32)]
#[allow(dead_code)]
enum Status { Ready, Unrecognized, NoImages, CountMismatch, Failed }

#[repr(u32)]
enum CaptureRow { End, Row, Failed }

#[repr(C)]
struct CaptureHost {
    sink: Sink,
    next: unsafe extern "C" fn(*mut c_void) -> CaptureRow,
    patch: unsafe extern "C" fn(*mut c_void, usize, *const u8, usize),
}

#[repr(C)]
struct ReadCount { count: usize, valid: u32 }

#[repr(C)]
struct RestoreHost {
    context: *mut c_void,
    decode: unsafe extern "C" fn(*mut c_void, Bytes) -> ReadCount,
    verify: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    apply: unsafe extern "C" fn(*mut c_void, usize),
}

#[repr(u32)]
#[allow(dead_code)]
enum TailStatus { Ready, Function, Region, Coverage }

#[repr(C)]
struct QueryInput {
    digest: Bytes,
    programs: usize,
    templates: usize,
    start: usize,
    end: usize,
    execution_image: u32,
    selected: u32,
}

#[repr(u32)]
enum ImageKind { Cpu, Gpu, Failed }

#[repr(C)]
struct ImageOutput { code: Bytes, kind: ImageKind }

#[repr(u32)]
#[allow(dead_code)]
enum QueryStatus { Ready, Reversed, Failed }

#[repr(C)]
struct QueryHost {
    context: *mut c_void,
    image: unsafe extern "C" fn(*mut c_void, usize, u32) -> ImageOutput,
    sink: Sink,
}

unsafe extern "C" {
    #[link_name = "bootstrap.artifact_encoding::capture_cpu_observation"]
    fn b_capture(host: CaptureHost) -> Status;
    #[link_name = "bootstrap.artifact_encoding::restore_cpu_observation"]
    fn b_restore(bytes: Bytes, images: usize, host: RestoreHost) -> Status;
    #[link_name = "bootstrap.artifact_encoding::cpu_observation_tails"]
    fn b_tails(length: usize, function_end: usize, tails: Bytes) -> TailStatus;
    #[link_name = "bootstrap.artifact_encoding::write_observation_query"]
    fn b_query(input: QueryInput, output: QueryHost) -> QueryStatus;
}

fn image_codes<P>(image: &resource::Image<P>) -> impl Iterator<Item = &NativeCode> {
    let cpu = match image { resource::Image::Cpu(image) => Some(image), resource::Image::Gpu(_) => None };
    cpu.into_iter().flat_map(crate::native::ProgramImage::code)
}

fn image_codes_mut<P>(image: &mut resource::Image<P>) -> impl Iterator<Item = &mut NativeCode> {
    let cpu = match image { resource::Image::Cpu(image) => Some(image), resource::Image::Gpu(_) => None };
    cpu.into_iter().flat_map(crate::native::ProgramImage::code_mut)
}

fn ranges(code: &NativeCode, tails: &[Region]) -> Result<()> {
    match unsafe { b_tails(code.bytes.len(), code.function_end, Bytes::from_slice(tails)) } {
        TailStatus::Ready => Ok(()),
        TailStatus::Function => Err("CPU main function is outside its code image".into()),
        TailStatus::Region => Err("CPU observation range is outside or out of order in its code image".into()),
        TailStatus::Coverage => Err("CPU observation ranges do not cover the complete code image".into()),
    }
}

struct Capture<I> {
    codes: I,
    writer: Writer,
    result: Result<()>,
}

impl<'a, I: Iterator<Item = &'a NativeCode>> Capture<I> {
    fn write(&mut self, code: &NativeCode) -> Result<()> {
        let tails = code.tail_regions.as_ref().ok_or("CPU observation ranges were not retained")?;
        ranges(code, tails)?;
        hash::digest(&code.bytes()).encode(&mut self.writer);
        tails.encode(&mut self.writer);
        code.tail_references.encode(&mut self.writer);
        code.sources.encode(&mut self.writer);
        Ok(())
    }

    unsafe extern "C" fn append(context: *mut c_void, bytes: *const u8, length: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.writer.0.extend_from_slice(unsafe { std::slice::from_raw_parts(bytes, length) });
    }

    unsafe extern "C" fn next(context: *mut c_void) -> CaptureRow {
        let state = unsafe { &mut *context.cast::<Self>() };
        let Some(code) = state.codes.next() else { return CaptureRow::End; };
        state.result = state.write(code);
        if state.result.is_ok() { CaptureRow::Row } else { CaptureRow::Failed }
    }

    unsafe extern "C" fn patch(context: *mut c_void, offset: usize, bytes: *const u8, length: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.writer.0[offset..offset + length].copy_from_slice(unsafe { std::slice::from_raw_parts(bytes, length) });
    }

    fn capture(mut self) -> Result<Vec<u8>> {
        let status = unsafe { b_capture(CaptureHost {
            sink: Sink { context: ptr::from_mut(&mut self).cast(), append: Self::append },
            next: Self::next, patch: Self::patch,
        }) };
        finish(status, self.result)?;
        Ok(self.writer.0)
    }
}

fn capture<'a>(codes: impl Iterator<Item = &'a NativeCode>) -> Result<Vec<u8>> {
    Capture { codes, writer: Writer(Vec::new()), result: Ok(()) }.capture()
}

fn finish(status: Status, original: Result<()>) -> Result<()> {
    match status {
        Status::Ready | Status::Failed => original,
        Status::Unrecognized => Err("unsupported CPU range observation material".into()),
        Status::NoImages => Err("no CPU code images for CPU range observation material".into()),
        Status::CountMismatch => Err("CPU observation code count does not match".into()),
    }
}

struct Restore<'a> {
    codes: Vec<&'a mut NativeCode>,
    rows: std::vec::IntoIter<CodeRanges>,
    result: Result<()>,
}

impl Restore<'_> {
    unsafe extern "C" fn decode(context: *mut c_void, body: Bytes) -> ReadCount {
        let state = unsafe { &mut *context.cast::<Self>() };
        match Vec::<CodeRanges>::from_bytes(unsafe { std::slice::from_raw_parts(body.data, body.length) }) {
            Ok(rows) => {
                let count = rows.len();
                state.rows = rows.into_iter();
                ReadCount { count, valid: 1 }
            }
            Err(error) => {
                state.result = Err(std::io::Error::other(error.to_string()).into());
                ReadCount { count: 0, valid: 0 }
            }
        }
    }

    unsafe extern "C" fn verify(context: *mut c_void, index: usize) -> u32 {
        let state = unsafe { &mut *context.cast::<Self>() };
        let code = &state.codes[index];
        let saved = &state.rows.as_slice()[index];
        state.result = (|| {
            if hash::digest(&code.bytes()) != saved.identity {
                return Err("CPU observation material does not match execution code".into());
            }
            ranges(code, &saved.tails)?;
            saved.sources.validate(code.function_end).map_err(|error| std::io::Error::other(error.to_string()))?;
            if let Some(references) = &saved.references {
                crate::native::material::references(&code.bytes, references)
                    .map_err(|error| std::io::Error::other(error.to_string()))?;
            }
            Ok(())
        })();
        u32::from(state.result.is_ok())
    }

    unsafe extern "C" fn apply(context: *mut c_void, index: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let code = &mut state.codes[index];
        let saved = state.rows.next().unwrap();
        code.tail_regions = Some(saved.tails);
        code.tail_references = saved.references;
        code.sources = CodeSources::Restored(Box::new(saved.sources));
    }

    fn restore(mut self, material: &[u8]) -> Result<()> {
        let status = unsafe { b_restore(Bytes::from_slice(material), self.codes.len(), RestoreHost {
            context: ptr::from_mut(&mut self).cast(), decode: Self::decode, verify: Self::verify, apply: Self::apply,
        }) };
        finish(status, self.result)
    }
}

fn restore<'a>(codes: impl Iterator<Item = &'a mut NativeCode>, material: &[u8]) -> Result<()> {
    Restore { codes: codes.collect(), rows: Vec::new().into_iter(), result: Ok(()) }.restore(material)
}

impl Compilation {
    /// Captures original CPU range facts. A cache-only result without facts returns an error.
    /// The caller owns persistence; these bytes contain no execution code or execution plan.
    pub fn code_observations(&self) -> Result<Vec<u8>> {
        capture(self.programs.iter().flat_map(image_codes).chain(self.templates.iter().flat_map(image_codes)))
    }
    /// Attaches matching facts to the original code images without changing execution bytes.
    /// All entries are checked before any observation field is changed.
    pub fn restore_code_observations(&mut self, material: &[u8]) -> Result<()> {
        restore(self.programs.iter_mut().flat_map(image_codes_mut).chain(self.templates.iter_mut().flat_map(image_codes_mut)), material)
    }
}

impl resource::Module {
    /// Captures original CPU facts; deserialized execution-only images have none to export.
    pub fn code_observations(&self) -> Result<Vec<u8>> {
        let images = self.images.iter().filter(|i| !crate::ir::ProgramInterface::requires_bindings(*i))
            .chain(self.images.iter().filter(|i| crate::ir::ProgramInterface::requires_bindings(*i)));
        capture(images.flat_map(image_codes))
    }
    /// Restores only matching observation fields.
    pub fn restore_code_observations(&mut self, material: &[u8]) -> Result<()> {
        let (programs, templates): (Vec<_>, Vec<_>) = self.images.iter_mut()
            .partition(|i| !crate::ir::ProgramInterface::requires_bindings(*i));
        restore(programs.into_iter().chain(templates).flat_map(image_codes_mut), material)
    }
}

enum Images<'a> {
    Build(&'a Compilation),
    Execution(&'a resource::Module),
}

struct Query<'a> {
    images: Images<'a>,
    selected: Option<Range<usize>>,
    current: String,
    error: Option<Box<dyn std::error::Error + Send + Sync>>,
}

fn source_image<P>(image: &resource::Image<P>, selected: Option<&Range<usize>>) -> Result<(ImageKind, String)> {
    match image {
        resource::Image::Cpu(image) => Ok((ImageKind::Cpu,
            image.facts_json(selected).map_err(|error| std::io::Error::other(error.to_string()))?)),
        resource::Image::Gpu(_) if selected.is_some() => Ok((ImageKind::Gpu, String::new())),
        resource::Image::Gpu(image) => Ok((ImageKind::Gpu, image.code_json()?)),
    }
}

impl Query<'_> {
    unsafe extern "C" fn image(context: *mut c_void, index: usize, template: u32) -> ImageOutput {
        let state = unsafe { &mut *context.cast::<Self>() };
        let range = state.selected.as_ref();
        let image = match state.images {
            Images::Build(build) if template != 0 => source_image(&build.templates[index], range),
            Images::Build(build) => source_image(&build.programs[index], range),
            Images::Execution(module) => source_image(&module.images[index], range),
        };
        match image {
            Ok((kind, value)) => {
                state.current = value;
                ImageOutput { code: Bytes::from_slice(state.current.as_bytes()), kind }
            }
            Err(error) => {
                state.error = Some(error);
                ImageOutput { code: Bytes::from_slice(&[] as &[u8]), kind: ImageKind::Failed }
            }
        }
    }

    unsafe extern "C" fn append(context: *mut c_void, bytes: *const u8, length: usize) {
        let output = unsafe { &mut *context.cast::<Vec<u8>>() };
        output.extend_from_slice(unsafe { std::slice::from_raw_parts(bytes, length) });
    }

    fn write(mut self, digest: &str) -> Result<String> {
        let (programs, templates, execution_image) = match self.images {
            Images::Build(build) => (build.programs.len(), build.templates.len(), false),
            Images::Execution(module) => (module.images.len(), 0, true),
        };
        let (start, end) = self.selected.as_ref().map_or((0, 0), |range| (range.start, range.end));
        let input = QueryInput {
            digest: Bytes::from_slice(digest.as_bytes()), programs, templates, start, end,
            execution_image: u32::from(execution_image), selected: u32::from(self.selected.is_some()),
        };
        let mut output = Vec::new();
        let status = unsafe { b_query(input, QueryHost {
            context: ptr::from_mut(&mut self).cast(), image: Self::image,
            sink: Sink { context: ptr::from_mut(&mut output).cast(), append: Self::append },
        }) };
        match status {
            QueryStatus::Ready => Ok(unsafe { String::from_utf8_unchecked(output) }),
            QueryStatus::Reversed => Err("CPU source query range is reversed".into()),
            QueryStatus::Failed => Err(self.error.unwrap()),
        }
    }
}

fn build_query(path: &Path, material: Option<&[u8]>, selected: Option<Range<usize>>) -> Result<String> {
    let (mut compilation, digest) = unsafe { super::load_with_sha256(path) }?;
    if let Some(material) = material { compilation.restore_code_observations(material)?; }
    Query { images: Images::Build(&compilation), selected, current: String::new(), error: None }.write(&digest)
}

fn execution_query(execution: &[u8], material: Option<&[u8]>, selected: Option<Range<usize>>) -> Result<String> {
    let mut module = unsafe { resource::from_compiler_output(execution) }
        .map_err(|error| std::io::Error::other(error.to_string()))?;
    if let Some(material) = material { module.restore_code_observations(material)?; }
    let digest = hash::hex(&hash::digest(execution));
    Query { images: Images::Execution(&module), selected, current: String::new(), error: None }.write(&digest)
}

/// Reads saved CPU ranges and original GPU modules without sources, workers or execution.
pub fn code_facts(path: &Path, material: Option<&[u8]>) -> Result<String> {
    build_query(path, material, None)
}

/// Reads an explicitly selected BLRI without creating executable memory or runtime resources.
pub fn image_code_facts(execution: &[u8], material: Option<&[u8]>) -> Result<String> {
    execution_query(execution, material, None)
}

/// Queries original CPU sources from a BLBI.
pub fn source_facts(path: &Path, range: Range<usize>, material: Option<&[u8]>) -> Result<String> {
    build_query(path, material, Some(range))
}

/// Queries original CPU sources from a BLRI.
pub fn image_source_facts(execution: &[u8], range: Range<usize>, material: Option<&[u8]>) -> Result<String> {
    execution_query(execution, material, Some(range))
}
