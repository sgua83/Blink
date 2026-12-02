//! Source-free encoding belongs to the original CPU facts, shared by BLCR and COFF.
mod source;
mod abi;
mod operations;
use crate::{codec::{Encode, Writer, record, variants}, native::{CodeSources, Region, RegionKind, TailReference}};
type Result<T> = crate::codec::Result<T>;

/// Decoded source facts contain identity and coordinates, never an invented Source or IR.
#[derive(Clone, Debug)]
pub struct SavedSources {
    function_abi: Option<abi::FunctionAbi>,
    operation_ranges: Option<Vec<operations::OperationRange>>,
}
record!(SavedSources { function_abi, operation_ranges });
record!(TailReference { target, rel32_fields });
variants!(RegionKind { 0=>StackProbe, 1=>Alignment, 2=>Literal });
record!(Region { end, kind });
impl Encode for CodeSources {
    fn encode(&self, writer: &mut Writer) {
        match self {
            Self::Emitted { function_abi, operation_ranges } => {
                function_abi.encode(writer); operation_ranges.encode(writer);
            }
            Self::Restored(saved) => saved.encode(writer),
            Self::Unavailable => { false.encode(writer); false.encode(writer); }
        }
    }
}
impl SavedSources {
    pub(crate) fn function_abi_json(&self, selected: Option<&std::ops::Range<usize>>) -> String {
        self.function_abi.as_ref().map_or_else(|| "null".into(), |abi| abi.json(selected))
    }
    pub(crate) fn operation_ranges_json(&self, selected: Option<&std::ops::Range<usize>>) -> String {
        self.operation_ranges.as_deref().map_or_else(|| "null".into(), |ranges| operations::ranges_json(ranges, selected))
    }
    pub(crate) fn validate(&self, main_end: usize) -> Result<()> {
        if let Some(abi) = &self.function_abi { abi.validate(main_end)?; }
        if let Some(operations) = &self.operation_ranges {
            if operations.iter().any(|range| range.start > range.end || range.end > main_end) {
                return Err("CPU operation range is outside its original main function".into());
            }
        }
        Ok(())
    }
}
#[repr(C)]
struct ReferenceSlice { data: *const u8, length: usize }

#[repr(C)]
struct NativeReference { target: usize, fields: ReferenceSlice }

#[repr(u32)]
#[allow(dead_code)]
enum ReferenceStatus { Ready, Target, Field, Displacement }

unsafe extern "C" {
    #[link_name = "bootstrap.artifact_encoding::cpu_observation_reference"]
    fn reference(code: ReferenceSlice, reference: NativeReference) -> ReferenceStatus;
}

/// Checks the saved fields against their original, already patched bytes.
pub(crate) fn references(code: &[u8], references: &[TailReference]) -> Result<()> {
    for tail in references {
        let code = ReferenceSlice { data: code.as_ptr(), length: code.len() };
        let fields = ReferenceSlice { data: tail.rel32_fields.as_ptr().cast(), length: tail.rel32_fields.len() };
        match unsafe { reference(code, NativeReference { target: tail.target, fields }) } {
            ReferenceStatus::Ready => {}
            ReferenceStatus::Target => return Err("CPU tail reference target is outside its code image".into()),
            ReferenceStatus::Field => return Err("CPU tail reference field is outside its code image".into()),
            ReferenceStatus::Displacement => return Err("CPU tail reference does not match its original rel32 field".into()),
        }
    }
    Ok(())
}

pub(crate) mod cpu_ranges {
    use super::{SavedSources, references};
    use crate::{
        codec::{Decode, Encode, Reader, Writer},
        native::{CodeSources, NativeCode, Region, RegionKind, TailReference},
    };
    use std::{ffi::c_void, io, ptr, slice};

    type Outcome<T> = crate::build::Result<T>;
    type Error = Box<dyn std::error::Error + Send + Sync>;

    #[repr(C)]
    struct Bytes { data: *const u8, length: usize }

    impl Bytes {
        fn of<T>(values: &[T]) -> Self { Self { data: values.as_ptr().cast(), length: values.len() } }
    }

    #[repr(C)]
    struct Sink {
        context: *mut c_void,
        append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    }

    #[repr(u32)]
    #[expect(dead_code, reason = "Blink returns the range codec status")]
    enum Status {
        Ready, Unrecognized, NoImages, CountMismatch, TypedError, Truncated, Extra,
        BadTailKind, MissingTail, Identity, Function, Region, Coverage,
    }

    #[repr(u32)]
    enum Kind { End, Code, Missing }

