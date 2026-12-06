use blanguage::{PluginInputIssue, linker::ImageExportResult};
use std::{
    borrow::Cow, ffi::{OsString, c_void}, io::Write,
    os::windows::ffi::OsStringExt, path::Path, ptr, slice, str,
};

type Result = std::result::Result<(), Box<dyn std::error::Error>>;

#[repr(C)]
struct LinkCommandHost {
    context: *mut c_void,
    append_input: unsafe extern "C" fn(*mut c_void, CommandPath),
    plugin_failure: unsafe extern "C" fn(*mut c_void, CommandPath, PluginInputIssue),
    diagnostic: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    help: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    version: unsafe extern "C" fn(*mut c_void),
    link: unsafe extern "C" fn(*mut c_void, CommandPath) -> u32,
    archive: unsafe extern "C" fn(*mut c_void, CommandPath) -> u32,
    assemble_gpu_library: unsafe extern "C" fn(*mut c_void, ImageBytes) -> AssembledImage,
    host_archive: unsafe extern "C" fn(*mut c_void, CommandPath) -> u32,
    stack_report: unsafe extern "C" fn(*mut c_void, CommandPath, u64, u64) -> u32,
    complete: unsafe extern "C" fn(*mut c_void, CommandPath, u64, *const u8, usize),
    image: unsafe extern "C" fn(*mut c_void, ImageExportResult),
    assemble_image: unsafe extern "C" fn(*mut c_void, ImageBytes, ImageBytes) -> AssembledImage,
    append_image_report: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.link_command::run_link_command"]
    fn run_link_command(host: LinkCommandHost);
}

#[derive(Clone, Copy)]
#[repr(C)]
struct ImageBytes {
    data: *const u8,
    length: usize,
}

impl ImageBytes {
    unsafe fn as_slice(&self) -> &[u8] {
        unsafe { slice::from_raw_parts(self.data, self.length) }
    }
}

#[repr(C)]
struct AssembledImage {
    image: ImageBytes,
    status: u32,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct WidePath {
    data: *const u16,
    length: usize,
}

// Mirrors the B ImageExportPath used by the command and image writer.
#[derive(Clone, Copy)]
#[repr(C)]
struct CommandPath {
    wide: WidePath,
    encoded: ImageBytes,
    text: bool,
}

impl CommandPath {
    // The path encodings must remain live during this borrow.
    unsafe fn path(&self) -> Cow<'_, Path> {
        if self.text {
            let name = unsafe { str::from_utf8_unchecked(self.encoded.as_slice()) };
            return Cow::Borrowed(Path::new(name));
        }
        let wide = unsafe { slice::from_raw_parts(self.wide.data, self.wide.length) };
        Cow::Owned(OsString::from_wide(wide).into())
    }
}

struct LinkInvocation {
    paths: Vec<CommandPath>,
    result: Result,
    assembled_image: Vec<u8>,
    image_report: Vec<u8>,
}

#[unsafe(no_mangle)]
pub extern "C" fn blink_linker_run() -> u32 {
    match run() {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("{e}");
            1
        }
    }
}

fn run() -> Result {
    let mut invocation = LinkInvocation {
        paths: Vec::new(), result: Ok(()),
        assembled_image: Vec::new(), image_report: Vec::new(),
    };
    let host = LinkCommandHost {
        context: ptr::from_mut(&mut invocation).cast(),
        append_input,
        plugin_failure,
        diagnostic,
        help,
        version,
        link,
        archive,
        assemble_gpu_library,
        host_archive,
        stack_report,
        complete,
        image,
        assemble_image,
        append_image_report,
    };
    // Only the synchronous callbacks read the paths borrowed from the B command.
    unsafe { run_link_command(host); }
    invocation.result?;
    if !invocation.image_report.is_empty() {
        std::io::stdout().lock().write_all(&invocation.image_report)?;
    }
    Ok(())
}

unsafe extern "C" fn append_input(context: *mut c_void, path: CommandPath) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    invocation.paths.push(path);
}

unsafe extern "C" fn diagnostic(context: *mut c_void, text: *const u8, length: usize) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    // The message is a complete B UTF-8 literal borrowed for this call.
    let message = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(text, length)) };
    invocation.result = Err(message.to_owned().into());
}

