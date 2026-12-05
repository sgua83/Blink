//! SPIR-V编译入口与已编译GPU映像。
mod image;
pub use image::*;
#[cfg(feature = "compiler")]
mod codegen;
#[cfg(feature = "compiler")]
pub use codegen::*;
#[cfg(feature = "compiler")]
pub(crate) use codegen::program;

#[cfg(feature = "compiler")]
mod report {
    use super::{ProgramImage, ShaderCode, StageCode, image::{ShaderWords, StageShaders}};
    use std::{ffi::c_void, ptr};
    use crate::{file_bytes, syntax::wire::StorageError};
    use std::{error::Error, fmt, io, path::Path, slice, str};

    #[derive(Clone, Debug, PartialEq, Eq)]
    pub struct DecodeError {
        /// The actual failing instruction start, or a known header field; None means unavailable.
        pub offset_words: Option<usize>,
        pub reason: String,
    }

    impl fmt::Display for DecodeError {
        fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
            match self.offset_words {
                Some(offset) => write!(out, "SPIR-V decode failed at word {offset} / byte {}: {}", offset * 4, self.reason),
                None => write!(out, "SPIR-V decode failed (position unavailable): {}", self.reason),
            }
        }
    }
    impl Error for DecodeError {}

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(super) struct Text {
        bytes: *const u8,
        count: u64,
    }

    impl Text {
        pub(super) const ABSENT: Self = Self { bytes: std::ptr::null(), count: 0 };

        pub(super) fn new(value: &str) -> Self {
            Self { bytes: value.as_ptr(), count: value.len() as u64 }
        }
    }

    #[repr(u32)]
    #[allow(dead_code)] // Produced by the Blink encoder.
    enum EncodeStatus { Ready, FormatError, NoMemory }

    #[repr(C)]
    pub(super) struct Encoding {
        data: *mut u8,
        length: u64,
        word_offset: u64,
        status: EncodeStatus,
    }

    #[doc(hidden)]
    #[repr(C)]
    pub struct SpirvByteEncoding {
        report: Encoding,
        result: ByteResult,
    }

    #[repr(u32)]
    #[allow(dead_code, reason = "The native SPIR-V reader selects the presentation of a byte error.")]
    enum ByteResult { Standard, TextError }

    impl SpirvByteEncoding {
        pub fn into_result(self) -> Result<String, Box<dyn Error>> {
            match self.result {
                ByteResult::Standard => Ok(self.report.into_result()?),
                ByteResult::TextError => self.report.into_result().map_err(|error| error.reason.into()),
            }
        }
    }

    #[repr(C)]
    struct FileOutcome {
        report: SpirvByteEncoding,
        read_error: StorageError,
        open_status: u32,
        result: FileResult,
    }

    #[repr(u32)]
    #[allow(dead_code, reason = "The native file reader selects the read outcome.")]
    enum FileResult { Report, OpenError, ReadError }

    unsafe extern "C" {
        #[link_name = "bootstrap.spirv_reports::encode_spirv"]
        fn encode_spirv(input: *const u32, count: u64) -> Encoding;
        #[link_name = "bootstrap.spirv_file::read_path"]
        fn read_path(path: *const u16, units: usize) -> FileOutcome;
        #[link_name = "bootstrap.spirv_reports::encode_shader"]
        fn encode_shader(shader: ShaderView) -> Encoding;
        #[link_name = "bootstrap.spirv_reports::encode_spirv_image"]
        fn encode_spirv_image(name: Text, stages: u64, plan: u64, source: ImageSource) -> Encoding;
        #[link_name = "bootstrap.artifact_buffer::release_artifact_bytes"]
        fn release_artifact_bytes(data: *mut u8);
    }

    impl Encoding {
        fn text(&self) -> String {
            if self.length == 0 { return String::new(); }
            let bytes = unsafe { slice::from_raw_parts(self.data, self.length as usize) };
            // The encoder writes validated UTF-8 or ASCII literals and escapes.
            unsafe { str::from_utf8_unchecked(bytes) }.to_owned()
        }

        pub(super) fn into_result(self) -> Result<String, DecodeError> {
            match self.status {
                EncodeStatus::Ready => Ok(self.text()),
                EncodeStatus::FormatError => Err(DecodeError {
                    offset_words: (self.word_offset != u64::MAX).then_some(self.word_offset as usize),
                    reason: self.text(),
                }),
                EncodeStatus::NoMemory => Err(DecodeError {
                    offset_words: None,
                    reason: "cannot allocate SPIR-V report storage".into(),
                }),
            }
        }
    }

    impl Drop for Encoding {
        fn drop(&mut self) {
            unsafe { release_artifact_bytes(self.data) };
        }
    }

    /// Borrows the original words for the synchronous Blink reader.
    pub fn module_json(input: &[u32]) -> Result<String, DecodeError> {
        unsafe { encode_spirv(input.as_ptr(), input.len() as u64) }.into_result()
    }

    pub fn module_json_file(path: &Path) -> Result<String, Box<dyn Error>> {
        let path = file_bytes::host_path(path)?;
        let outcome = unsafe { read_path(path.as_ptr(), path.len() - 1) };
        match outcome.result {
            FileResult::Report => outcome.report.into_result(),
            FileResult::OpenError => Err(io::Error::from_raw_os_error(outcome.open_status as i32).into()),
            FileResult::ReadError => Err(file_bytes::source_read_error(outcome.read_error).into()),
        }
    }

    #[repr(C)]
    struct WordSpan { data: *const u32, count: u64 }

    impl WordSpan {
        const ABSENT: Self = Self { data: ptr::null(), count: 0 };

        fn new(words: &[u32]) -> Self {
            Self { data: words.as_ptr(), count: words.len() as u64 }
        }
    }

    #[repr(C)]
    struct ShaderView {
        words: WordSpan,
        ranks: u64,
    }

    impl From<&ShaderCode> for ShaderView {
        fn from(shader: &ShaderCode) -> Self {
            Self { words: WordSpan::new(&shader.words), ranks: u64::from(shader.ranks) }
        }
    }

    #[repr(C)]
    struct StageView {
        shaders: StageShaders,
        additional: *const ShaderCode,
        scan_add: WordSpan,
        finish_words: WordSpan,
        finish_name: Text,
        dispatch: WordSpan,
        shared_bytes: u64,
    }

    #[repr(C)]
    pub struct ImageSource {
        context: *const c_void,
        stage: unsafe extern "C" fn(*const c_void, u64) -> StageView,
        words: unsafe extern "C" fn(*const ShaderCode, u64) -> ShaderWords,
        shader: unsafe extern "C" fn(*const ShaderCode, u64) -> ShaderView,
    }

    impl ImageSource {
        #[doc(hidden)]
        pub fn for_program<P>() -> Self {
            Self { context: ptr::null(), stage: stage::<P>, words, shader }
        }
    }

    unsafe extern "C" fn stage<P>(context: *const c_void, index: u64) -> StageView {
        let image = unsafe { &*context.cast::<ProgramImage<P>>() };
        let index = index as usize;
        let stage = &image.stages()[index];
        let plan = image.program();
        let execution = &plan.stages()[index];
        let (shaders, additional) = stage.additional_input(plan, execution);
        let optional = |words: &Option<Vec<u32>>| words.as_deref().map_or(WordSpan::ABSENT, WordSpan::new);
        let (finish_words, finish_name) = stage.finish.as_ref().map_or(
            (WordSpan::ABSENT, Text::ABSENT), |(name, words)| (WordSpan::new(words), Text::new(name)));
        StageView {
            shaders, additional: additional.as_ptr(), scan_add: optional(&stage.scan_add),
            finish_words, finish_name, dispatch: optional(&stage.dispatch),
            shared_bytes: execution.shared_bytes(),
        }
    }

    unsafe extern "C" fn words(shaders: *const ShaderCode, index: u64) -> ShaderWords {
        unsafe { &*shaders.add(index as usize) }.words.as_slice().into()
    }

    unsafe extern "C" fn shader(shaders: *const ShaderCode, index: u64) -> ShaderView {
        unsafe { &*shaders.add(index as usize) }.into()
    }

    impl ShaderCode {
        /// Reads these original words and the optional subgroup rank requirement.
        pub fn code_json(&self) -> Result<String, DecodeError> {
            unsafe { encode_shader(self.into()) }.into_result()
        }
    }

    impl<P> ProgramImage<P> {
        /// Reads every original stage/module; offsets and IDs are local to each module.
        pub fn code_json(&self) -> Result<String, DecodeError> {
            let source = ImageSource { context: ptr::from_ref(self).cast(), ..ImageSource::for_program::<P>() };
            unsafe {
                encode_spirv_image(Text::new(self.program().name()), self.stages().len() as u64,
                    self.program().stages().len() as u64, source)
            }.into_result()
        }
    }
}
#[cfg(feature = "compiler")]
pub use report::{DecodeError, module_json};
#[cfg(feature = "compiler")]
#[doc(hidden)]
pub use report::{ImageSource, SpirvByteEncoding, module_json_file};
