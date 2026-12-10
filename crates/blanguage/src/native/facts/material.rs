//! Source-free encoding belongs to the original CPU facts, shared by BLCR and COFF.
use crate::{codec::Writer, native::ArtifactSink};
type Result<T> = crate::codec::Result<T>;

#[derive(Clone, Copy, Default)]
#[repr(C)]
pub(crate) struct ObservationRange {
    pub(crate) start: usize,
    pub(crate) end: usize,
    pub(crate) selected: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct EncodedSource { data: *const u8, length: usize }

impl EncodedSource {
    fn bytes(value: &[u8]) -> Self {
        Self { data: value.as_ptr(), length: value.len() }
    }
    unsafe fn borrowed<'a>(self) -> &'a [u8] {
        if self.length == 0 { return &[]; }
        unsafe { std::slice::from_raw_parts(self.data, self.length) }
    }
}

#[repr(u32)]
#[allow(dead_code)]
pub(crate) enum SavedSourceStatus {
    Ready, Truncated, Overflow, Boolean, Abi, Operations,
    TailKind, LayoutKind, Scalar, Memory,
    AbiBounds, OperationBounds,
    ReferenceTarget, ReferenceField, ReferenceDisplacement,
}

#[repr(C)]
pub(crate) struct SavedSourceError {
    bad_text: EncodedSource,
    status: SavedSourceStatus,
    abi_status: abi::ReadStatus,
    source_status: source::Status,
    origin_status: operations::Status,
}

impl SavedSourceError {
    pub(crate) unsafe fn utf8_error(&self) -> Box<dyn std::error::Error> {
        source::utf8_error(unsafe { self.bad_text.borrowed() })
    }

    pub(crate) unsafe fn check(self, memory_message: &'static str) -> Result<()> {
        Err(match self.status {
            SavedSourceStatus::Ready => return Ok(()),
            SavedSourceStatus::Truncated => "模块接口被截断".into(),
            SavedSourceStatus::Overflow => "模块接口长度溢出".into(),
            SavedSourceStatus::Boolean => "模块布尔值编码错误".into(),
            SavedSourceStatus::Abi => return unsafe {
                self.abi_status.check(self.bad_text.data, self.bad_text.length, self.source_status, self.origin_status)
            },
            SavedSourceStatus::Operations => return unsafe {
                self.origin_status.check(self.bad_text.data, self.bad_text.length, self.source_status)
            },
            SavedSourceStatus::TailKind => "模块枚举编码错误：RegionKind".into(),
            SavedSourceStatus::LayoutKind => "模块枚举编码错误：Layout<S>".into(),
            SavedSourceStatus::Scalar => "模块枚举编码错误：ir::Scalar".into(),
            SavedSourceStatus::Memory => memory_message.into(),
            SavedSourceStatus::AbiBounds => "CPU ABI range is outside its original main function".into(),
            SavedSourceStatus::OperationBounds => "CPU operation range is outside its original main function".into(),
            SavedSourceStatus::ReferenceTarget => "CPU tail reference target is outside its code image".into(),
            SavedSourceStatus::ReferenceField => "CPU tail reference field is outside its code image".into(),
            SavedSourceStatus::ReferenceDisplacement => "CPU tail reference does not match its original rel32 field".into(),
        })
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.abi_observation_read::write_saved_source"]
    fn write_saved_source(bytes: EncodedSource, start: usize, end: usize, enabled: u32, kind: u32, output: ArtifactSink);
}

fn writer_sink(writer: *mut Writer) -> ArtifactSink {
    unsafe extern "C" fn append(context: *mut std::ffi::c_void, bytes: *const u8, length: usize) {
        let writer = unsafe { &mut *context.cast::<Writer>() };
        writer.0.extend_from_slice(unsafe { std::slice::from_raw_parts(bytes, length) });
    }
    ArtifactSink::borrowed(writer.cast(), append)
}

pub(crate) fn write_saved_origin(data: *const u8, length: usize, selection: ObservationRange, kind: u32, output: ArtifactSink) {
    unsafe { write_saved_source(EncodedSource { data, length }, selection.start, selection.end, selection.selected, kind, output); }
}
pub(crate) fn write_emitted_abi(abi: &crate::native::FunctionAbi, selection: ObservationRange, output: ArtifactSink) {
    abi::write_report(abi, selection, output);
}
pub(crate) fn write_emitted_operations(ranges: &[crate::native::OperationRange], selection: ObservationRange, output: ArtifactSink) {
    operations::write_report(ranges, selection, output);
}

pub(crate) mod cpu_ranges {
    use super::{EncodedSource, SavedSourceError};
    use crate::{
        codec::{Encode, Writer},
        native::{NativeCode, NcBytes},
    };
    use std::{ffi::c_void, io, ptr, slice};

