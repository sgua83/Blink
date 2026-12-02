//! Source-free encoding belongs to the original CPU facts, shared by BLCR and COFF.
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

// The SDK lends original source fields to the B codec. Saved facts hold their
// already checked canonical record, independent of the original source text.
pub(super) mod source {
    use crate::{ast::{Source, Span}, codec::{Decode, Encode, Reader, Writer}, ir};
    use std::{ffi::c_void, ptr, slice};

    const RANGE: u32 = 0;
    const DEFINITION: u32 = 1;
    const DECLARATION: u32 = 2;
    const SITE: u32 = 3;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Bytes {
        data: *const u8,
        length: usize,
    }

    impl Bytes {
        fn from_slice<T>(values: &[T]) -> Self {
            Self { data: values.as_ptr().cast(), length: values.len() }
        }
        fn text(value: &str) -> Self { Self::from_slice(value.as_bytes()) }
    }

    impl Default for Bytes {
        fn default() -> Self { Self::text("") }
    }

    #[repr(C)]
    #[derive(Default)]
    struct DefinitionView {
        module_name: Bytes,
        name: Bytes,
        path: Bytes,
        path_units: Bytes,
        source: Bytes,
        start: usize,
        end: usize,
        has_path: u32,
        path_kind: u32,
    }

    #[repr(C)]
    struct Node {
        definition: DefinitionView,
        instance: Bytes,
        target: Bytes,
        start: usize,
        end: usize,
        has_source: u32,
        has_instance: u32,
        tag: u32,
    }

    #[repr(C)]
    struct CaptureInput {
        context: *mut c_void,
        node: unsafe extern "C" fn(*mut c_void, u32, usize) -> Node,
        inlines: usize,
        domains: usize,
    }

    #[repr(C)]
    struct Sink {
        context: *mut c_void,
        append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    }

    impl Sink {
        fn from_bytes(bytes: &mut Vec<u8>) -> Self {
            Self { context: ptr::from_mut(bytes).cast(), append: Self::append }
        }

        unsafe extern "C" fn append(context: *mut c_void, data: *const u8, length: usize) {
            let output = unsafe { &mut *context.cast::<Vec<u8>>() };
            output.extend_from_slice(unsafe { slice::from_raw_parts(data, length) });
        }
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum Status { Ready, Truncated, Overflow, Boolean, Utf8, Path, Syntax, Transition, Representation }

    #[repr(C)]
    struct ReadResult {
        end: usize,
        bad_text: Bytes,
        status: Status,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.source_observation::capture_source_fact"]
        fn capture_source_fact(kind: u32, input: CaptureInput, sink: Sink);
        #[link_name = "bootstrap.source_observation_read::read_source_fact"]
        fn read_source_fact(kind: u32, input: Bytes, start: usize, sink: Sink, output: u32) -> ReadResult;
    }

    #[derive(Clone, Debug)]
    pub(crate) struct Fact<const KIND: u32>(Vec<u8>);

    pub(crate) type Range = Fact<RANGE>;
    pub(crate) type Definition = Fact<DEFINITION>;
    pub(crate) type Declaration = Fact<DECLARATION>;
    pub(crate) type Site = Fact<SITE>;

    impl<const KIND: u32> Fact<KIND> {
        pub(crate) fn json(&self) -> String {
            let mut json = Vec::new();
            unsafe {
                read_source_fact(KIND, Bytes::from_slice(&self.0), 0, Sink::from_bytes(&mut json), 1);
                String::from_utf8_unchecked(json)
            }
        }
    }

    impl Range {
        pub(crate) fn write(source: &str, span: Span, writer: &mut Writer) {
            Capture::write(RANGE, Subject::Range(source, span), writer);
        }
    }

    impl<const KIND: u32> Encode for Fact<KIND> {
        fn encode(&self, writer: &mut Writer) { writer.0.extend_from_slice(&self.0); }
    }

    impl<const KIND: u32> Decode for Fact<KIND> {
        fn decode(reader: &mut Reader<'_>) -> crate::codec::Result<Self> {
            reader.with_native_input(|input, position| {
                let no_output = Sink { context: ptr::null_mut(), append: Sink::append };
                let result = unsafe { read_source_fact(KIND, Bytes::from_slice(input), *position, no_output, 0) };
                match result.status {
                    Status::Ready => {
                        let fact = Self(input[*position..result.end].to_vec());
                        *position = result.end;
                        Ok(fact)
                    }
                    Status::Truncated => Err("模块接口被截断".into()),
                    Status::Overflow => Err("模块接口长度溢出".into()),
                    Status::Boolean => Err("模块布尔值编码错误".into()),
                    Status::Utf8 => {
                        let bytes = unsafe { slice::from_raw_parts(result.bad_text.data, result.bad_text.length) };
                        Err(std::str::from_utf8(bytes).unwrap_err().into())
                    }
                    Status::Path => Err("模块枚举编码错误：PathEncoding".into()),
                    Status::Syntax => Err("模块枚举编码错误：ir::SourceSyntax".into()),
                    Status::Transition => Err("模块枚举编码错误：ir::DomainTransition".into()),
                    Status::Representation => Err("模块枚举编码错误：ir::DeclarationRepresentation".into()),
                }
            })
        }
    }

