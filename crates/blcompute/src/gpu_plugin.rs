use blanguage::{ExecutableProgram, TemplateProgram, ir::ProgramInterface, resource, spirv};
use std::{ffi::c_void, fs, io, os::windows::ffi::OsStrExt, path::Path};

#[repr(C)]
struct UnitSpan {
    data: *const u16,
    length: usize,
}

impl From<&[u16]> for UnitSpan {
    fn from(units: &[u16]) -> Self {
        Self { data: units.as_ptr(), length: units.len() }
    }
}

#[repr(C)]
struct PluginInputIssue {
    kind: u32,
    detail: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.gpu_plugin::load_gpu_plugin"]
    fn load_gpu_plugin(manifest: UnitSpan, entry: UnitSpan, context: *mut c_void,
        program: unsafe extern "C" fn(*mut c_void, *const u8, usize) -> u32) -> PluginInputIssue;
}

struct GpuEntry<'a> {
    name: &'a str,
    image: Option<spirv::ProgramImage<TemplateProgram>>,
    error: Option<io::Error>,
}

unsafe extern "C" fn read_program(context: *mut c_void, bytes: *const u8, length: usize) -> u32 {
    let entry = unsafe { &mut *context.cast::<GpuEntry<'_>>() };
    let bytes = unsafe { std::slice::from_raw_parts(bytes, length) };
    let image = match unsafe { resource::read_gpu_library(bytes) } {
        Ok(image) => image,
        Err(error) => {
            entry.error = Some(error);
            return 2;
        }
    };
    if image.program().name() != entry.name {
        return 0;
    }
    if entry.image.is_none() {
        entry.image = Some(image);
    }
    1
}

unsafe fn plugin_image(description: &Path, name: &str) -> io::Result<spirv::ProgramImage<ExecutableProgram>> {
    use io::ErrorKind::{InvalidData, InvalidInput, NotFound};
    let mut manifest: Vec<_> = description.as_os_str().encode_wide().collect();
    if manifest.contains(&0) {
        return Err(io::Error::new(InvalidInput, "Plugin path contains a NUL byte"));
    }
    manifest.push(0);
    let entry_name: Vec<_> = name.encode_utf16().collect();
    let mut entry = GpuEntry { name, image: None, error: None };
    let issue = unsafe {
        load_gpu_plugin(manifest[..manifest.len() - 1].into(), entry_name.as_slice().into(),
            std::ptr::from_mut(&mut entry).cast(), read_program)
    };
    let cause = match issue.kind {
        0 => return entry.image.unwrap().executable(name),
        1 => return Err(io::Error::from_raw_os_error(issue.detail as i32)),
        2 => return Err(io::Error::other(format!("B file buffer error {}", issue.detail))),
        3 => "Invalid Blink plugin description",
        4 => "Invalid Blink plugin identity",
        5 => "Invalid Blink plugin artifacts",
        6 => "Plugin directory and declared name differ",
        7 => "The selected artifact must use a relative path and the expected extension",
        8 => "The selected artifact points outside the plugin directory",
        9 => "Missing or invalid plugin dependency",
        10 => "Plugin dependency has multiple providers",
        11 => "Plugin dependency version differs",
        12 => "Missing Blink installation root",
        17 => return Err(io::Error::new(NotFound, format!("Plugin does not export GPU program {name}"))),
        18 => return Err(io::Error::new(InvalidData, format!("More than one GPU program declares {name}"))),
        19 => "GPU plugin entry interface, ABI or requirements differ",
        20 => return Err(entry.error.unwrap()),
        _ => "Unknown Blink plugin input error",
    };
    Err(io::Error::new(InvalidData, format!("{}: {cause}", description.display())))
}

/// Loads a GPU program from a .bll or the explicitly selected plugin description.
///
/// # Safety
/// The selected package and its executable image must be trusted as native code.
pub unsafe fn load(path: &Path, entry: &str) -> io::Result<spirv::ProgramImage<ExecutableProgram>> {
    match path.extension().and_then(|value| value.to_str()) {
        Some("bll") => unsafe { resource::gpu_library_entry(&fs::read(path)?, entry) },
        Some("blplugin") => unsafe { plugin_image(path, entry) },
        _ => Err(io::Error::new(io::ErrorKind::InvalidInput, "GPU 装载需要 .bll 或 .blplugin")),
    }
}