    type Outcome<T> = crate::build::Result<T>;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Bytes { data: *const u8, length: usize }

    impl Bytes {
        fn of<T>(values: &[T]) -> Self { Self { data: values.as_ptr().cast(), length: values.len() } }
    }

    use crate::codec::ArtifactSink as Sink;

    #[repr(u32)]
    #[expect(dead_code, reason = "Blink returns the range codec status")]
    enum Status {
        Ready, Unrecognized, NoImages, CountMismatch, SourceError, Truncated, Extra,
        BadTailKind, MissingTail, Identity, Function, Region, Coverage, Memory,
    }

    #[repr(u32)]
    enum Kind { End, Code, Missing }

    #[repr(C)]
    struct Code {
        encoded: Bytes,
        raw: Bytes,
        tails: Bytes,
        length: usize,
        function_end: usize,
        kind: Kind,
    }

    #[repr(C)]
    struct SavedTailReferences { items: Bytes, present: u32 }

    #[repr(C)]
    struct SavedSourceView { abi: EncodedSource, operations: EncodedSource }

    #[repr(C)]
    struct RestoredRange {
        tails: Bytes,
        references: SavedTailReferences,
        sources: SavedSourceView,
    }

    #[repr(C)]
    struct RestoreResult {
        source: SavedSourceError,
        status: Status,
    }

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
        code: unsafe extern "C" fn(*mut c_void, usize) -> Code,
        apply: unsafe extern "C" fn(*mut c_void, usize, RestoredRange),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.cpu_observation::capture_cpu_ranges"]
        fn capture_cpu_ranges(host: CaptureHost) -> Status;
        #[link_name = "bootstrap.cpu_observation::restore_cpu_ranges"]
        fn restore_cpu_ranges(bytes: Bytes, images: usize, host: RestoreHost) -> RestoreResult;
    }

    fn finish(status: Status, source: Option<SavedSourceError>) -> Outcome<()> {
        Err(match status {
            Status::Ready => return Ok(()),
            Status::Unrecognized => "unsupported CPU range observation material".into(),
            Status::NoImages => "no CPU code images for CPU range observation material".into(),
            Status::CountMismatch => "CPU observation code count does not match".into(),
            Status::SourceError => {
                let error = unsafe { source.unwrap().check("CPU observation working memory allocation failed") }
                    .unwrap_err();
                io::Error::other(error.to_string()).into()
            }
            Status::Truncated => io::Error::other("模块接口被截断").into(),
            Status::Extra => io::Error::other("模块接口有未消费内容").into(),
            Status::BadTailKind => io::Error::other("模块枚举编码错误：RegionKind").into(),
            Status::MissingTail => "CPU observation ranges were not retained".into(),
            Status::Identity => "CPU observation material does not match execution code".into(),
            Status::Function => "CPU main function is outside its code image".into(),
            Status::Region => "CPU observation range is outside or out of order in its code image".into(),
            Status::Coverage => "CPU observation ranges do not cover the complete code image".into(),
            Status::Memory => "CPU observation working memory allocation failed".into(),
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
            state.current = code;
            let Some(code) = code else {
                return Code {
                    encoded: Bytes::of(&state.encoded.0),
                    raw: Bytes { data: ptr::null(), length: 0 },
                    tails: Bytes { data: ptr::null(), length: 0 },
                    length: 0, function_end: 0, kind: Kind::End,
                };
            };
            let s = code.summary();
            let kind = if s.has_tails == 0 {
                Kind::Missing
            } else {
                state.encoded.clear();
                code.encode(&mut state.encoded);
                Kind::Code
            };
            Code {
                encoded: Bytes::of(&state.encoded.0),
                raw: Bytes { data: s.bytes.data, length: s.bytes.length },
                tails: Bytes { data: s.tails.data, length: s.tails.length },
                length: s.bytes.length,
                function_end: s.function_end,
                kind,
            }
        }
        unsafe extern "C" fn write_source(context: *mut c_void) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let code = state.current.unwrap();
            code.encode_tail_refs(&mut state.writer);
            code.encode_sources(&mut state.writer);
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
        let mut state = Capture { codes, current: None, encoded: Writer::default(), writer: Writer::default() };
        let status = unsafe { capture_cpu_ranges(CaptureHost {
            sink: Sink::borrowed(ptr::from_mut(&mut state).cast(), Capture::<I>::append),
            next: Capture::<I>::next, write_source: Capture::<I>::write_source, patch: Capture::<I>::patch,
        }) };
        finish(status, None)?;
        Ok(state.writer.0)
    }

    struct Restore<'a> {
        codes: Vec<&'a mut NativeCode>,
        encoded: Writer,
    }

