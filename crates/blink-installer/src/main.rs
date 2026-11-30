#![windows_subsystem = "windows"]
mod payload;
mod windows;
use std::{env, io, path::{Path, PathBuf}, process::ExitCode};

const VERSION: &str = include_str!("../../../VERSION");
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
fn error(text: impl Into<String>) -> io::Error { io::Error::other(text.into()) }
fn pack(root: &Path, output: &Path) -> Result<()> {
    let result = payload::pack(root, output)?;
    println!("PACKED {} files={} bytes={}", output.display(), result.files, result.bytes);
    Ok(())
}

fn install(package: &payload::Package) -> Result<String> {
    let version = VERSION.trim();
    let root = env::var_os("ProgramFiles").map(|base| PathBuf::from(base).join("Blink"));
    let already = package.install(root.as_deref(), version)?;
    let root = root.as_ref().unwrap();
    if already {
        println!("ALREADY_INSTALLED {version} {}", root.display());
        return Ok(format!("Blink {version} 已安装，系统PATH已配置。"));
    }
    println!("INSTALLED {version} {}", root.display());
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
