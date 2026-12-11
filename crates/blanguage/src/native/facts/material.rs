//! Source-free encoding belongs to the original CPU facts, shared by BLCR and COFF.
use crate::{codec::ArtifactBuffer, ir, native::{AbiRecord, ArtifactSink}};
use std::{ffi::c_void, ptr, slice};
type Result<T> = crate::codec::Result<T>;

#[derive(Clone, Copy, Default)]
#[repr(C)]
pub(crate) struct ObservationRange {
    pub(crate) start: usize,
    pub(crate) end: usize,
    pub(crate) selected: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct EncodedSource { data: *const u8, length: usize }

impl EncodedSource {
    fn from_slice(data: &[u8]) -> Self { Self { data: data.as_ptr(), length: data.len() } }
    unsafe fn borrowed<'a>(self) -> &'a [u8] {
        if self.length == 0 { return &[]; }
        unsafe { slice::from_raw_parts(self.data, self.length) }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct SavedSourceError {
    bad_text: EncodedSource,
    status: u32,
    abi_status: u32,
    source_status: u32,
    origin_status: u32,
}

impl SavedSourceError {
    pub(crate) unsafe fn utf8_error(&self) -> Box<dyn std::error::Error> {
        std::str::from_utf8(unsafe { self.bad_text.borrowed() }).unwrap_err().into()
    }

    pub(crate) unsafe fn check(self, memory_message: &'static str) -> Result<()> {
        let mut output = ArtifactBuffer::default();
        match unsafe { write_saved_source_error(self, EncodedSource::from_slice(memory_message.as_bytes()), output.sink()) } {
            0 => Ok(()),
            2 => Err(unsafe { self.utf8_error() }),
            _ => Err(output.into_text().into()),
        }
    }
}

#[repr(C)]
#[derive(Default)]
struct AbiParameter {
    name: EncodedSource, instance: EncodedSource, site: *const c_void, index: usize,
    kind: u32, generated: u32,
}

impl AbiParameter {
    fn from_origin(origin: Option<&ir::ParameterOrigin>) -> Self {
        match origin {
            None => Self::default(),
            Some(ir::ParameterOrigin::Frame) => Self { kind: 1, ..Self::default() },
            Some(ir::ParameterOrigin::Parameter { index, name, instance, generated, site }) => Self {
                name: EncodedSource::from_slice(name.as_bytes()), instance: EncodedSource::from_slice(instance.as_bytes()),
                site: site.as_deref().map_or(ptr::null(), |s| ptr::from_ref(s).cast()), index: *index,
                kind: 2, generated: u32::from(*generated),
            },
        }
    }
}

#[repr(C)]
struct AbiEvent {
    start: usize,
    end: usize,
    values: [u64; 9],
    parameter: AbiParameter,
    origin: *const c_void,
    kind: u32,
    part: u32,
    collective: u32,
}

#[repr(C)]
struct SavedSourcesHost {
    ir: ir::query::Host,
    span: unsafe extern "C" fn(*const c_void, ArtifactSink),
}

fn saved_host() -> SavedSourcesHost {
    SavedSourcesHost { ir: ir::query::host(), span: operations::contract_span }
}

unsafe extern "C" {
    #[link_name = "bootstrap.abi_observation_read::write_saved_source"]
    fn write_saved_source(bytes: EncodedSource, start: usize, end: usize, enabled: u32, kind: u32, output: ArtifactSink);
    #[link_name = "bootstrap.abi_observation_read::write_saved_source_error"]
    fn write_saved_source_error(error: SavedSourceError, memory: EncodedSource, output: ArtifactSink) -> u32;
    #[link_name = "bootstrap.abi_observation::saved_sources_begin"]
    fn saved_sources_begin(
        retain: u32, has_abi: u32, definition: *const c_void, instance: EncodedSource, has_instance: u32,
        host: SavedSourcesHost,
    ) -> *mut c_void;
    #[link_name = "bootstrap.abi_observation::saved_sources_record_abi"]
    fn saved_sources_record_abi(handle: *mut c_void, row: AbiEvent, host: SavedSourcesHost);
    #[link_name = "bootstrap.abi_observation::saved_sources_record_op"]
    fn saved_sources_record_op(
        handle: *mut c_void, start: usize, end: usize, origin: *const c_void, nested: u32,
        host: SavedSourcesHost,
    );
    #[link_name = "bootstrap.abi_observation::saved_sources_commit"]
    fn saved_sources_commit(handle: *mut c_void, native_code: *mut c_void);
    #[link_name = "bootstrap.abi_observation::saved_sources_drop"]
    fn saved_sources_drop(handle: *mut c_void);
}

pub(crate) struct SavedSources(*mut c_void);

impl SavedSources {
    pub(crate) fn begin(retain: bool, has_abi: bool, definition: Option<&ir::SourceOrigin>, instance: Option<&str>) -> Self {
        let handle = unsafe {
            saved_sources_begin(
                u32::from(retain),
                u32::from(has_abi),
                definition.map_or(ptr::null(), |d| ptr::from_ref(d).cast()),
                EncodedSource::from_slice(instance.unwrap_or("").as_bytes()),
                u32::from(instance.is_some()),
                saved_host(),
            )
        };
        Self(handle)
    }

    pub(crate) fn record_abi(
        &mut self, record: AbiRecord, parameter: Option<&ir::ParameterOrigin>, origin: Option<&ir::OperationOrigin>,
    ) {
        let row = AbiEvent {
            start: record.start, end: record.end, values: record.values,
            parameter: AbiParameter::from_origin(parameter),
            origin: origin.map_or(ptr::null(), |o| ptr::from_ref(o).cast()),
            kind: record.kind, part: record.part, collective: record.collective,
        };
        unsafe { saved_sources_record_abi(self.0, row, saved_host()) };
    }

    pub(crate) fn record_op(&mut self, start: usize, end: usize, origin: &ir::OperationOrigin, nested: u32) {
        unsafe { saved_sources_record_op(self.0, start, end, ptr::from_ref(origin).cast(), nested, saved_host()) };
    }

    pub(crate) fn commit(mut self, native_code: *mut c_void) {
        let handle = std::mem::replace(&mut self.0, ptr::null_mut());
        unsafe { saved_sources_commit(handle, native_code) };
    }
}

impl Drop for SavedSources {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe { saved_sources_drop(self.0) };
        }
    }
}

pub(crate) fn write_saved_origin(data: *const u8, length: usize, selection: ObservationRange, kind: u32, output: ArtifactSink) {
    unsafe { write_saved_source(EncodedSource { data, length }, selection.start, selection.end, selection.selected, kind, output); }
}

pub(crate) mod cpu_ranges {
    use super::{EncodedSource, SavedSourceError};
    use crate::{
        codec::{ArtifactBuffer, ArtifactSink as Sink},
        native::NativeCode,
    };
    use std::{ffi::c_void, io};

