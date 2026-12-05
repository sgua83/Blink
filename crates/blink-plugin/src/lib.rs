use serde_json::Value;
use std::{fs, io, path::{Component, Path, PathBuf}};

fn invalid(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

pub struct Package {
    root: PathBuf,
    descriptor: Value,
}

impl Package {
    pub fn open(path: &Path) -> io::Result<Self> {
        let text = fs::read_to_string(path)?;
        if text.starts_with('\u{feff}') {
            return Err(invalid("plugin.blplugin 必须使用 UTF-8 无 BOM"));
        }
        let descriptor: Value = serde_json::from_str(&text)
            .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
        if descriptor["format"] != "blink.plugin" || descriptor["schema"] != 1
            || !descriptor["id"].as_str().is_some_and(|id| !id.is_empty())
            || !descriptor["artifacts"].is_array()
        {
            return Err(invalid("不支持的 Blink 插件描述格式或缺少插件 ID／产物列表"));
        }
        let root = path.parent().filter(|parent| !parent.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new(".")).canonicalize()?;
        Ok(Self { root, descriptor })
    }

    pub fn artifact(
        &self,
        kind: &str,
        target: &str,
        entry: &str,
        interface: &str,
        abi: u64,
        available: &[(&str, u64)],
        extension: &str,
    ) -> io::Result<PathBuf> {
        let mut matches = self.descriptor["artifacts"].as_array().unwrap().iter().filter(|item| {
            item["kind"] == kind && item["target"] == target && item["entry"] == entry
        });
        let item = matches.next().ok_or_else(|| invalid("插件未声明所选入口"))?;
        if matches.next().is_some() {
            return Err(invalid("插件重复声明所选入口"));
        }
        if item["interface"] != interface || item["abi"] != abi {
            return Err(invalid("插件入口的接口或 ABI 不匹配"));
        }
        let requirements = item["requires"].as_array().ok_or_else(|| invalid("缺少 requires"))?;
        if requirements.iter().any(|need| !available.iter().any(|(name, abi)| {
            need["interface"] == *name && need["abi"] == *abi
        })) {
            return Err(invalid("插件入口依赖本宿主未提供的接口"));
        }

        let filename = Path::new(item["path"].as_str().ok_or_else(|| invalid("缺少产物路径"))?);
        if filename.extension().and_then(|value| value.to_str()) != Some(extension)
            || filename.components().any(|part| !matches!(part, Component::Normal(_)))
        {
            return Err(invalid("插件产物必须使用包内相对路径及对应文件后缀"));
        }
        let artifact = self.root.join(filename).canonicalize()?;
        if !artifact.starts_with(&self.root) {
            return Err(invalid("插件产物指向包目录之外"));
        }
        Ok(artifact)
    }
}
