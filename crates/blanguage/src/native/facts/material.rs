//! Source-free encoding belongs to the original CPU facts, shared by BLCR and COFF.
use crate::{codec::{Encode, Writer, record, variants}, native::{CodeSources, Region, RegionKind, TailReference}};
type Result<T> = crate::codec::Result<T>;

/// Decoded source facts contain identity and coordinates, never an invented Source or IR.
#[derive(Clone, Debug)]
pub struct SavedSources {
    function_abi: Option<abi::FunctionAbi>,
    operation_ranges: Option<operations::OperationRanges>,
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
        self.operation_ranges.as_ref().map_or_else(|| "null".into(), |ranges| ranges.json(selected))
    }
    pub(crate) fn validate(&self, main_end: usize) -> Result<()> {
        if let Some(abi) = &self.function_abi { abi.validate(main_end)?; }
        if let Some(operations) = &self.operation_ranges {
            operations.validate(main_end)?;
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
    use crate::{ast::{Source, Span}, codec::{Encode, Writer}, ir};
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
    pub(super) enum Status { Ready, Truncated, Overflow, Boolean, Utf8, Path, Syntax, Transition, Representation }

    pub(super) fn utf8_error(text: &[u8]) -> Box<dyn std::error::Error> {
        std::str::from_utf8(text).unwrap_err().into()
    }

    impl Status {
        pub(super) unsafe fn check(self, bytes: *const u8, length: usize) -> crate::codec::Result<()> {
            Err(match self {
                Status::Ready => return Ok(()),
                Status::Truncated => "模块接口被截断".into(),
                Status::Overflow => "模块接口长度溢出".into(),
                Status::Boolean => "模块布尔值编码错误".into(),
                Status::Utf8 => utf8_error(unsafe { slice::from_raw_parts(bytes, length) }),
                Status::Path => "模块枚举编码错误：PathEncoding".into(),
                Status::Syntax => "模块枚举编码错误：ir::SourceSyntax".into(),
                Status::Transition => "模块枚举编码错误：ir::DomainTransition".into(),
                Status::Representation => "模块枚举编码错误：ir::DeclarationRepresentation".into(),
            })
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.source_observation::capture_source_fact"]
        fn capture_source_fact(kind: u32, input: CaptureInput, sink: Sink);
    }

    pub(super) fn write_range(source: &str, span: Span, writer: &mut Writer) {
        Capture::write(RANGE, Subject::Range(source, span), writer);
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

// Blink owns the ABI material records and renders both native and restored facts.
pub(super) mod abi {
    use super::{operations, source};
    use crate::{
        codec::{Decode, Encode, Reader, Result, Writer},
        ir,
        native::{AbiRangeKind, FunctionAbi as EmittedAbi, ParallelRangePart, TileCollectivePart},
    };
    use std::{ffi::c_void, ops::Range, ptr, slice};

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Bytes { data: *const u8, length: usize }

    impl Bytes {
        fn from_slice(data: &[u8]) -> Self { Self { data: data.as_ptr(), length: data.len() } }
        unsafe fn borrowed<'a>(self) -> &'a [u8] {
            unsafe { slice::from_raw_parts(self.data, self.length) }
        }
    }
    impl Default for Bytes {
        fn default() -> Self { Self::from_slice(&[]) }
    }

    #[repr(C)]
    struct Selection { start: usize, end: usize, enabled: u32 }

    impl From<Option<&Range<usize>>> for Selection {
        fn from(range: Option<&Range<usize>>) -> Self {
            range.map_or(Self { start: 0, end: 0, enabled: 0 }, |range|
                Self { start: range.start, end: range.end, enabled: 1 })
        }
    }

    #[repr(C)]
    #[derive(Default)]
    struct Parameter {
        name: Bytes, instance: Bytes, site: *const ir::SourceSite, index: usize,
        kind: u32, generated: u32,
    }

    impl Parameter {
        fn from_origin(origin: Option<&ir::ParameterOrigin>) -> Self {
            match origin {
                None => Self::default(),
                Some(ir::ParameterOrigin::Frame) => Self { kind: 1, ..Self::default() },
                Some(ir::ParameterOrigin::Parameter { index, name, instance, generated, site }) => Self {
                    name: Bytes::from_slice(name.as_bytes()), instance: Bytes::from_slice(instance.as_bytes()),
                    site: site.as_deref().map_or(ptr::null(), ptr::from_ref), index: *index,
                    kind: 2, generated: u32::from(*generated),
                },
            }
        }
    }

    #[repr(C)]
    #[derive(Default)]
    struct Event {
        start: usize,
        end: usize,
        values: [u64; 9],
        parameter: Parameter,
        origin: *const ir::OperationOrigin,
        kind: u32,
        part: u32,
        collective: u32,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum Leaf { Definition, Site, Operation }

    #[repr(C)]
    struct Input {
        context: *const EmittedAbi,
        definition: *const ir::SourceOrigin,
        instance: Bytes,
        count: usize,
        has_instance: u32,
        event: unsafe extern "C" fn(*const EmittedAbi, usize) -> Event,
        leaf: unsafe extern "C" fn(*const c_void, Leaf, u32, Sink),
    }

    #[repr(C)]
    struct Sink {
        context: *mut Writer,
        append: unsafe extern "C" fn(*mut Writer, *const u8, usize),
    }
    impl Sink {
        fn new(writer: &mut Writer) -> Self {
            Self { context: ptr::from_mut(writer), append: append_bytes }
        }
    }

    unsafe extern "C" fn append_bytes(context: *mut Writer, bytes: *const u8, count: usize) {
        let writer = unsafe { &mut *context };
        writer.0.extend_from_slice(unsafe { slice::from_raw_parts(bytes, count) });
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum ReadStatus {
        Ready, Truncated, Overflow, Boolean, Utf8, Kind, Parameter, Part, Collective,
        TileOperation, Scalar, Source, Origin,
    }

    #[repr(C)]
    struct ReadResult {
        end: usize,
        largest_end: usize,
        bad_text: Bytes,
        status: ReadStatus,
        reversed: u32,
        source_status: source::Status,
        origin_status: operations::Status,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.abi_observation::capture_function_abi"]
        fn capture_function_abi(input: Input, sink: Sink);
        #[link_name = "bootstrap.abi_observation::report_function_abi"]
        fn report_function_abi(input: Input, selection: Selection, sink: Sink);
        #[link_name = "bootstrap.abi_observation_read::read_function_abi"]
        fn read_function_abi(input: Bytes, start: usize, selection: Selection, sink: Sink, output: u32)
            -> ReadResult;
    }

    fn input(abi: &EmittedAbi) -> Input {
        Input {
            context: ptr::from_ref(abi), definition: abi.definition.as_ref().map_or(ptr::null(), ptr::from_ref),
            instance: Bytes::from_slice(abi.instance.as_deref().unwrap_or("").as_bytes()),
            has_instance: u32::from(abi.instance.is_some()), count: abi.ranges.len(), event, leaf,
        }
    }

    unsafe extern "C" fn leaf(value: *const c_void, leaf: Leaf, report: u32, sink: Sink) {
        let writer = unsafe { &mut *sink.context };
        match leaf {
            Leaf::Definition => {
                let value = unsafe { &*value.cast::<ir::SourceOrigin>() };
                if report == 0 { value.encode(writer); }
                else { writer.0.extend_from_slice(value.ir_json().as_bytes()); }
            }
            Leaf::Site => {
                let value = unsafe { &*value.cast::<ir::SourceSite>() };
                if report == 0 { value.encode(writer); }
                else { writer.0.extend_from_slice(value.ir_json().as_bytes()); }
            }
            Leaf::Operation => {
                let value = unsafe { &*value.cast::<ir::OperationOrigin>() };
                if report == 0 { value.encode(writer); }
                else { writer.0.extend_from_slice(value.ir_json().as_bytes()); }
            }
        }
    }

    impl Encode for EmittedAbi {
        fn encode(&self, writer: &mut Writer) {
            unsafe { capture_function_abi(input(self), Sink::new(writer)); }
        }
    }

    pub(in crate::native::facts) fn emitted_json(abi: &EmittedAbi, selected: Option<&Range<usize>>) -> String {
        let mut output = Writer(Vec::new());
        unsafe {
            report_function_abi(input(abi), selected.into(), Sink::new(&mut output));
            String::from_utf8_unchecked(output.0)
        }
    }

    unsafe extern "C" fn event(abi: *const EmittedAbi, index: usize) -> Event {
        let abi = unsafe { &*abi };
        let current = &abi.ranges[index];
        let mut row = Event { start: current.start, end: current.end, ..Event::default() };
        row.kind = match &current.kind {
            AbiRangeKind::HiddenResultHome { slot } => {
                row.values[0] = *slot as u64;
                0
            }
            AbiRangeKind::ParameterHome { slot, parameter_index, origin } => {
                row.values[0] = *slot as u64;
                row.values[1] = *parameter_index as u64;
                row.parameter = Parameter::from_origin(origin.as_deref());
                1
            }
            AbiRangeKind::ParameterInput { slot, parameter_index, origin } => {
                row.values[0] = *slot as u64;
                row.values[1] = *parameter_index as u64;
                row.parameter = Parameter::from_origin(origin.as_deref());
                2
            }
            AbiRangeKind::ScratchSave => 3,
            AbiRangeKind::ScratchRestore => 4,
            AbiRangeKind::FrameAllocate { bytes } => {
                row.values[0] = *bytes as u64;
                5
            }
            AbiRangeKind::FrameRelease { bytes } => {
                row.values[0] = *bytes as u64;
                6
            }
            AbiRangeKind::NonvolatileSave => 7,
            AbiRangeKind::NonvolatileRestore => 8,
            AbiRangeKind::ResultAddressSave { stack_offset } => {
                row.values[0] = *stack_offset as u64;
                9
            }
            AbiRangeKind::IndirectResult { stack_offset } => {
                row.values[0] = *stack_offset as u64;
                10
            }
            AbiRangeKind::FloatResult => 11,
            AbiRangeKind::IntegerResult => 12,
            AbiRangeKind::FallibleSuccessStatus => 13,
            AbiRangeKind::FunctionReturn => 14,
            AbiRangeKind::ParallelRange { part, origin } => {
                row.origin = ptr::from_ref(origin);
                parallel(part, &mut row);
                15
            }
        };
        row
    }

    fn parallel(part: &ParallelRangePart, row: &mut Event) {
        row.part = match part {
            ParallelRangePart::Enter { frame_bytes } => {
                row.values[0] = *frame_bytes as u64;
                0
            }
            ParallelRangePart::ScalarBounds => 1,
            ParallelRangePart::ScalarSelection { binding, offset } => {
                row.values[0] = *binding as u64;
                row.values[1] = *offset as u64;
                2
            }
            ParallelRangePart::ScalarAdvance => 3,
            ParallelRangePart::ScalarBackEdge => 4,
            ParallelRangePart::Exit { frame_bytes } => {
                row.values[0] = *frame_bytes as u64;
                5
            }
            ParallelRangePart::PacketBounds => 6,
            ParallelRangePart::PacketCollect { binding, offset } => {
                row.values[0] = *binding as u64;
                row.values[1] = *offset as u64;
                7
            }
            ParallelRangePart::PacketAdvance => 8,
            ParallelRangePart::PacketBackEdge => 9,
            ParallelRangePart::PacketTail => 10,
            ParallelRangePart::TileInputBoundary { width } => {
                row.values[0] = *width as u64;
                11
            }
            ParallelRangePart::TileInputCopy { binding, source_offset, storage_offset, unit_bytes } => {
                row.values[0] = *binding as u64;
                row.values[1] = *source_offset as u64;
                row.values[2] = *storage_offset as u64;
                row.values[3] = *unit_bytes as u64;
                12
            }
            ParallelRangePart::TileBase { storage_offset } => {
                row.values[0] = *storage_offset as u64;
                13
            }
            ParallelRangePart::TilePhaseEnter { phase } => {
                row.values[0] = *phase as u64;
                14
            }
            ParallelRangePart::TilePhaseAdvance { phase } => {
                row.values[0] = *phase as u64;
                15
            }
            ParallelRangePart::TilePrivatePointer { phase, restore } => {
                row.values[0] = *phase as u64;
                row.values[1] = u64::from(*restore);
                16
            }
            ParallelRangePart::TilePrivate { phase, restore, local, slot, storage_offset, scalar } => {
                row.values[0] = *phase as u64;
                row.values[1] = u64::from(*restore);
                row.values[2] = u64::from(*local);
                row.values[3] = *slot as u64;
                row.values[4] = *storage_offset as u64;
                row.values[5] = *scalar as u64;
                17
            }
            ParallelRangePart::TilePublishPointer { tile } => {
                row.values[0] = *tile as u64;
                18
            }
            ParallelRangePart::TilePublishLoad { tile, word, value, scalar } => {
                row.values[0] = *tile as u64;
                row.values[1] = *word as u64;
                row.values[2] = *value as u64;
                row.values[3] = *scalar as u64;
                19
            }
            ParallelRangePart::TilePublishShift { tile, word, value, scalar, part } => {
                row.values[0] = *tile as u64;
                row.values[1] = *word as u64;
                row.values[2] = *value as u64;
                row.values[3] = *scalar as u64;
                row.values[4] = *part as u64;
                20
            }
            ParallelRangePart::TilePublishStore { tile, word, value, scalar, part, storage_offset, unit_bytes } => {
                row.values[0] = *tile as u64;
                row.values[1] = *word as u64;
                row.values[2] = *value as u64;
                row.values[3] = *scalar as u64;
                row.values[4] = *part as u64;
                row.values[5] = *storage_offset as u64;
                row.values[6] = *unit_bytes as u64;
                21
            }
            ParallelRangePart::TileCollective { tile, word, result, scalar, operation, part } => {
                row.values[0] = *tile as u64;
                row.values[1] = *word as u64;
                row.values[2] = *result as u64;
                row.values[3] = *scalar as u64;
                row.values[4] = tile_operation(*operation);
                collective(part, row);
                22
            }
        };
    }

    fn collective(part: &TileCollectivePart, row: &mut Event) {
        row.collective = match part {
            TileCollectivePart::Setup { input_offset, output_offset, length_offset, plane_stride } => {
                row.values[5] = *input_offset as u64;
                row.values[6] = *output_offset as u64;
                row.values[7] = *length_offset as u64;
                row.values[8] = *plane_stride as u64;
                0
            }
            TileCollectivePart::Identity { bits } => {
                row.values[5] = *bits as u64;
                1
            }
            TileCollectivePart::ScanOutput => 2,
            TileCollectivePart::Accumulate { input_high_delta, loop_start } => {
                row.values[5] = *input_high_delta as u64;
                row.values[6] = *loop_start as u64;
                3
            }
            TileCollectivePart::Fill { length_offset, loop_start } => {
                row.values[5] = *length_offset as u64;
                row.values[6] = *loop_start as u64;
                4
            }
        };
    }

    fn tile_operation(value: ir::TileOp) -> u64 {
        match value {
            ir::TileOp::ReduceSum => 0,
            ir::TileOp::ScanExclusiveSum => 1,
            ir::TileOp::ReduceMin => 2,
            ir::TileOp::ReduceMax => 3,
            ir::TileOp::ScanExclusiveMin => 4,
            ir::TileOp::ScanExclusiveMax => 5,
            ir::TileOp::ReduceBitAnd => 6,
            ir::TileOp::ReduceBitOr => 7,
            ir::TileOp::ReduceBitXor => 8,
            ir::TileOp::ScanExclusiveBitAnd => 9,
            ir::TileOp::ScanExclusiveBitOr => 10,
            ir::TileOp::ScanExclusiveBitXor => 11,
        }
    }

    #[derive(Clone, Debug)]
    pub(crate) struct FunctionAbi {
        bytes: Vec<u8>,
        largest_end: usize,
        reversed: bool,
    }

    impl Encode for FunctionAbi {
        fn encode(&self, writer: &mut Writer) { writer.0.extend_from_slice(&self.bytes); }
    }

    impl Decode for FunctionAbi {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> {
            reader.with_native_input(|input, position| {
                let sink = Sink { context: ptr::null_mut(), append: append_bytes };
                let result = unsafe { read_function_abi(Bytes::from_slice(input), *position,
                    None.into(), sink, 0) };
                match result.status {
                    ReadStatus::Ready => {}
                    ReadStatus::Truncated => return Err("模块接口被截断".into()),
                    ReadStatus::Overflow => return Err("模块接口长度溢出".into()),
                    ReadStatus::Boolean => return Err("模块布尔值编码错误".into()),
                    ReadStatus::Utf8 => return Err(source::utf8_error(unsafe { result.bad_text.borrowed() })),
                    ReadStatus::Kind => return Err("模块枚举编码错误：AbiRangeKind<O,P>".into()),
                    ReadStatus::Parameter => return Err("模块枚举编码错误：Parameter".into()),
                    ReadStatus::Part => return Err("模块枚举编码错误：crate::native::ParallelRangePart".into()),
                    ReadStatus::Collective => return Err("模块枚举编码错误：crate::native::TileCollectivePart".into()),
                    ReadStatus::TileOperation => return Err("模块枚举编码错误：ir::TileOp".into()),
                    ReadStatus::Scalar => return Err("模块枚举编码错误：ir::Scalar".into()),
                    ReadStatus::Source => unsafe { result.source_status.check(result.bad_text.data, result.bad_text.length) }?,
                    ReadStatus::Origin => unsafe {
                        result.origin_status.check(result.bad_text.data, result.bad_text.length, result.source_status)
                    }?,
                }
                let bytes = input[*position..result.end].to_vec();
                *position = result.end;
                Ok(Self { bytes, largest_end: result.largest_end, reversed: result.reversed != 0 })
            })
        }
    }

    impl FunctionAbi {
        pub(super) fn validate(&self, main_end: usize) -> Result<()> {
            if self.reversed || self.largest_end > main_end {
                return Err("CPU ABI range is outside its original main function".into());
            }
            Ok(())
        }

        pub(super) fn json(&self, selected: Option<&Range<usize>>) -> String {
            let mut output = Writer(Vec::new());
            unsafe {
                read_function_abi(Bytes::from_slice(&self.bytes), 0, selected.into(),
                    Sink::new(&mut output), 1);
                String::from_utf8_unchecked(output.0)
            }
        }
    }
}

// Blink owns operation records. Typed SDK fields are borrowed during capture.
pub(super) mod operations {
    use super::source;
    use crate::{codec::{Decode, Encode, Reader, Result, Writer}, ir, native::OperationRange};
    use std::{ffi::c_void, ops::Range, ptr, slice};

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Bytes { data: *const u8, length: usize }

    impl Bytes {
        fn new(bytes: &[u8]) -> Self { Self { data: bytes.as_ptr(), length: bytes.len() } }
    }

    #[repr(C)]
    #[derive(Default)]
    struct Value { data: *const c_void, count: usize, number: u64, present: u32 }

    // The wire projects the payload of shared source facts, never the Arc handle.
    trait Payload {}

    impl Payload for ir::OperationOrigin {}
    impl Payload for ir::GeneratedOrigin {}
    impl Payload for OperationRange {}
    impl Payload for ir::StageForBound {}
    impl Payload for ir::StageForIteration {}
    impl Payload for ir::ExpressionReuse {}
    impl Payload for ir::LocalReadForward {}
    impl Payload for ir::IndexedStoreReadForward {}
    impl Payload for ir::InputReadForward {}
    impl Payload for ir::ReductionInputReadForward {}
    impl Payload for ir::GenerationAnchor {}
    impl Payload for ir::EliminatedOperation {}
    impl Payload for (u64, u64) {}
    impl Payload for ir::SourceOrigin {}
    impl Payload for ir::SourceDeclaration {}
    impl Payload for ir::SourceSite {}
    impl Value {
        fn record<T: Payload>(value: &T) -> Self {
            Self { data: ptr::from_ref(value).cast(), present: 1, ..Self::default() }
        }
        fn items<T>(values: &[T]) -> Self {
            Self { data: values.as_ptr().cast(), count: values.len(), present: 1, ..Self::default() }
        }
        fn text(text: &str) -> Self { Self::items(text.as_bytes()) }
        fn number(number: u64) -> Self { Self { number, present: 1, ..Self::default() } }
    }

    #[repr(C)]
    struct Sink {
        context: *mut Writer,
        append: unsafe extern "C" fn(*mut Writer, *const u8, usize),
    }

    unsafe extern "C" fn append(context: *mut Writer, data: *const u8, length: usize) {
        let writer = unsafe { &mut *context };
        writer.0.extend_from_slice(unsafe { slice::from_raw_parts(data, length) });
    }

    impl Sink {
        fn new(writer: &mut Writer) -> Self { Self { context: ptr::from_mut(writer), append } }
    }

    #[repr(C)]
    struct Selection { start: usize, end: usize, enabled: u32 }

    impl From<Option<&Range<usize>>> for Selection {
        fn from(range: Option<&Range<usize>>) -> Self {
            range.map_or(Self { start: 0, end: 0, enabled: 0 }, |range|
                Self { start: range.start, end: range.end, enabled: 1 })
        }
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum Record {
        Origin = 5,
        Generated = 6,
        Range = 7,
        ForBound = 8,
        ForIteration = 9,
        ReuseInput = 10,
        LocalRead = 11,
        IndexedRead = 12,
        InputRead = 13,
        ReductionInput = 14,
        Interval = 15,
        Anchor = 16,
        Eliminated = 17,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum EncodedRoot {
        Origin = 5,
        Range = 7,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum Tagged {
        Anchor = 16,
        Eliminated = 17,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum Item {
        Origin = 5,
        ForIteration = 9,
        ReuseInput = 10,
        LocalRead = 11,
        IndexedRead = 12,
        InputRead = 13,
        ReductionInput = 14,
        Eliminated = 17,
        Interval = 15,
        Scalar = 22,
        Division = 26,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum Source {
        Definition = 18,
        Declaration = 19,
        Site = 20,
        Span = 21,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    pub(super) enum Status { Ready, Truncated, Overflow, Boolean, Utf8, Source, Anchor, Eliminated, Scalar, Unary, Reuse, Role, Division, Partition, Uniform, Basis }

    #[repr(C)]
    struct Read {
        end: usize, largest_end: usize, bad_text: Bytes,
        status: Status, reversed: u32, source_status: source::Status,
    }

    impl Status {
        pub(super) unsafe fn check(self, data: *const u8, length: usize, source_status: source::Status) -> Result<()> {
            Err(match self {
                Self::Ready => return Ok(()),
                Self::Truncated => "模块接口被截断".into(),
                Self::Overflow => "模块接口长度溢出".into(),
                Self::Boolean => "模块布尔值编码错误".into(),
                Self::Utf8 => source::utf8_error(unsafe { slice::from_raw_parts(data, length) }),
                Self::Source => return unsafe { source_status.check(data, length) },
                Self::Anchor => "模块枚举编码错误：GenerationAnchor".into(),
                Self::Eliminated => "模块枚举编码错误：EliminatedOperation".into(),
                Self::Scalar => "模块枚举编码错误：ir::Scalar".into(),
                Self::Unary => "模块枚举编码错误：ir::UnaryOp".into(),
                Self::Reuse => "模块枚举编码错误：ir::ReuseResult".into(),
                Self::Role => "模块枚举编码错误：ir::ReductionInputRole".into(),
                Self::Division => "模块枚举编码错误：ir::IntegerDivisionOp".into(),
                Self::Partition => "模块枚举编码错误：ir::ReductionPartition".into(),
                Self::Uniform => "模块枚举编码错误：ir::ReductionUniformOperation".into(),
                Self::Basis => "模块枚举编码错误：ir::IntegerKnownValueBasis".into(),
            })
        }
    }

    #[repr(C)]
    struct Host {
        field: unsafe extern "C" fn(*const c_void, Record, u32) -> Value,
        variant: unsafe extern "C" fn(*const c_void, Tagged) -> u32,
        item: unsafe extern "C" fn(*const c_void, Item, usize) -> Value,
        source: unsafe extern "C" fn(*const c_void, Source, Sink),
        json: unsafe extern "C" fn(*const c_void, Sink),
    }

    #[repr(C)]
    struct OriginalRange { start: usize, end: usize, origin: *const c_void, nested: u32 }

    #[repr(C)]
    struct OriginalRanges {
        context: *const c_void,
        count: usize,
        range: unsafe extern "C" fn(*const c_void, usize) -> OriginalRange,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operation_observation::write_operation_material"]
        fn write_operation_material(node: *const c_void, kind: EncodedRoot, host: Host, sink: Sink);
        #[link_name = "bootstrap.operation_observation::report_original_operations"]
        fn report_original_operations(ranges: OriginalRanges, selection: Selection, host: Host, sink: Sink);
        #[link_name = "bootstrap.operation_observation_read::read_operation_ranges"]
        fn read_operation_ranges(input: Bytes, start: usize, selection: Selection, sink: Sink, output: u32) -> Read;
    }

    fn host() -> Host { Host { field, variant, item, source, json } }

    unsafe extern "C" fn field(node: *const c_void, kind: Record, column: u32) -> Value {
        match kind {
            Record::Origin => {
                let value = unsafe { &*node.cast::<ir::OperationOrigin>() };
                match column {
                    0 => (&value.source_site).as_deref().map_or_else(Value::default, Value::record),
                    _ => (&value.generated_origin).as_deref().map_or_else(Value::default, Value::record),
                }
            }
            Record::Generated => {
                let value = unsafe { &*node.cast::<ir::GeneratedOrigin>() };
                match column {
                    0 => Value::text(value.reason.ir_name()),
                    _ => value.trigger.as_ref().map_or_else(Value::default, Value::record),
                }
            }
            Record::Range => {
                let value = unsafe { &*node.cast::<crate::native::OperationRange>() };
                match column {
                    0 => Value::number(*(&value.start) as u64),
                    1 => Value::number(*(&value.end) as u64),
                    2 => Value::number(u64::from(*(&value.includes_nested_operations))),
                    _ => Value::record((&value.origin)),
                }
            }
            Record::ForBound => {
                let value = unsafe { &*node.cast::<ir::StageForBound>() };
                match column {
                    0 => (&value.expression).as_deref().map_or_else(Value::default, Value::record),
                    1 => Value::number(u64::from(*(&value.value))),
                    _ => (&value.evaluation).as_deref().map_or_else(Value::default, Value::record),
                }
            }
            Record::ForIteration => {
                let value = unsafe { &*node.cast::<ir::StageForIteration>() };
                match column {
                    0 => Value::number(u64::from(*(&value.index))),
                    1 => Value::number(u64::from(*(&value.returned))),
                    2 => Value::items((&value.stages)),
                    3 => Value::items((&value.calls)),
                    _ => (&value.expansion).as_deref().map_or_else(Value::default, Value::record),
                }
            }
            Record::ReuseInput => {
                let value = unsafe { &*node.cast::<ir::ExpressionReuse>() };
                match column {
                    0 => Value::number(reuse_tag(*(&value.result))),
                    1 => Value::number(u64::from(*(&value.paired_input))),
                    _ => Value::record((&value.origin)),
                }
            }
            Record::LocalRead => {
                let value = unsafe { &*node.cast::<ir::LocalReadForward>() };
                match column {
                    0 => Value::number(*(&value.result_index) as u64),
                    1 => Value::number(*(&value.result_count) as u64),
                    2 => Value::number(reuse_tag(*(&value.result))),
                    _ => Value::record((&value.origin)),
                }
            }
            Record::IndexedRead => {
                let value = unsafe { &*node.cast::<ir::IndexedStoreReadForward>() };
                match column {
                    0 => Value::number(*(&value.result_index) as u64),
                    1 => Value::number(*(&value.result_count) as u64),
                    2 => Value::number(reuse_tag(*(&value.result))),
                    3 => Value::record((&value.store)),
                    _ => Value::record((&value.read)),
                }
            }
            Record::InputRead => {
                let value = unsafe { &*node.cast::<ir::InputReadForward>() };
                match column {
                    0 => Value::number(*(&value.input_index) as u64),
                    _ => Value::items((&value.reads)),
                }
            }
            Record::ReductionInput => {
                let value = unsafe { &*node.cast::<ir::ReductionInputReadForward>() };
                match column {
                    0 => Value::number(role_tag(*(&value.role))),
                    1 => Value::number(*(&value.component_index) as u64),
                    _ => Value::items((&value.reads)),
                }
            }
            Record::Interval => {
                let value = unsafe { &*node.cast::<(u64,u64)>() };
                match column {
                    0 => Value::number(value.0),
                    _ => Value::number(value.1),
                }
            }
            Record::Anchor => {
                let value = unsafe { &*node.cast::<ir::GenerationAnchor>() };
                match value {
                    ir::GenerationAnchor::Syntax(site) => Value::record(site.as_ref()),
                    ir::GenerationAnchor::CpuTextureSample { sample } => Value::record(sample),
                    ir::GenerationAnchor::Definition { origin, instance } => match column {
                        0 => origin.as_deref().map_or_else(Value::default, Value::record),
                        _ => Value::text(instance),
                    },
                    ir::GenerationAnchor::IntegerDivisionPair { quotient, remainder } => match column {
                        0 => Value::record(quotient),
                        _ => Value::record(remainder),
                    },
                    ir::GenerationAnchor::ExpressionReuse { retained, reused } => match column {
                        0 => Value::record(retained),
                        _ => Value::items(reused),
                    },
                    ir::GenerationAnchor::LocalReadForward { retained, reads } => match column {
                        0 => Value::record(retained),
                        _ => Value::items(reads),
                    },
                    ir::GenerationAnchor::IndexedStoreReadForward { retained, reads } => match column {
                        0 => Value::record(retained),
                        _ => Value::items(reads),
                    },
                    ir::GenerationAnchor::IndexedReadReuse { retained, reused } => match column {
                        0 => Value::record(retained),
                        _ => Value::items(reused),
                    },
                    ir::GenerationAnchor::LocalInputForward { retained, inputs } => match column {
                        0 => retained.as_deref().map_or_else(Value::default, Value::record),
                        _ => Value::items(inputs),
                    },
                    ir::GenerationAnchor::ReductionInputForward { retained, inputs } => match column {
                        0 => retained.as_deref().map_or_else(Value::default, Value::record),
                        _ => Value::items(inputs),
                    },
                    ir::GenerationAnchor::EliminatedOperations { retained, operations } => match column {
                        0 => retained.as_deref().map_or_else(Value::default, Value::record),
                        _ => Value::items(operations),
                    },
                    ir::GenerationAnchor::EmptyMapRemoval { retained, stages } => match column {
                        0 => retained.as_deref().map_or_else(Value::default, Value::record),
                        _ => Value::items(stages),
                    },
                    ir::GenerationAnchor::IntegerDivisionResultPrune { retained, input_results, output_results } => match column {
                        0 => Value::record(retained),
                        1 => Value::items(input_results),
                        _ => Value::items(output_results),
                    },
                    ir::GenerationAnchor::ReductionUniformExtract { retained, partition, operation, uniform_operand_count } => match column {
                        0 => Value::record(retained),
                        1 => Value::number(partition_tag(*partition)),
                        2 => Value::number(uniform_tag(*operation)),
                        _ => Value::number(*uniform_operand_count as u64),
                    },
                    ir::GenerationAnchor::UnaryConstantFold { expression, operation, scalar, input_bits, result_bits, component_index, component_count } => match column {
                        0 => expression.as_deref().map_or_else(Value::default, Value::record),
                        1 => Value::number(unary_tag(*operation)),
                        2 => Value::number(scalar_tag(*scalar)),
                        3 => Value::number(*input_bits),
                        4 => Value::number(*result_bits),
                        5 => Value::number(*component_index as u64),
                        _ => Value::number(*component_count as u64),
                    },
                    ir::GenerationAnchor::BinaryConstantFold { expression, operation, scalar, result_scalar, left_bits, right_bits, result_bits, left_component_index, left_component_count, right_component_index, right_component_count, component_index, component_count, retained } => match column {
                        0 => expression.as_deref().map_or_else(Value::default, Value::record),
                        1 => Value::text(operation),
                        2 => Value::number(scalar_tag(*scalar)),
                        3 => Value::number(scalar_tag(*result_scalar)),
                        4 => Value::number(*left_bits),
                        5 => Value::number(*right_bits),
                        6 => Value::number(*result_bits),
                        7 => Value::number(*left_component_index as u64),
                        8 => Value::number(*left_component_count as u64),
                        9 => Value::number(*right_component_index as u64),
                        10 => Value::number(*right_component_count as u64),
                        11 => Value::number(*component_index as u64),
                        12 => Value::number(*component_count as u64),
                        _ => retained.as_deref().map_or_else(Value::default, Value::record),
                    },
                    ir::GenerationAnchor::CastConstantFold { expression, source_scalar, target_scalar, input_bits, result_bits, component_index, component_count } => match column {
                        0 => expression.as_deref().map_or_else(Value::default, Value::record),
                        1 => Value::number(scalar_tag(*source_scalar)),
                        2 => Value::number(scalar_tag(*target_scalar)),
                        3 => Value::number(*input_bits),
                        4 => Value::number(*result_bits),
                        5 => Value::number(*component_index as u64),
                        _ => Value::number(*component_count as u64),
                    },
                    ir::GenerationAnchor::BitcastConstantFold { expression, source_scalar, target_scalar, bits, component_index, component_count } => match column {
                        0 => expression.as_deref().map_or_else(Value::default, Value::record),
                        1 => Value::number(scalar_tag(*source_scalar)),
                        2 => Value::number(scalar_tag(*target_scalar)),
                        3 => Value::number(*bits),
                        4 => Value::number(*component_index as u64),
                        _ => Value::number(*component_count as u64),
                    },
                    ir::GenerationAnchor::MinmaxKnownValue { expression, operation, scalar, left_ranges, right_ranges, left_constant_present, right_constant_present, same_value, result_bits, basis, left_component_index, left_component_count, right_component_index, right_component_count, component_index, component_count } => match column {
                        0 => expression.as_deref().map_or_else(Value::default, Value::record),
                        1 => Value::text(operation),
                        2 => Value::number(scalar_tag(*scalar)),
                        3 => Value::items(left_ranges),
                        4 => Value::items(right_ranges),
                        5 => Value::number(u64::from(*left_constant_present)),
                        6 => Value::number(u64::from(*right_constant_present)),
                        7 => Value::number(u64::from(*same_value)),
                        8 => Value::number(*result_bits),
                        9 => Value::number(basis_tag(*basis)),
                        10 => Value::number(*left_component_index as u64),
                        11 => Value::number(*left_component_count as u64),
                        12 => Value::number(*right_component_index as u64),
                        13 => Value::number(*right_component_count as u64),
                        14 => Value::number(*component_index as u64),
                        _ => Value::number(*component_count as u64),
                    },
                    ir::GenerationAnchor::ComparisonKnownValue { expression, operation, scalar, left_ranges, right_ranges, left_constant_present, right_constant_present, same_value, result_bits, false_possible, true_possible, left_component_index, left_component_count, right_component_index, right_component_count, component_index, component_count, retained } => match column {
                        0 => expression.as_deref().map_or_else(Value::default, Value::record),
                        1 => Value::text(operation),
                        2 => Value::number(scalar_tag(*scalar)),
                        3 => left_ranges.as_deref().map_or_else(Value::default, Value::items),
                        4 => right_ranges.as_deref().map_or_else(Value::default, Value::items),
                        5 => Value::number(u64::from(*left_constant_present)),
                        6 => Value::number(u64::from(*right_constant_present)),
                        7 => Value::number(u64::from(*same_value)),
                        8 => Value::number(*result_bits),
                        9 => Value::number(u64::from(*false_possible)),
                        10 => Value::number(u64::from(*true_possible)),
                        11 => Value::number(*left_component_index as u64),
                        12 => Value::number(*left_component_count as u64),
                        13 => Value::number(*right_component_index as u64),
                        14 => Value::number(*right_component_count as u64),
                        15 => Value::number(*component_index as u64),
                        16 => Value::number(*component_count as u64),
                        _ => retained.as_deref().map_or_else(Value::default, Value::record),
                    },
                    ir::GenerationAnchor::ModuleConstantEvaluation { definition, constant, operations } => match column {
                        0 => definition.as_deref().map_or_else(Value::default, Value::record),
                        1 => Value::text(constant),
                        _ => Value::items(operations),
                    },
                    ir::GenerationAnchor::StageConstantEvaluation { expression, operations } => match column {
                        0 => expression.as_deref().map_or_else(Value::default, Value::record),
                        _ => Value::items(operations),
                    },
                    ir::GenerationAnchor::StageIfSelection { condition, value, evaluation, returned, stages, calls, retained } => match column {
                        0 => condition.as_deref().map_or_else(Value::default, Value::record),
                        1 => Value::number(u64::from(*value)),
                        2 => evaluation.as_deref().map_or_else(Value::default, Value::record),
                        3 => Value::number(u64::from(*returned)),
                        4 => Value::items(stages),
                        5 => Value::items(calls),
                        _ => retained.as_deref().map_or_else(Value::default, Value::record),
                    },
                    ir::GenerationAnchor::StageForExpansion { statement, counter, first, last, iterations, retained } => match column {
                        0 => statement.as_deref().map_or_else(Value::default, Value::record),
                        1 => Value::text(counter),
                        2 => Value::record(first),
                        3 => Value::record(last),
                        4 => Value::items(iterations),
                        _ => retained.as_deref().map_or_else(Value::default, Value::record),
                    },
                    ir::GenerationAnchor::DomainEntry { context, expansion } => match column {
                        0 => context.as_deref().map_or_else(Value::default, Value::record),
                        _ => expansion.as_deref().map_or_else(Value::default, Value::record),
                    },
                    ir::GenerationAnchor::StageConstantReference { reference, retained } => match column {
                        0 => reference.as_deref().map_or_else(Value::default, Value::record),
                        _ => retained.as_deref().map_or_else(Value::default, Value::record),
                    },
                    ir::GenerationAnchor::DomainCallLiteral { call, evaluation } => match column {
                        0 => call.as_deref().map_or_else(Value::default, Value::record),
                        _ => evaluation.as_deref().map_or_else(Value::default, Value::record),
                    },
                    ir::GenerationAnchor::DeclarationReference { declaration, retained } => match column {
                        0 => Value::record(declaration.as_ref()),
                        _ => Value::record(retained),
                    },
                    ir::GenerationAnchor::ContractCondition { declaration, retained, .. } => match column {
                        0 => Value::record(declaration.as_ref()),
                        1 => Value::record(value),
                        _ => Value::record(retained),
                    },
                    ir::GenerationAnchor::StageFusion { stages } => Value::items(stages),
                }
            }
            Record::Eliminated => {
                let value = unsafe { &*node.cast::<ir::EliminatedOperation>() };
                match value {
                    ir::EliminatedOperation::ValueResults { result_types, integer_division_results, origin } => match column {
                        0 => Value::items(result_types),
                        1 => integer_division_results.as_deref().map_or_else(Value::default, Value::items),
                        _ => Value::record(origin),
                    },
                    ir::EliminatedOperation::DirectPrivateWrite { scalar, origin } => match column {
                        0 => Value::number(scalar_tag(*scalar)),
                        _ => Value::record(origin),
                    },
                    ir::EliminatedOperation::IndexedPrivateWrite { component_count, index_type, byte_offset, scalar, origin } => match column {
                        0 => Value::number(*component_count as u64),
                        1 => Value::number(scalar_tag(*index_type)),
                        2 => Value::number(u64::from(*byte_offset)),
                        3 => Value::number(scalar_tag(*scalar)),
                        _ => Value::record(origin),
                    },
                }
            }
        }
    }

    unsafe extern "C" fn variant(node: *const c_void, kind: Tagged) -> u32 {
        match kind {
            Tagged::Anchor => match unsafe { &*node.cast::<ir::GenerationAnchor>() } {
                ir::GenerationAnchor::Syntax(_) => 0,
                ir::GenerationAnchor::CpuTextureSample { .. } => 1,
                ir::GenerationAnchor::Definition { .. } => 2,
                ir::GenerationAnchor::IntegerDivisionPair { .. } => 3,
                ir::GenerationAnchor::ExpressionReuse { .. } => 4,
                ir::GenerationAnchor::LocalReadForward { .. } => 5,
                ir::GenerationAnchor::IndexedStoreReadForward { .. } => 6,
                ir::GenerationAnchor::IndexedReadReuse { .. } => 7,
                ir::GenerationAnchor::LocalInputForward { .. } => 8,
                ir::GenerationAnchor::ReductionInputForward { .. } => 9,
                ir::GenerationAnchor::EliminatedOperations { .. } => 10,
                ir::GenerationAnchor::EmptyMapRemoval { .. } => 11,
                ir::GenerationAnchor::IntegerDivisionResultPrune { .. } => 12,
                ir::GenerationAnchor::ReductionUniformExtract { .. } => 13,
                ir::GenerationAnchor::UnaryConstantFold { .. } => 14,
                ir::GenerationAnchor::BinaryConstantFold { .. } => 15,
                ir::GenerationAnchor::CastConstantFold { .. } => 16,
                ir::GenerationAnchor::BitcastConstantFold { .. } => 17,
                ir::GenerationAnchor::MinmaxKnownValue { .. } => 18,
                ir::GenerationAnchor::ComparisonKnownValue { .. } => 19,
                ir::GenerationAnchor::ModuleConstantEvaluation { .. } => 20,
                ir::GenerationAnchor::StageConstantEvaluation { .. } => 21,
                ir::GenerationAnchor::StageIfSelection { .. } => 22,
                ir::GenerationAnchor::StageForExpansion { .. } => 23,
                ir::GenerationAnchor::DomainEntry { .. } => 24,
                ir::GenerationAnchor::StageConstantReference { .. } => 25,
                ir::GenerationAnchor::DomainCallLiteral { .. } => 26,
                ir::GenerationAnchor::DeclarationReference { .. } => 27,
                ir::GenerationAnchor::ContractCondition { .. } => 28,
                ir::GenerationAnchor::StageFusion { .. } => 29,
            },
            Tagged::Eliminated => match unsafe { &*node.cast::<ir::EliminatedOperation>() } {
                ir::EliminatedOperation::ValueResults { .. } => 0,
                ir::EliminatedOperation::DirectPrivateWrite { .. } => 1,
                ir::EliminatedOperation::IndexedPrivateWrite { .. } => 2,
            },
        }
    }

    unsafe extern "C" fn item(data: *const c_void, kind: Item, index: usize) -> Value {
        match kind {
            Item::Origin => {
                let value = unsafe { &*data.cast::<ir::OperationOrigin>().add(index) };
                Value::record(value)
            }
            Item::ForIteration => {
                let value = unsafe { &*data.cast::<ir::StageForIteration>().add(index) };
                Value::record(value)
            }
            Item::ReuseInput => {
                let value = unsafe { &*data.cast::<ir::ExpressionReuse>().add(index) };
                Value::record(value)
            }
            Item::LocalRead => {
                let value = unsafe { &*data.cast::<ir::LocalReadForward>().add(index) };
                Value::record(value)
            }
            Item::IndexedRead => {
                let value = unsafe { &*data.cast::<ir::IndexedStoreReadForward>().add(index) };
                Value::record(value)
            }
            Item::InputRead => {
                let value = unsafe { &*data.cast::<ir::InputReadForward>().add(index) };
                Value::record(value)
            }
            Item::ReductionInput => {
                let value = unsafe { &*data.cast::<ir::ReductionInputReadForward>().add(index) };
                Value::record(value)
            }
            Item::Eliminated => {
                let value = unsafe { &*data.cast::<ir::EliminatedOperation>().add(index) };
                Value::record(value)
            }
            Item::Interval => {
                let value = unsafe { &*data.cast::<(u64,u64)>().add(index) };
                Value::record(value)
            }
            Item::Scalar => {
                let value = unsafe { &*data.cast::<ir::Scalar>().add(index) };
                Value::number(scalar_tag(*value))
            }
            Item::Division => {
                let value = unsafe { &*data.cast::<ir::IntegerDivisionOp>().add(index) };
                Value::number(division_tag(*value))
            }
        }
    }

    fn scalar_tag(value: ir::Scalar) -> u64 {
        match value {
            ir::Scalar::F32 => 0,
            ir::Scalar::U32 => 1,
            ir::Scalar::I32 => 2,
            ir::Scalar::Bool => 3,
            ir::Scalar::U64 => 4,
            ir::Scalar::I64 => 5,
            ir::Scalar::F64 => 6,
            ir::Scalar::U8 => 7,
            ir::Scalar::I8 => 8,
            ir::Scalar::U16 => 9,
            ir::Scalar::I16 => 10,
        }
    }

    fn unary_tag(value: ir::UnaryOp) -> u64 {
        match value {
            ir::UnaryOp::FloatNegate => 0,
            ir::UnaryOp::SignedNegate => 1,
            ir::UnaryOp::UnsignedNegate => 2,
            ir::UnaryOp::LogicalNot => 3,
            ir::UnaryOp::BitNot => 4,
            ir::UnaryOp::Bitcast => 5,
        }
    }

    fn reuse_tag(value: ir::ReuseResult) -> u64 {
        match value {
            ir::ReuseResult::Value => 0,
            ir::ReuseResult::Quotient => 1,
            ir::ReuseResult::Remainder => 2,
        }
    }

    fn role_tag(value: ir::ReductionInputRole) -> u64 {
        match value {
            ir::ReductionInputRole::Source => 0,
            ir::ReductionInputRole::Left => 1,
            ir::ReductionInputRole::Right => 2,
        }
    }

    fn division_tag(value: ir::IntegerDivisionOp) -> u64 {
        match value {
            ir::IntegerDivisionOp::Quotient => 0,
            ir::IntegerDivisionOp::Remainder => 1,
        }
    }

    fn partition_tag(value: ir::ReductionPartition) -> u64 {
        match value {
            ir::ReductionPartition::Identity => 0,
            ir::ReductionPartition::Project => 1,
            ir::ReductionPartition::Combine => 2,
        }
    }

    fn uniform_tag(value: ir::ReductionUniformOperation) -> u64 {
        match value {
            ir::ReductionUniformOperation::Constant => 0,
            ir::ReductionUniformOperation::Uniform => 1,
            ir::ReductionUniformOperation::BufferStride => 2,
            ir::ReductionUniformOperation::Unary => 3,
            ir::ReductionUniformOperation::Binary => 4,
            ir::ReductionUniformOperation::Cast => 5,
            ir::ReductionUniformOperation::Math => 6,
            ir::ReductionUniformOperation::Select => 7,
            ir::ReductionUniformOperation::ConstantIntegerDivide => 8,
        }
    }

    fn basis_tag(value: ir::IntegerKnownValueBasis) -> u64 {
        match value {
            ir::IntegerKnownValueBasis::SingletonRange => 0,
            ir::IntegerKnownValueBasis::ZeroCondition => 1,
        }
    }

    unsafe extern "C" fn source(data: *const c_void, kind: Source, sink: Sink) {
        let writer = unsafe { &mut *sink.context };
        match kind {
            Source::Definition => unsafe { &*data.cast::<ir::SourceOrigin>() }.encode(writer),
            Source::Declaration => unsafe { &*data.cast::<ir::SourceDeclaration>() }.encode(writer),
            Source::Site => unsafe { &*data.cast::<ir::SourceSite>() }.encode(writer),
            Source::Span => match unsafe { &*data.cast::<ir::GenerationAnchor>() } {
                ir::GenerationAnchor::ContractCondition { declaration, span, .. } =>
                    source::write_range(&declaration.source().text, *span, writer),
                _ => unsafe { std::hint::unreachable_unchecked() },
            },
        }
    }

    unsafe extern "C" fn json(data: *const c_void, sink: Sink) {
        let writer = unsafe { &mut *sink.context };
        let origin = unsafe { &*data.cast::<ir::OperationOrigin>() };
        writer.0.extend_from_slice(origin.ir_json().as_bytes());
    }
    unsafe extern "C" fn range(data: *const c_void, index: usize) -> OriginalRange {
        let row = unsafe { &*data.cast::<OperationRange>().add(index) };
        OriginalRange { start: row.start, end: row.end, origin: ptr::from_ref(&row.origin).cast(),
            nested: u32::from(row.includes_nested_operations) }
    }

    impl Encode for ir::OperationOrigin {
        fn encode(&self, writer: &mut Writer) {
            unsafe { write_operation_material(ptr::from_ref(self).cast(), EncodedRoot::Origin, host(), Sink::new(writer)); }
        }
    }

    impl Encode for OperationRange {
        fn encode(&self, writer: &mut Writer) {
            unsafe { write_operation_material(ptr::from_ref(self).cast(), EncodedRoot::Range, host(), Sink::new(writer)); }
        }
    }

    pub(in crate::native::facts) fn original_json(ranges: &[OperationRange], selected: Option<&Range<usize>>) -> String {
        let mut writer = Writer(Vec::new());
        let input = OriginalRanges { context: ranges.as_ptr().cast(), count: ranges.len(), range };
        unsafe {
            report_original_operations(input, selected.into(), host(), Sink::new(&mut writer));
            String::from_utf8_unchecked(writer.0)
        }
    }

    #[derive(Clone, Debug)]
    pub(crate) struct OperationRanges { bytes: Vec<u8>, largest_end: usize, reversed: bool }

    impl Encode for OperationRanges {
        fn encode(&self, writer: &mut Writer) { writer.0.extend_from_slice(&self.bytes); }
    }

    impl Decode for OperationRanges {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> {
            reader.with_native_input(|input, position| {
                let sink = Sink { context: ptr::null_mut(), append };
                let actual = unsafe { read_operation_ranges(Bytes::new(input), *position, None.into(), sink, 0) };
                unsafe { actual.status.check(actual.bad_text.data, actual.bad_text.length, actual.source_status) }?;
                let bytes = input[*position..actual.end].to_vec();
                *position = actual.end;
                Ok(Self { bytes, largest_end: actual.largest_end, reversed: actual.reversed != 0 })
            })
        }
    }

    impl OperationRanges {
        pub(super) fn validate(&self, main_end: usize) -> Result<()> {
            if self.reversed || self.largest_end > main_end {
                return Err("CPU operation range is outside its original main function".into());
            }
            Ok(())
        }

        pub(super) fn json(&self, selected: Option<&Range<usize>>) -> String {
            let mut writer = Writer(Vec::new());
            unsafe {
                read_operation_ranges(Bytes::new(&self.bytes), 0, selected.into(), Sink::new(&mut writer), 1);
                String::from_utf8_unchecked(writer.0)
            }
        }
    }
}