    type Outcome<T> = crate::build::Result<T>;

    #[repr(C)]
    struct RestoreResult {
        source: SavedSourceError,
        status: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.cpu_observation::capture_cpu_ranges"]
        fn capture_cpu_ranges(handles: *const *mut c_void, count: usize, sink: Sink) -> u32;
        #[link_name = "bootstrap.cpu_observation::restore_cpu_ranges"]
        fn restore_cpu_ranges(bytes: EncodedSource, handles: *const *mut c_void, images: usize) -> RestoreResult;
        #[link_name = "bootstrap.cpu_observation::write_cpu_range_error"]
        fn write_cpu_range_error(status: u32, source: SavedSourceError, sink: Sink) -> u32;
    }

    fn finish(status: u32, source: SavedSourceError) -> Outcome<()> {
        let mut output = ArtifactBuffer::default();
        match unsafe { write_cpu_range_error(status, source, output.sink()) } {
            0 => Ok(()),
            1 => Err(output.into_text().into()),
            3 => Err(io::Error::other(unsafe { source.utf8_error() }.to_string()).into()),
            _ => Err(io::Error::other(output.into_text()).into()),
        }
    }

    pub(crate) fn capture<'a, I: Iterator<Item = &'a NativeCode>>(codes: I) -> Outcome<Vec<u8>> {
        unsafe extern "C" fn append(context: *mut c_void, bytes: *const u8, length: usize) {
            unsafe { &mut *context.cast::<Vec<u8>>() }.extend_from_slice(unsafe { std::slice::from_raw_parts(bytes, length) });
        }
        let handles: Vec<*mut c_void> = codes.map(NativeCode::handle).collect();
        let mut out = Vec::new();
        let status = unsafe { capture_cpu_ranges(handles.as_ptr(), handles.len(), Sink::borrowed((&raw mut out).cast(), append)) };
        let empty = SavedSourceError { bad_text: EncodedSource::default(), status: 0, abi_status: 0, source_status: 0, origin_status: 0 };
        finish(status, empty)?;
        Ok(out)
    }

