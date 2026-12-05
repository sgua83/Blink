use blink_plugin::Package;
use blanguage::{ExecutableProgram, ir::ProgramInterface, resource, spirv};
use std::{fs, io, path::Path};

unsafe fn plugin_image(description: &Path, entry: &str) -> io::Result<spirv::ProgramImage<ExecutableProgram>> {
    let package = Package::open(description)?;
    if package.name().is_none() {
        let path = package.artifact(
            "gpu-image", "vulkan", entry, "blink.runtime.gpu-program", 1,
            &[("blink.runtime.gpu-image", 1)], "bll",
        )?;
        return unsafe { resource::gpu_library_entry(&fs::read(path)?, entry) };
    }
    let artifacts = package.named_artifacts("gpu-image", "vulkan", "bll")?;
    let mut selected = None;
    for artifact in &artifacts {
        let bytes = fs::read(artifact.path())?;
        let image = unsafe { resource::read_gpu_library(&bytes) }?;
        if image.program().name() != entry { continue; }
        if selected.is_some() {
            return Err(io::Error::new(io::ErrorKind::InvalidData,
                format!("More than one GPU program declares {entry}")));
        }
        selected = Some((artifact, image));
    }
    let (artifact, image) = selected.ok_or_else(|| io::Error::new(
        io::ErrorKind::NotFound, format!("Plugin does not export GPU program {entry}"),
    ))?;
    artifact.bind()?;
    image.executable(entry)
}

/// Loads a GPU program from a .bll or the explicitly selected plugin description.
///
/// # Safety
/// The selected package and its executable image must be trusted as native code.
pub unsafe fn load(path: &Path, entry: &str) -> io::Result<spirv::ProgramImage<ExecutableProgram>> {
    match path.extension().and_then(|value| value.to_str()) {
        Some("bll") => unsafe { resource::gpu_library_entry(&fs::read(path)?, entry) },
        Some("blplugin") => unsafe { plugin_image(path, entry) },
        _ => Err(io::Error::new(io::ErrorKind::InvalidInput, "GPU 装入需要 .bll 或 .blplugin")),
    }
}
