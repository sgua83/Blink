use serde_json::Value;
use std::{collections::HashSet, fs, io, path::{Component, Path, PathBuf}};

fn invalid(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

pub struct Package {
    root: PathBuf,
    descriptor: Value,
}

pub struct Artifact<'a> {
    package: &'a Package,
    declaration: &'a Value,
    path: PathBuf,
}

fn plugin_name(name: &str) -> bool {
    let mut components = Path::new(name).components();
    matches!(components.next(), Some(Component::Normal(part)) if part == name)
        && components.next().is_none()
}

fn two_part_version(version: &str) -> bool {
    let Some((major, minor)) = version.split_once('.') else { return false; };
    [major, minor].into_iter().all(|part| {
        !part.is_empty() && part.bytes().all(|byte| byte.is_ascii_digit())
    })
}

impl Artifact<'_> {
    pub fn path(&self) -> &Path { &self.path }

    pub fn bind(&self) -> io::Result<()> {
        self.dependencies().map(drop)
    }

    fn dependencies(&self) -> io::Result<Vec<Package>> {
        let requirements = self.declaration["requires"].as_array()
            .ok_or_else(|| invalid("Missing plugin dependencies"))?;
        requirements.iter().map(|requirement| {
            let name = requirement["name"].as_str().filter(|name| plugin_name(name))
                .ok_or_else(|| invalid("Invalid dependency plugin name"))?;
            let provider = self.package.dependency(name)?;
            if let Some(wanted) = requirement.get("version") {
                let wanted = wanted.as_str().filter(|version| two_part_version(version))
                    .ok_or_else(|| invalid("Invalid dependency plugin version"))?;
                if provider.descriptor["version"] != wanted {
                    return Err(invalid(&format!("Plugin {name} requires version {wanted}")));
                }
            }
            Ok(provider)
        }).collect()
    }
}

/// Resolves compiled module archives once per compiler or linker invocation.
/// Source files and runtime library artifacts have their own consumers.
#[derive(Default)]
pub struct ModuleInputs {
    packages: HashSet<PathBuf>,
}

impl ModuleInputs {
    pub fn expand<'a>(&mut self, input: &'a Path) -> io::Result<Vec<std::borrow::Cow<'a, Path>>> {
        use std::borrow::Cow;
        if input.extension().and_then(|value| value.to_str()) != Some("blplugin") {
            return Ok(vec![Cow::Borrowed(input)]);
        }
        let mut paths = Vec::new();
        self.collect(Package::open(input)?, &mut Vec::new(), &mut paths)?;
        Ok(paths.into_iter().map(Cow::Owned).collect())
    }

    fn collect(&mut self, package: Package, active: &mut Vec<PathBuf>, paths: &mut Vec<PathBuf>) -> io::Result<()> {
        if active.contains(&package.root) {
            return Err(invalid(&format!("Cyclic module dependency at {}", package.root.display())));
        }
        if self.packages.contains(&package.root) {
            return Ok(());
        }
        let artifacts = package.named_artifacts("module-library", "windows-x64", "lib")?;
        if artifacts.is_empty() {
            return Err(invalid(&format!("{} has no Windows x64 module archive", package.root.display())));
        }
        active.push(package.root.clone());
        for artifact in artifacts {
            let dependencies = artifact.dependencies()?;
            paths.push(artifact.path);
            for dependency in dependencies {
                self.collect(dependency, active, paths)?;
            }
        }
        active.pop();
        self.packages.insert(package.root);
        Ok(())
    }
}

impl Package {
    pub fn open(path: &Path) -> io::Result<Self> {
        let text = fs::read_to_string(path)?;
        if text.starts_with('\u{feff}') {
            return Err(invalid("plugin.blplugin 必须使用 UTF-8 无 BOM"));
        }
        let descriptor: Value = serde_json::from_str(&text)
            .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
        let identity = match descriptor["schema"].as_u64() {
            Some(1) => descriptor["id"].as_str().is_some_and(|id| !id.is_empty()),
            Some(2) => descriptor["name"].as_str().is_some_and(plugin_name)
                && descriptor["author"].as_str().is_some_and(|author| !author.trim().is_empty())
                && descriptor["version"].as_str().is_some_and(two_part_version),
            _ => false,
        };
        if descriptor["format"] != "blink.plugin" || !identity || !descriptor["artifacts"].is_array() {
            return Err(invalid("Invalid Blink plugin description or identity"));
        }
        let root = path.parent().filter(|parent| !parent.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new(".")).canonicalize()?;
        if descriptor["schema"] == 2 && root.file_name().and_then(|part| part.to_str()) != descriptor["name"].as_str() {
            return Err(invalid("Plugin directory and declared name differ"));
        }
        Ok(Self { root, descriptor })
    }

    pub fn name(&self) -> Option<&str> {
        (self.descriptor["schema"] == 2).then(|| self.descriptor["name"].as_str().unwrap())
    }

    pub fn named_artifacts(&self, kind: &str, target: &str, extension: &str) -> io::Result<Vec<Artifact<'_>>> {
        self.descriptor["artifacts"].as_array().unwrap().iter()
            .filter(|item| item["kind"] == kind && item["target"] == target)
            .map(|item| {
                let path = self.artifact_path(item, extension)?;
                Ok(Artifact { package: self, declaration: item, path })
            })
            .collect()
    }

    fn dependency(&self, name: &str) -> io::Result<Self> {
        // Standard and other categories are installed under the same plugin root.
        let root = self.root.ancestors().skip(1).find(|path| path.file_name().is_some_and(|part| part == "Plugins"))
            .or_else(|| self.root.parent()).expect("package directory has a parent");
        let mut providers = Vec::new();
        let direct = root.join(name).join("plugin.blplugin");
        if direct.try_exists()? { providers.push(direct); }
        for group in fs::read_dir(root)? {
            let group = group?;
            if !group.file_type()?.is_dir() { continue; }
            let dir = group.path();
            if dir.join("plugin.blplugin").try_exists()? { continue; }
            let candidate = dir.join(name).join("plugin.blplugin");
            if candidate.try_exists()? { providers.push(candidate); }
        }
        let [provider] = providers.as_slice() else {
            return Err(invalid(&format!("Expected one installed plugin named {name}, found {}", providers.len())));
        };
        let package = Self::open(provider)?;
        if package.name() == Some(name) {
            Ok(package)
        } else {
            Err(invalid(&format!("Installed dependency does not declare the plugin name {name}")))
        }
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

        self.artifact_path(item, extension)
    }

    fn artifact_path(&self, item: &Value, extension: &str) -> io::Result<PathBuf> {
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