    #[repr(C)]
    struct Code {
        encoded: Bytes,
        tails: Bytes,
        length: usize,
        function_end: usize,
        kind: Kind,
    }

    #[repr(C)]
    struct Saved { identity: *const u8, tails: Bytes }

    #[repr(C)]
    struct CaptureHost {
        sink: Sink,
        next: unsafe extern "C" fn(*mut c_void) -> Code,
        write_source: unsafe extern "C" fn(*mut c_void),
        patch: unsafe extern "C" fn(*mut c_void, usize, *const u8, usize),
    }

    #[repr(C)]
    struct RestoreHost {
        context: *mut c_void,
        start_row: unsafe extern "C" fn(*mut c_void, *const [u8; 32]),
        append_tail: unsafe extern "C" fn(*mut c_void, usize, RegionKind),
        read_source: unsafe extern "C" fn(*mut c_void, Bytes, &mut usize) -> bool,
        code: unsafe extern "C" fn(*mut c_void, usize) -> Code,
        saved: unsafe extern "C" fn(*const c_void, usize) -> Saved,
        validate_source: unsafe extern "C" fn(*mut c_void, usize, usize) -> bool,
        apply: unsafe extern "C" fn(*mut c_void, usize),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.cpu_observation::capture_cpu_ranges"]
        fn capture_cpu_ranges(host: CaptureHost) -> Status;
        #[link_name = "bootstrap.cpu_observation::restore_cpu_ranges"]
        fn restore_cpu_ranges(bytes: Bytes, images: usize, host: RestoreHost) -> Status;
    }

    fn finish(status: Status, error: Option<Error>) -> Outcome<()> {
        Err(match status {
            Status::Ready => return Ok(()),
            Status::Unrecognized => "unsupported CPU range observation material".into(),
            Status::NoImages => "no CPU code images for CPU range observation material".into(),
            Status::CountMismatch => "CPU observation code count does not match".into(),
            Status::TypedError => error.unwrap(),
            Status::Truncated => io::Error::other("模块接口被截断").into(),
            Status::Extra => io::Error::other("模块接口有未消费内容").into(),
            Status::BadTailKind => io::Error::other("模块枚举编码错误：RegionKind").into(),
            Status::MissingTail => "CPU observation ranges were not retained".into(),
            Status::Identity => "CPU observation material does not match execution code".into(),
            Status::Function => "CPU main function is outside its code image".into(),
            Status::Region => "CPU observation range is outside or out of order in its code image".into(),
            Status::Coverage => "CPU observation ranges do not cover the complete code image".into(),
        })
    }

