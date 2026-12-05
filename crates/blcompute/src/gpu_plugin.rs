use blanguage::{ExecutableProgram, resource, spirv};
use std::{fs, io, path::{Component, Path, PathBuf}};

const GPU_INTERFACE: &str = "blink.runtime.gpu-program";
const GPU_RUNTIME: &str = "blink.runtime.gpu-image";

fn invalid(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

fn plugin_image(description: &Path, entry: &str) -> io::Result<PathBuf> {
    let text = fs::read_to_string(description)?;
    if text.starts_with('\u{feff}') {
        return Err(invalid("plugin.blplugin 必须使用 UTF-8 无 BOM"));
    }
    let plugin: serde_json::Value = serde_json::from_str(&text)
        .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
    if plugin["format"] != "blink.plugin" || plugin["schema"] != 1
        || !plugin["id"].as_str().is_some_and(|id| !id.is_empty())
    {
        return Err(invalid("不支持的 Blink 插件描述格式或缺少插件 ID"));
    }
    let entries = plugin["artifacts"].as_array().ok_or_else(|| invalid("缺少 artifacts"))?;
    let mut matches = entries.iter().filter(|item| {
        item["kind"] == "gpu-image" && item["target"] == "vulkan" && item["entry"] == entry
    });
    let item = matches.next().ok_or_else(|| invalid("插件未声明所选 Vulkan 入口"))?;
    if matches.next().is_some() {
        return Err(invalid("插件重复声明所选 Vulkan 入口"));
    }
    if item["interface"] != GPU_INTERFACE || item["abi"] != 1 {
        return Err(invalid("不支持的 GPU 程序接口"));
    }
    let requirements = item["requires"].as_array().ok_or_else(|| invalid("缺少 requires"))?;
    if requirements.iter().any(|need| need["interface"] != GPU_RUNTIME || need["abi"] != 1) {
        return Err(invalid("GPU 入口依赖本运行入口未提供的接口"));
    }
    let path = Path::new(item["path"].as_str().ok_or_else(|| invalid("缺少 GPU 库路径"))?);
    if path.extension().and_then(|value| value.to_str()) != Some("bll")
        || path.components().any(|part| !matches!(part, Component::Normal(_)))
    {
        return Err(invalid("GPU 库必须是包内的相对 .bll 路径"));
    }
    let root = description.parent().filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new(".")).canonicalize()?;
    let image = root.join(path).canonicalize()?;
    if !image.starts_with(&root) {
        return Err(invalid("GPU 库指向插件目录之外"));
    }
    Ok(image)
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
        _ => return Err(invalid("GPU 装入入口需要 .bll 或 .blplugin")),
    };
    let bytes = fs::read(input)?;
    unsafe { resource::gpu_library_entry(&bytes, entry) }
}