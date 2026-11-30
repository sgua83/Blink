#![windows_subsystem = "windows"]
mod payload;
mod windows;
use std::{env, fs::{self, File, OpenOptions}, io::{self, Write}, path::{Path, PathBuf, Component}, process::{Command, ExitCode}};
use std::os::windows::fs::OpenOptionsExt;
use std::os::windows::process::CommandExt;

const VERSION: &str = include_str!("../../../VERSION");
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
fn error(text: impl Into<String>) -> io::Error { io::Error::other(text.into()) }
fn list(root: &Path, directory: &Path, files: &mut Vec<PathBuf>) -> io::Result<()> {
    for entry in fs::read_dir(directory)? {
        let entry = entry?;
        if entry.file_type()?.is_dir() { list(root, &entry.path(), files)?; }
        else if entry.file_type()?.is_file() { files.push(entry.path().strip_prefix(root).unwrap().into()); }
        else { return Err(error("安装包只接受实际文件")); }
    }
    Ok(())
}
fn pack(root: &Path, output: &Path) -> Result<()> {
    let mut files = Vec::new();
    list(root, root, &mut files)?;
    files.sort();
    let image = payload::pack(root, &files)?;
    let mut destination = File::create(output)?;
    destination.write_all(image.as_slice())?;
    destination.sync_all()?;
    println!("PACKED {} files={} bytes={}", output.display(), files.len(), destination.metadata()?.len());
    Ok(())
}

fn relative_path(name: &str) -> io::Result<&Path> {
    let path = Path::new(name);
    if name.is_empty() || !path.components().all(|part| matches!(part, Component::Normal(_))) {
        return Err(error(format!("安装文件必须位于Blink目录内：{name}")));
    }
    Ok(path)
}
// Read the string array owned by the release record, without a second file inventory.
fn installed_files(record: &str) -> Result<Vec<String>> {
    let (_, value) = record.split_once("\"files\"").ok_or_else(|| error("安装记录缺少文件清单"))?;
    let (_, value) = value.split_once(':').ok_or_else(|| error("安装记录files无值"))?;
    let mut chars = value.trim_start().chars().peekable();
    if chars.next() != Some('[') { return Err(error("安装记录files不是数组").into()); }
    let mut result = Vec::new();
    loop {
        while chars.peek().is_some_and(|c| c.is_whitespace()) { chars.next(); }
        if chars.peek() == Some(&']') { break; }
        if chars.next() != Some('"') { return Err(error("安装文件清单不是字符串").into()); }
        let mut text = String::new();
        loop {
            match chars.next().ok_or_else(|| error("安装文件名未结束"))? {
                '"' => break,
                '\\' => match chars.next().ok_or_else(|| error("安装文件名转义未结束"))? {
                    '"' => text.push('"'), '\\' => text.push('\\'), '/' => text.push('/'),
                    'b' => text.push('\u{8}'), 'f' => text.push('\u{c}'), 'n' => text.push('\n'), 'r' => text.push('\r'), 't' => text.push('\t'),
                    'u' => {
                        let digits = chars.by_ref().take(4).collect::<String>();
                        let first = u16::from_str_radix(&digits, 16)?;
                        if (0xd800..=0xdbff).contains(&first) {
                            if chars.next() != Some('\\') || chars.next() != Some('u') { return Err(error("安装文件名Unicode不完整").into()); }
                            let digits = chars.by_ref().take(4).collect::<String>();
                            let second = u16::from_str_radix(&digits, 16)?;
                            for value in char::decode_utf16([first, second]) { text.push(value?); }
                        } else { text.push(char::from_u32(first as u32).ok_or_else(|| error("安装文件名Unicode无效"))?); }
                    }
                    _ => return Err(error("安装文件名转义无效").into()),
                },
                c => text.push(c),
            }
        }
        relative_path(&text)?; result.push(text);
        while chars.peek().is_some_and(|c| c.is_whitespace()) { chars.next(); }
        match chars.peek() { Some(',') => { chars.next(); }, Some(']') => break, _ => return Err(error("安装文件数组未结束").into()) }
    }
    Ok(result)
}
fn install(package: &payload::Package) -> Result<String> {
    let version = std::str::from_utf8(package.file("VERSION")?)?.trim();
    if version != VERSION.trim() { return Err(error("安装内容与安装程序版本不符").into()); }
    let root = PathBuf::from(env::var_os("ProgramFiles").ok_or_else(|| error("缺少ProgramFiles安装根"))?).join("Blink");
    let record = package.file("release.json")?;
    let record_text = std::str::from_utf8(record)?;
    let (_, commit) = record_text.split_once("\"git_commit\"").ok_or_else(|| error("安装记录缺少Git身份"))?;
    let (_, commit) = commit.split_once(':').ok_or_else(|| error("安装记录Git身份无值"))?;
    let record_path = root.join("release.json");
    let version_path = root.join("VERSION");
    if commit.trim_start().starts_with('"') && version_path.try_exists()? && record_path.try_exists()?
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
            for name in installed_files(std::str::from_utf8(&current)?)? {
                if name == "VERSION" || package.entries().any(|entry| entry.name == name) { continue; }
                let file = root.join(relative_path(&name)?);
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