unsafe extern "C" fn help(context: *mut c_void, text: *const u8, length: usize) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    let message = unsafe { slice::from_raw_parts(text, length) };
    invocation.result = std::io::stdout().lock().write_all(message).map_err(Into::into);
}

unsafe extern "C" fn version(context: *mut c_void) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    invocation.result = writeln!(std::io::stdout().lock(), "Blink linker {}", include_str!("../../../VERSION").trim())
        .map_err(Into::into);
}

unsafe fn produce(
    context: *mut c_void,
    output: CommandPath,
    product: impl FnOnce(&[Cow<'_, Path>], &Path) -> Result,
) -> u32 {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    let path = unsafe { output.path() };
    let inputs: Vec<_> = invocation.paths.iter().map(|input| unsafe { input.path() }).collect();
    invocation.result = product(&inputs, &path);
    u32::from(invocation.result.is_ok())
}

unsafe extern "C" fn plugin_failure(context: *mut c_void, input: CommandPath, issue: PluginInputIssue) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    invocation.result = issue.into_result(&unsafe { input.path() }).map_err(Into::into);
}

unsafe extern "C" fn link(context: *mut c_void, output: CommandPath) -> u32 {
    unsafe { produce(context, output, |inputs, path| blanguage::linker::link_inputs(inputs, path)) }
}

unsafe extern "C" fn archive(context: *mut c_void, output: CommandPath) -> u32 {
    unsafe { produce(context, output, |inputs, path| blanguage::object::archive(inputs, path)) }
}

unsafe extern "C" fn assemble_gpu_library(context: *mut c_void, image: ImageBytes) -> AssembledImage {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    invocation.publish_image(blanguage::linker::gpu_library(unsafe { image.as_slice() }))
}

unsafe extern "C" fn host_archive(context: *mut c_void, output: CommandPath) -> u32 {
    unsafe { produce(context, output, |inputs, path| blanguage::linker::host_archive(inputs, path)) }
}

unsafe extern "C" fn stack_report(context: *mut c_void, output: CommandPath, budget: u64, has_budget: u64) -> u32 {
    let budget = (has_budget != 0).then_some(budget);
    unsafe { produce(context, output, |inputs, path| blanguage::linker::write_stack_report(inputs, path, budget)) }
}

unsafe extern "C" fn complete(context: *mut c_void, output: CommandPath, inputs: u64, text: *const u8, length: usize) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    let label = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(text, length)) };
    let path = unsafe { output.path() };
    invocation.result = writeln!(std::io::stdout().lock(), "{label} {inputs} input(s) -> {}", path.display())
        .map_err(Into::into);
}

unsafe extern "C" fn image(context: *mut c_void, result: ImageExportResult) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    if invocation.result.is_ok() {
        invocation.result = result.into_result();
    }
}

unsafe extern "C" fn assemble_image(
    context: *mut c_void, image: ImageBytes, contracts: ImageBytes,
) -> AssembledImage {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    let paths: Vec<_> = invocation.paths.iter().map(|input| unsafe { input.path() }).collect();
    // B owns the original compiled snapshot until assembly and the output write finish.
    let result = blanguage::linker::cpu_image(unsafe { image.as_slice() }, unsafe { contracts.as_slice() }, &paths);
    invocation.publish_image(result)
}

impl LinkInvocation {
    fn publish_image(&mut self, result: std::result::Result<Vec<u8>, Box<dyn std::error::Error>>) -> AssembledImage {
        match result {
            Ok(bytes) => {
                self.assembled_image = bytes;
                let image = ImageBytes {
                    data: self.assembled_image.as_ptr(),
                    length: self.assembled_image.len(),
                };
                AssembledImage { image, status: 0 }
            }
            Err(error) => {
                self.result = Err(error);
                AssembledImage { image: ImageBytes { data: ptr::null(), length: 0 }, status: 1 }
            }
        }
    }
}

unsafe extern "C" fn append_image_report(context: *mut c_void, data: *const u8, length: usize) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation>() };
    let bytes = unsafe { slice::from_raw_parts(data, length) };
    invocation.image_report.extend_from_slice(bytes);
}
