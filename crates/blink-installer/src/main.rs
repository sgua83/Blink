#![windows_subsystem = "windows"]
mod payload;
mod windows;
use std::{env, fs::{self, OpenOptions}, io, path::{Path, PathBuf}, process::{Command, ExitCode}};
use std::os::windows::fs::OpenOptionsExt;
use std::os::windows::process::CommandExt;

const VERSION: &str = include_str!("../../../VERSION");
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
fn error(text: impl Into<String>) -> io::Error { io::Error::other(text.into()) }
fn pack(root: &Path, output: &Path) -> Result<()> {
    let result = payload::pack(root, output)?;
    println!("PACKED {} files={} bytes={}", output.display(), result.files, result.bytes);
    Ok(())
}

fn install(package: &payload::Package) -> Result<String> {
    let version = std::str::from_utf8(package.file("VERSION")?)?.trim();
    if version != VERSION.trim() { return Err(error("安装内容与安装程序版本不符").into()); }
    let root = PathBuf::from(env::var_os("ProgramFiles").ok_or_else(|| error("缺少ProgramFiles安装根"))?).join("Blink");
    let record = package.file("release.json")?;
    let published = payload::published(record)?;
    let record_path = root.join("release.json");
    let version_path = root.join("VERSION");
    if published && version_path.try_exists()? && record_path.try_exists()?
        && fs::read_to_string(&version_path)?.trim() == version && fs::read(&record_path)? == record {
        windows::configure_path(&root.join("bin"))?;
        println!("ALREADY_INSTALLED {version} {}", root.display());
        return Ok(format!("Blink {version} 已安装，系统PATH已配置。"));
    }
    fs::create_dir_all(&root)?;
    let lease = OpenOptions::new().read(true).write(true).create(true).truncate(false).share_mode(4).open(&version_path)?;
    let empty = lease.metadata()?.len() == 0;
    let mut changed = false;
    let result = (|| -> Result<()> {
        let current = if record_path.try_exists()? { Some(fs::read(&record_path)?) } else { None };
        if let Some(current) = current {
            let installed = payload::installed_files(&current)?;
            for name in installed.names() {
                if name == "VERSION" || package.entries().any(|entry| entry.name == name) { continue; }
                let file = root.join(name);
                if file.is_file() { changed = true; fs::remove_file(file)?; }
            }
        }
        for entry in package.entries() {
            if entry.name == "VERSION" { continue; }
            let file = root.join(entry.name);
            fs::create_dir_all(file.parent().unwrap())?;
            changed = true; fs::write(file, entry.data)?;
        }
        for name in ["bc", "blink", "brun"] {
            let output = Command::new(root.join(format!("bin/{name}.exe"))).arg("--version").creation_flags(0x08000000).output()?;
            let text = String::from_utf8(output.stdout)?;
            if !output.status.success() || !text.trim_end().ends_with(version) { return Err(error(format!("{name}未报告发行版本{version}")).into()); }
            print!("{text}");
        }
        windows::configure_path(&root.join("bin"))?;
        let candidate = root.join("VERSION.installing"); fs::write(&candidate, package.file("VERSION")?)?;
        windows::replace(&candidate, &version_path)?;
        println!("INSTALLED {version} {}", root.display());
        Ok(())
    })();
    if result.is_err() && (changed || empty) && version_path.exists() { fs::remove_file(&version_path)?; }
    drop(lease); result?;
    Ok(format!("Blink {version} 已安装到 {}。\n已配置系统 PATH，新终端可直接运行 bc、blink、brun。", root.display()))
}
fn run(args: &[String]) -> Result<()> {
    if args == ["--version"] { println!("Blink installer {}", VERSION.trim()); return Ok(()); }
    if args.first().is_some_and(|arg| arg == "--pack") && args.len() == 3 { return pack(Path::new(&args[1]), Path::new(&args[2])); }
    if args == ["--refresh-environment"] { return Ok(windows::refresh_environment()?); }
    let quiet = args == ["--quiet"];
    if !args.is_empty() && !quiet { return Err(error("使用：双击安装，或 --quiet 静默安装").into()); }
    if !windows::elevated()? {
        if quiet { return Err(error("静默安装需要由现有管理员入口启动").into()); }
        return windows::elevate();
    }
    let message = install(&payload::Package::open()?)?;
    if !quiet { windows::refresh_environment()?; windows::message(&message, false); }
    Ok(())
}
fn main() -> ExitCode {
    let args = env::args().skip(1).collect::<Vec<_>>();
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(value) => {
            eprintln!("Blink installation failed: {value}");
            if args.is_empty() { windows::message(&format!("Blink 安装失败：{value}"), true); }
            ExitCode::FAILURE
        }
    }
}