    impl Restore<'_> {
        unsafe extern "C" fn code(context: *mut c_void, index: usize) -> Code {
            let state = unsafe { &mut *context.cast::<Self>() };
            let code = &state.codes[index];
            let s = code.summary();
            state.encoded.clear();
            code.encode(&mut state.encoded);
            Code {
                encoded: Bytes::of(&state.encoded.0),
                raw: Bytes { data: s.bytes.data, length: s.bytes.length },
                tails: Bytes { data: ptr::null(), length: 0 },
                length: s.bytes.length,
                function_end: s.function_end,
                kind: Kind::Code,
            }
        }
        unsafe extern "C" fn apply(context: *mut c_void, index: usize, saved: RestoredRange) {
            let state = unsafe { &mut *context.cast::<Self>() };
            state.codes[index].apply_restored(
                NcBytes { data: saved.tails.data, length: saved.tails.length },
                saved.references.present,
                NcBytes { data: saved.references.items.data, length: saved.references.items.length },
                NcBytes { data: saved.sources.abi.data, length: saved.sources.abi.length },
                NcBytes { data: saved.sources.operations.data, length: saved.sources.operations.length },
            );
        }
    }

    pub(crate) fn restore<'a>(codes: impl Iterator<Item = &'a mut NativeCode>, material: &[u8]) -> Outcome<()> {
        let mut state = Restore { codes: codes.collect(), encoded: Writer::default() };
        let result = unsafe { restore_cpu_ranges(Bytes::of(material), state.codes.len(), RestoreHost {
            context: ptr::from_mut(&mut state).cast(), code: Restore::code, apply: Restore::apply,
        }) };
        finish(result.status, Some(result.source))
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

    use super::writer_sink; use crate::codec::ArtifactSink as Sink;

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
                }, writer_sink(writer));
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
        codec::{Encode, Result, Writer},
        ir,
        native::FunctionAbi as EmittedAbi,
    };
    use super::{ObservationRange as Selection, writer_sink};
    use crate::native::ArtifactSink as Sink;
    use std::{ffi::c_void, ptr, slice};

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Bytes { data: *const u8, length: usize }

    impl Bytes {
        fn from_slice(data: &[u8]) -> Self { Self { data: data.as_ptr(), length: data.len() } }
    }
    impl Default for Bytes {
        fn default() -> Self { Self::from_slice(&[]) }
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

    #[repr(u32)]
    #[allow(dead_code)]
    pub(super) enum ReadStatus {
        Ready, Truncated, Overflow, Boolean, Utf8, Kind, Parameter, Part, Collective,
        TileOperation, Scalar, Source, Origin,
    }

    impl ReadStatus {
        pub(super) unsafe fn check(
            self, data: *const u8, length: usize, source_status: source::Status, origin_status: operations::Status,
        ) -> Result<()> {
            Err(match self {
                Self::Ready => return Ok(()),
                Self::Truncated => "模块接口被截断".into(),
                Self::Overflow => "模块接口长度溢出".into(),
                Self::Boolean => "模块布尔值编码错误".into(),
                Self::Utf8 => source::utf8_error(unsafe { slice::from_raw_parts(data, length) }),
                Self::Kind => "模块枚举编码错误：AbiRangeKind<O,P>".into(),
                Self::Parameter => "模块枚举编码错误：Parameter".into(),
                Self::Part => "模块枚举编码错误：crate::native::ParallelRangePart".into(),
                Self::Collective => "模块枚举编码错误：crate::native::TileCollectivePart".into(),
                Self::TileOperation => "模块枚举编码错误：ir::TileOp".into(),
                Self::Scalar => "模块枚举编码错误：ir::Scalar".into(),
                Self::Source => return unsafe { source_status.check(data, length) },
                Self::Origin => return unsafe { origin_status.check(data, length, source_status) },
            })
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.abi_observation::capture_function_abi"]
        fn capture_function_abi(input: Input, sink: Sink);
        #[link_name = "bootstrap.abi_observation::report_function_abi"]
        fn report_function_abi(input: Input, selection: Selection, sink: Sink);
    }

    fn input(abi: &EmittedAbi) -> Input {
        Input {
            context: ptr::from_ref(abi), definition: abi.definition.as_ref().map_or(ptr::null(), ptr::from_ref),
            instance: Bytes::from_slice(abi.instance.as_deref().unwrap_or("").as_bytes()),
            has_instance: u32::from(abi.instance.is_some()), count: abi.ranges.len(), event, leaf,
        }
    }

    unsafe extern "C" fn leaf(value: *const c_void, leaf: Leaf, report: u32, sink: Sink) {
        match leaf {
            Leaf::Definition => {
                let value = unsafe { &*value.cast::<ir::SourceOrigin>() };
                if report == 0 { value.encode(unsafe { &mut *sink.context().cast::<Writer>() }); }
                else { value.write_ir_json(sink); }
            }
            Leaf::Site => {
                let value = unsafe { &*value.cast::<ir::SourceSite>() };
                if report == 0 { value.encode(unsafe { &mut *sink.context().cast::<Writer>() }); }
                else { value.write_ir_json(sink); }
            }
            Leaf::Operation => {
                let value = unsafe { &*value.cast::<ir::OperationOrigin>() };
                if report == 0 { value.encode(unsafe { &mut *sink.context().cast::<Writer>() }); }
                else { value.write_ir_json(sink); }
            }
        }
    }

    impl Encode for EmittedAbi {
        fn encode(&self, writer: &mut Writer) {
            unsafe { capture_function_abi(input(self), writer_sink(writer)); }
        }
    }

    pub(super) fn write_report(abi: &EmittedAbi, selected: Selection, sink: Sink) {
        unsafe { report_function_abi(input(abi), selected, sink); }
    }

    unsafe extern "C" fn event(abi: *const EmittedAbi, index: usize) -> Event {
        let current = &unsafe { &*abi }.ranges[index];
        Event {
            start: current.record.start,
            end: current.record.end,
            values: current.record.values,
            parameter: Parameter::from_origin(current.parameter.as_deref()),
            origin: current.origin.as_ref().map_or(ptr::null(), ptr::from_ref),
            kind: current.record.kind,
            part: current.record.part,
            collective: current.record.collective,
        }
    }


}

// Blink owns operation records. Typed SDK fields are borrowed via the shared IR projection.
pub(super) mod operations {
    use super::source;
    use crate::{codec::{Encode, Result, Writer}, ir, native::OperationRange};
    use super::{ObservationRange as Selection, writer_sink};
    use crate::native::ArtifactSink as Sink;
    use std::{ffi::c_void, ptr, slice};

    #[repr(u32)]
    #[allow(dead_code)]
    enum Source {
        Definition = 18,
        Declaration = 19,
        Site = 20,
        Span = 21,
        AnchorSite = 30,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    pub(super) enum Status { Ready, Truncated, Overflow, Boolean, Utf8, Source, Anchor, Eliminated, Scalar, Unary, Reuse, Role, Division, Partition, Uniform, Basis }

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
        project: unsafe extern "C" fn(ir::query::Value) -> ir::query::Row,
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

    #[repr(C)]
    struct AnchorLocation {
        site: *const ir::SourceSite,
        anchor_site: *const ir::GenerationAnchor,
        definition: *const ir::SourceOrigin,
        instance_data: *const u8,
        instance_len: usize,
        has_instance: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operation_observation::write_operation_origin"]
        fn write_operation_origin(origin: *const c_void, host: Host, sink: Sink);
        #[link_name = "bootstrap.operation_observation::write_operation_range"]
        fn write_operation_range(range: OriginalRange, host: Host, sink: Sink);
        #[link_name = "bootstrap.operation_observation::report_original_operations"]
        fn report_original_operations(ranges: OriginalRanges, selection: Selection, host: Host, sink: Sink);
        #[link_name = "bootstrap.operation_observation::anchor_location"]
        fn project_anchor(anchor: &ir::GenerationAnchor, host: Host) -> AnchorLocation;
    }

    pub(crate) fn anchor_location(anchor: &ir::GenerationAnchor) -> (Option<&ir::SourceSite>, Option<&ir::SourceOrigin>, Option<&str>) {
        let location = unsafe { project_anchor(anchor, host()) };
        if let Some(ir::GenerationAnchor::Syntax(site)) = unsafe { location.anchor_site.as_ref() } {
            return (Some(site), Some(site.origin()), site.instance());
        }
        if let Some(site) = unsafe { location.site.as_ref() } {
            return (Some(site), Some(site.origin()), site.instance());
        }
        let instance = (location.has_instance != 0).then(|| unsafe {
            std::str::from_utf8_unchecked(slice::from_raw_parts(location.instance_data, location.instance_len))
        });
        (None, unsafe { location.definition.as_ref() }, instance)
    }

    fn host() -> Host { Host { project: ir::query::project, source, json } }

    unsafe extern "C" fn source(data: *const c_void, kind: Source, sink: Sink) {
        let writer = unsafe { &mut *sink.context().cast::<Writer>() };
        match kind {
            Source::Definition => unsafe { &*data.cast::<ir::SourceOrigin>() }.encode(writer),
            Source::Declaration => unsafe { &*data.cast::<ir::SourceDeclaration>() }.encode(writer),
            Source::Site => unsafe { &*data.cast::<ir::SourceSite>() }.encode(writer),
            Source::Span => match unsafe { &*data.cast::<ir::GenerationAnchor>() } {
                ir::GenerationAnchor::ContractCondition { declaration, span, .. } =>
                    source::write_range(&declaration.source().text, *span, writer),
                _ => unsafe { std::hint::unreachable_unchecked() },
            },
            Source::AnchorSite => match unsafe { &*data.cast::<ir::GenerationAnchor>() } {
                ir::GenerationAnchor::Syntax(site) => site.encode(writer),
                _ => unsafe { std::hint::unreachable_unchecked() },
            },
        }
    }

    unsafe extern "C" fn json(data: *const c_void, sink: Sink) {
        let origin = unsafe { &*data.cast::<ir::OperationOrigin>() };
        origin.write_ir_json(sink);
    }

    unsafe extern "C" fn range(data: *const c_void, index: usize) -> OriginalRange {
        let row = unsafe { &*data.cast::<OperationRange>().add(index) };
        OriginalRange {
            start: row.start, end: row.end,
            origin: ptr::from_ref(&row.origin).cast(),
            nested: u32::from(row.includes_nested_operations),
        }
    }

    impl Encode for ir::OperationOrigin {
        fn encode(&self, writer: &mut Writer) {
            unsafe { write_operation_origin(ptr::from_ref(self).cast(), host(), writer_sink(writer)); }
        }
    }

    impl Encode for OperationRange {
        fn encode(&self, writer: &mut Writer) {
            let row = OriginalRange {
                start: self.start, end: self.end,
                origin: ptr::from_ref(&self.origin).cast(),
                nested: u32::from(self.includes_nested_operations),
            };
            unsafe { write_operation_range(row, host(), writer_sink(writer)); }
        }
    }

    pub(super) fn write_report(ranges: &[OperationRange], selected: Selection, sink: Sink) {
        let input = OriginalRanges { context: ranges.as_ptr().cast(), count: ranges.len(), range };
        unsafe { report_original_operations(input, selected, host(), sink); }
    }
}

pub(crate) use operations::anchor_location;