    pub(crate) fn restore<'a>(codes: impl Iterator<Item = &'a mut NativeCode>, material: &[u8]) -> Outcome<()> {
        let handles: Vec<*mut c_void> = codes.map(|code| code.handle()).collect();
        let result = unsafe { restore_cpu_ranges(EncodedSource::from_slice(material), handles.as_ptr(), handles.len()) };
        finish(result.status, result.source)
    }
}

pub(super) mod operations {
    use super::{EncodedSource, SavedSourcesHost, saved_host};
    use crate::{ast::Span, codec::ArtifactSink as Sink, ir};
    use std::{ffi::c_void, slice};

    #[repr(C)]
    struct AnchorLocation {
        site: *const c_void,
        anchor_site: *const c_void,
        definition: *const c_void,
        instance_data: *const u8,
        instance_len: usize,
        has_instance: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.source_observation::write_source_range"]
        fn write_source_range(source: EncodedSource, start: usize, end: usize, sink: Sink);
        #[link_name = "bootstrap.operation_observation::anchor_location"]
        fn project_anchor(anchor: *const c_void, host: SavedSourcesHost) -> AnchorLocation;
    }

    pub(crate) fn anchor_location(anchor: &ir::GenerationAnchor) -> (Option<&ir::SourceSite>, Option<&ir::SourceOrigin>, Option<&str>) {
        let location = unsafe { project_anchor(std::ptr::from_ref(anchor).cast(), saved_host()) };
        if let Some(ir::GenerationAnchor::Syntax(site)) = unsafe { location.anchor_site.cast::<ir::GenerationAnchor>().as_ref() } {
            return (Some(site), Some(site.origin()), site.instance());
        }
        if let Some(site) = unsafe { location.site.cast::<ir::SourceSite>().as_ref() } {
            return (Some(site), Some(site.origin()), site.instance());
        }
        let instance = (location.has_instance != 0).then(|| unsafe {
            std::str::from_utf8_unchecked(slice::from_raw_parts(location.instance_data, location.instance_len))
        });
        (None, unsafe { location.definition.cast::<ir::SourceOrigin>().as_ref() }, instance)
    }

    pub(super) unsafe extern "C" fn contract_span(data: *const c_void, sink: Sink) {
        match unsafe { &*data.cast::<ir::GenerationAnchor>() } {
            ir::GenerationAnchor::ContractCondition { declaration, span, .. } => {
                let Span { start, end } = *span;
                unsafe { write_source_range(EncodedSource::from_slice(declaration.source().text.as_bytes()), start, end, sink); }
            }
            _ => unsafe { std::hint::unreachable_unchecked() },
        }
    }
}

pub(crate) use operations::anchor_location;