    struct Capture<'a, I> {
        codes: I,
        current: Option<&'a NativeCode>,
        encoded: Writer,
        writer: Writer,
    }

    impl<'a, I: Iterator<Item = &'a NativeCode>> Capture<'a, I> {
        unsafe extern "C" fn next(context: *mut c_void) -> Code {
            let state = unsafe { &mut *context.cast::<Self>() };
            let code = state.codes.next();
            let tails = code.and_then(|code| code.tail_regions.as_deref());
            state.current = code;
            let kind = match (code, tails) {
                (None, _) => Kind::End,
                (Some(_), None) => Kind::Missing,
                (Some(code), Some(_)) => {
                    state.encoded.0.clear();
                    code.encode(&mut state.encoded);
                    Kind::Code
                }
            };
            Code {
                encoded: Bytes::of(&state.encoded.0),
                tails: Bytes::of(tails.unwrap_or(&[])),
                length: code.map_or(0, |code| code.bytes.len()),
                function_end: code.map_or(0, |code| code.function_end),
                kind,
            }
        }
        unsafe extern "C" fn write_source(context: *mut c_void) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let code = state.current.unwrap();
            code.tail_references.encode(&mut state.writer);
            code.sources.encode(&mut state.writer);
        }
        unsafe extern "C" fn append(context: *mut c_void, bytes: *const u8, length: usize) {
            let state = unsafe { &mut *context.cast::<Self>() };
            state.writer.0.extend_from_slice(unsafe { slice::from_raw_parts(bytes, length) });
        }
        unsafe extern "C" fn patch(context: *mut c_void, offset: usize, bytes: *const u8, length: usize) {
            let state = unsafe { &mut *context.cast::<Self>() };
            state.writer.0[offset..offset + length].copy_from_slice(unsafe { slice::from_raw_parts(bytes, length) });
        }
    }

    pub(crate) fn capture<'a, I: Iterator<Item = &'a NativeCode>>(codes: I) -> Outcome<Vec<u8>> {
        let mut state = Capture { codes, current: None, encoded: Writer(Vec::new()), writer: Writer(Vec::new()) };
        let status = unsafe { capture_cpu_ranges(CaptureHost {
            sink: Sink { context: ptr::from_mut(&mut state).cast(), append: Capture::<I>::append },
            next: Capture::<I>::next, write_source: Capture::<I>::write_source, patch: Capture::<I>::patch,
        }) };
        finish(status, None)?;
        Ok(state.writer.0)
    }

    struct Row {
        identity: [u8; 32],
        tails: Vec<Region>,
        references: Option<Vec<TailReference>>,
        sources: Option<SavedSources>,
    }

    struct Restore<'a> {
        codes: Vec<&'a mut NativeCode>,
        rows: Vec<Row>,
        encoded: Writer,
        error: Option<Error>,
    }

    impl Restore<'_> {
        unsafe extern "C" fn start_row(context: *mut c_void, identity: *const [u8; 32]) {
            let state = unsafe { &mut *context.cast::<Self>() };
            state.rows.push(Row { identity: unsafe { *identity }, tails: Vec::new(), references: None, sources: None });
        }
        unsafe extern "C" fn append_tail(context: *mut c_void, end: usize, kind: RegionKind) {
            let state = unsafe { &mut *context.cast::<Self>() };
            state.rows.last_mut().unwrap().tails.push(Region { end, kind });
        }
        unsafe extern "C" fn read_source(context: *mut c_void, input: Bytes, position: &mut usize) -> bool {
            let state = unsafe { &mut *context.cast::<Self>() };
            let bytes = unsafe { slice::from_raw_parts(input.data, input.length) };
            let mut source = Reader::new(&bytes[*position..]);
            let result = (|| -> crate::codec::Result<_> {
                let references = Option::<Vec<TailReference>>::decode(&mut source)?;
                let saved = SavedSources::decode(&mut source)?;
                source.with_native_input(|_, used| Ok((references, saved, *used)))
            })();
            match result {
                Ok((references, saved, used)) => {
                    let row = state.rows.last_mut().unwrap();
                    row.references = references;
                    row.sources = Some(saved);
                    *position += used;
                    true
                }
                Err(error) => { state.error = Some(io::Error::other(error.to_string()).into()); false }
            }
        }
        unsafe extern "C" fn code(context: *mut c_void, index: usize) -> Code {
            let state = unsafe { &mut *context.cast::<Self>() };
            let code = &state.codes[index];
            state.encoded.0.clear();
            code.encode(&mut state.encoded);
            Code { encoded: Bytes::of(&state.encoded.0), tails: Bytes::of(&[] as &[Region]),
                length: code.bytes.len(), function_end: code.function_end, kind: Kind::Code }
        }
        unsafe extern "C" fn saved(context: *const c_void, index: usize) -> Saved {
            let state = unsafe { &*context.cast::<Self>() };
            let row = &state.rows[index];
            Saved { identity: row.identity.as_ptr(), tails: Bytes::of(&row.tails) }
        }
        unsafe extern "C" fn validate_source(context: *mut c_void, index: usize, main_end: usize) -> bool {
            let state = unsafe { &mut *context.cast::<Self>() };
            let row = &state.rows[index];
            let result = row.sources.as_ref().unwrap().validate(main_end).and_then(|_| {
                if let Some(tails) = &row.references { references(&state.codes[index].bytes, tails)?; }
                Ok(())
            });
            if let Err(error) = result { state.error = Some(io::Error::other(error.to_string()).into()); return false; }
            true
        }
        unsafe extern "C" fn apply(context: *mut c_void, index: usize) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let row = &mut state.rows[index];
            let code = &mut state.codes[index];
            code.tail_regions = Some(std::mem::take(&mut row.tails));
            code.tail_references = row.references.take();
            code.sources = CodeSources::Restored(Box::new(row.sources.take().unwrap()));
        }
    }

    pub(crate) fn restore<'a>(codes: impl Iterator<Item = &'a mut NativeCode>, material: &[u8]) -> Outcome<()> {
        let mut state = Restore { codes: codes.collect(), rows: Vec::new(), encoded: Writer(Vec::new()), error: None };
        let status = unsafe { restore_cpu_ranges(Bytes::of(material), state.codes.len(), RestoreHost {
            context: ptr::from_mut(&mut state).cast(), start_row: Restore::start_row,
            append_tail: Restore::append_tail, read_source: Restore::read_source, code: Restore::code,
            saved: Restore::saved, validate_source: Restore::validate_source, apply: Restore::apply,
        }) };
        finish(status, state.error)
    }
}
