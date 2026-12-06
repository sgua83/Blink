use blanguage::{linker::ImageExportResult, ToolArgument, ToolArguments};
use std::{borrow::Cow, ffi::c_void, io::Write, path::Path, ptr, slice, str};

type Result = std::result::Result<(), Box<dyn std::error::Error>>;

#[repr(C)]
struct LinkCommandHost {
    context: *mut c_void,
    append_input: unsafe extern "C" fn(*mut c_void, usize),
    diagnostic: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    help: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    version: unsafe extern "C" fn(*mut c_void),
    link: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    archive: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    assemble_gpu_library: unsafe extern "C" fn(*mut c_void, ImageBytes) -> AssembledImage,
    host_archive: unsafe extern "C" fn(*mut c_void, usize) -> u32,
    stack_report: unsafe extern "C" fn(*mut c_void, usize, u64, u64) -> u32,
    complete: unsafe extern "C" fn(*mut c_void, usize, *const u8, usize),
    image: unsafe extern "C" fn(*mut c_void, ImageExportResult),
    assemble_image: unsafe extern "C" fn(*mut c_void, ImageBytes, ImageBytes) -> AssembledImage,
    append_image_report: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.link_command::run_link_command"]
    fn run_link_command(arguments: *const ToolArgument, paths: *const c_void, count: usize, host: LinkCommandHost);
}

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

struct LinkInvocation<'a> {
    args: &'a ToolArguments,
    paths: Vec<Cow<'a, Path>>,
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
    let tool_args = ToolArguments::read();
    let arguments = tool_args.native();
    let mut invocation = LinkInvocation {
        args: &tool_args, paths: Vec::new(), result: Ok(()),
        assembled_image: Vec::new(), image_report: Vec::new(),
    };
    let host = LinkCommandHost {
        context: ptr::from_mut(&mut invocation).cast(),
        append_input,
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
    // B consumes the borrowed argument bytes and returns before their owner drops.
    unsafe { run_link_command(arguments.as_ptr(), tool_args.native_paths(), arguments.len(), host); }
    invocation.result?;
    if !invocation.image_report.is_empty() {
        std::io::stdout().lock().write_all(&invocation.image_report)?;
    }
    Ok(())
}

unsafe extern "C" fn append_input(context: *mut c_void, index: usize) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    invocation.paths.push(invocation.args.path(index));
}

unsafe extern "C" fn diagnostic(context: *mut c_void, text: *const u8, length: usize) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    // The message is a complete B UTF-8 literal borrowed for this call.
    let message = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(text, length)) };
    invocation.result = Err(message.to_owned().into());
}

unsafe extern "C" fn help(context: *mut c_void, text: *const u8, length: usize) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    let message = unsafe { slice::from_raw_parts(text, length) };
    invocation.result = std::io::stdout().lock().write_all(message).map_err(Into::into);
}

unsafe extern "C" fn version(context: *mut c_void) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    invocation.result = writeln!(std::io::stdout().lock(), "Blink linker {}", include_str!("../../../VERSION").trim())
        .map_err(Into::into);
}

unsafe fn produce(
    context: *mut c_void,
    output: usize,
    product: impl FnOnce(&[Cow<'_, Path>], &Path) -> Result,
) -> u32 {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    let path = invocation.args.path(output);
    invocation.result = product(&invocation.paths, &path);
    u32::from(invocation.result.is_ok())
}

fn module_inputs<'a>(inputs: &'a [Cow<'_, Path>]) -> std::io::Result<Vec<Cow<'a, Path>>> {
    let mut modules = blink_plugin::ModuleInputs::default();
    let mut paths = Vec::new();
    for input in inputs {
        paths.extend(modules.expand(input)?);
    }
    Ok(paths)
}

unsafe extern "C" fn link(context: *mut c_void, output: usize) -> u32 {
    unsafe { produce(context, output, |inputs, path| blanguage::linker::link_inputs(&module_inputs(inputs)?, path)) }
}

unsafe extern "C" fn archive(context: *mut c_void, output: usize) -> u32 {
    unsafe { produce(context, output, |inputs, path| blanguage::object::archive(inputs, path)) }
}

unsafe extern "C" fn assemble_gpu_library(context: *mut c_void, image: ImageBytes) -> AssembledImage {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    invocation.publish_image(blanguage::linker::gpu_library(unsafe { image.as_slice() }))
}

unsafe extern "C" fn host_archive(context: *mut c_void, output: usize) -> u32 {
    unsafe { produce(context, output, |inputs, path| blanguage::linker::host_archive(inputs, path)) }
}

unsafe extern "C" fn stack_report(context: *mut c_void, output: usize, budget: u64, has_budget: u64) -> u32 {
    let budget = (has_budget != 0).then_some(budget);
    unsafe { produce(context, output, |inputs, path| blanguage::linker::write_stack_report(&module_inputs(inputs)?, path, budget)) }
}

unsafe extern "C" fn complete(context: *mut c_void, output: usize, text: *const u8, length: usize) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    let label = unsafe { str::from_utf8_unchecked(slice::from_raw_parts(text, length)) };
    let path = invocation.args.path(output);
    invocation.result = writeln!(std::io::stdout().lock(), "{label} {} input(s) -> {}", invocation.paths.len(), path.display())
        .map_err(Into::into);
}

unsafe extern "C" fn image(context: *mut c_void, result: ImageExportResult) {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    if invocation.result.is_ok() {
        invocation.result = result.into_result();
    }
}

unsafe extern "C" fn assemble_image(
    context: *mut c_void, image: ImageBytes, contracts: ImageBytes,
) -> AssembledImage {
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    let result = module_inputs(&invocation.paths[1..]).map_err(Into::into).and_then(|inputs| {
        // B owns the original compiled snapshot until assembly and the output write finish.
        blanguage::linker::cpu_image(unsafe { image.as_slice() }, unsafe { contracts.as_slice() }, &inputs)
    });
    invocation.publish_image(result)
}

impl LinkInvocation<'_> {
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
    let invocation = unsafe { &mut *context.cast::<LinkInvocation<'_>>() };
    let bytes = unsafe { slice::from_raw_parts(data, length) };
    invocation.image_report.extend_from_slice(bytes);
}
