use blink_plugin::Package;
use blanguage::{ExecutableProgram, resource, spirv};
use std::{fs, io, path::{Path, PathBuf}};

fn plugin_image(description: &Path, entry: &str) -> io::Result<PathBuf> {
    Package::open(description)?.artifact(
        "gpu-image", "vulkan", entry, "blink.runtime.gpu-program", 1,
        &[("blink.runtime.gpu-image", 1)], "bll",
    )
}

/// Loads a GPU program from a .bll or the explicitly selected plugin description.
///
/// # Safety
/// The selected package and its executable image must be trusted as native code.
pub unsafe fn load(path: &Path, entry: &str) -> io::Result<spirv::ProgramImage<ExecutableProgram>> {
    let image;
    let input = match path.extension().and_then(|value| value.to_str()) {
        Some("bll") => path,
        Some("blplugin") => {
            image = plugin_image(path, entry)?;
            &image
        }
        _ => return Err(io::Error::new(io::ErrorKind::InvalidInput, "GPU 装入入口需要 .bll 或 .blplugin")),
    };
    let bytes = fs::read(input)?;
    unsafe { resource::gpu_library_entry(&bytes, entry) }
}