    struct Original<'a> {
        source: &'a Source,
        module_name: &'a str,
        name: &'a str,
        span: Span,
    }
    impl<'a> From<&'a ir::SourceOrigin> for Original<'a> {
        fn from(origin: &'a ir::SourceOrigin) -> Self {
            Self { source: origin.source(), module_name: origin.module(),
                name: origin.definition(), span: origin.span() }
        }
    }

    #[derive(Clone, Copy)]
    enum Subject<'a> {
        Range(&'a str, Span),
        Definition(&'a ir::SourceOrigin),
        Declaration(&'a ir::SourceDeclaration),
        Site(&'a ir::SourceSite),
    }

    struct Capture<'a> {
        subject: Subject<'a>,
        #[cfg(windows)]
        path: Vec<u16>,
    }

    impl Capture<'_> {
        fn write(kind: u32, subject: Subject<'_>, writer: &mut Writer) {
            let (inlines, domains) = match subject {
                Subject::Site(site) => (site.inlined_at().len(), site.domain_path().len()),
                _ => (0, 0),
            };
            let mut capture = Capture {
                subject,
                #[cfg(windows)]
                path: Vec::new(),
            };
            unsafe {
                capture_source_fact(kind, CaptureInput {
                    context: ptr::from_mut(&mut capture).cast(), node: Self::node, inlines, domains,
                }, Sink::from_bytes(&mut writer.0));
            }
        }

        fn project(&mut self, origin: Original<'_>) -> DefinitionView {
            let path = origin.source.path.as_os_str();
            #[cfg(windows)]
            let (path_units, path_kind) = {
                use std::os::windows::ffi::OsStrExt;
                self.path.clear();
                self.path.extend(path.encode_wide());
                (Bytes::from_slice(&self.path), 0)
            };
            #[cfg(unix)]
            let (path_units, path_kind) = {
                use std::os::unix::ffi::OsStrExt;
                (Bytes::from_slice(path.as_bytes()), 1)
            };
            let display = path.to_str();
            DefinitionView {
                module_name: Bytes::text(origin.module_name), name: Bytes::text(origin.name),
                path: Bytes::text(display.unwrap_or("")), path_units, source: Bytes::text(&origin.source.text),
                start: origin.span.start, end: origin.span.end, has_path: u32::from(display.is_some()), path_kind,
            }
        }

        fn range(&mut self, origin: Option<Original<'_>>, span: Span, instance: Option<&str>, target: &str, tag: u32) -> Node {
            let has_source = u32::from(origin.is_some());
            let definition = origin.map_or_else(DefinitionView::default, |origin| self.project(origin));
            Node { definition, instance: Bytes::text(instance.unwrap_or("")), target: Bytes::text(target),
                start: span.start, end: span.end, has_source, has_instance: u32::from(instance.is_some()), tag }
        }

        unsafe extern "C" fn node(context: *mut c_void, group: u32, index: usize) -> Node {
            let capture = unsafe { &mut *context.cast::<Self>() };
            match capture.subject {
                Subject::Range(source, span) => Node {
                    definition: DefinitionView { source: Bytes::text(source), ..DefinitionView::default() },
                    instance: Bytes::default(), target: Bytes::default(), start: span.start, end: span.end,
                    has_source: 1, has_instance: 0, tag: 0,
                },
                Subject::Definition(origin) =>
                    capture.range(Some(origin.into()), origin.span(), None, "", 0),
                Subject::Declaration(origin) => {
                    let tag = match origin.representation() {
                        ir::DeclarationRepresentation::Source => 0,
                        ir::DeclarationRepresentation::CompiledInterface => 1,
                    };
                    capture.range(Some(Original { source: origin.source(), module_name: origin.module(),
                        name: origin.declaration(), span: origin.span() }), origin.span(), None, "", tag)
                }
                Subject::Site(site) => match group {
                    1 => {
                        let link = &site.inlined_at()[index];
                        capture.range(link.origin().map(Original::from), link.span(), link.instance(), "", 0)
                    }
                    2 => {
                        let link = &site.domain_path()[index];
                        let tag = match link.transition() {
                            ir::DomainTransition::Expanded => 0,
                            ir::DomainTransition::Compiled => 1,
                        };
                        capture.range(link.origin().map(Original::from), link.span(), link.instance(), link.target(), tag)
                    }
                    _ => {
                        let tag = match site.syntax() {
                            ir::SourceSyntax::Statement => 0,
                            ir::SourceSyntax::Expression => 1,
                            ir::SourceSyntax::Place => 2,
                            ir::SourceSyntax::Parameter => 3,
                        };
                        capture.range(Some(site.origin().into()), site.span(), site.instance(), "", tag)
                    }
                }
            }
        }
    }

    pub(crate) fn optional<T: ?Sized>(value: Option<&T>, json: impl FnOnce(&T) -> String) -> String {
        value.map_or_else(|| "null".into(), json)
    }

    impl Encode for ir::SourceOrigin {
        fn encode(&self, writer: &mut Writer) { Capture::write(DEFINITION, Subject::Definition(self), writer); }
    }
    impl Encode for ir::SourceSite {
        fn encode(&self, writer: &mut Writer) { Capture::write(SITE, Subject::Site(self), writer); }
    }
    impl Encode for ir::SourceDeclaration {
        fn encode(&self, writer: &mut Writer) { Capture::write(DECLARATION, Subject::Declaration(self), writer); }
    }
}
