use blink_plugin::Package;
use std::{
    ffi::{c_char, c_void},
    io,
    os::windows::ffi::OsStrExt,
    process::ExitCode,
};

#[link(name = "kernel32")]
unsafe extern "system" {
    fn LoadLibraryExW(path: *const u16, reserved: *mut c_void, flags: u32) -> *mut c_void;
    fn GetProcAddress(module: *mut c_void, symbol: *const c_char) -> Option<unsafe extern "system" fn()>;
    fn FreeLibrary(module: *mut c_void) -> i32;
}

fn run() -> io::Result<u32> {
    let executable = std::env::current_exe()?;
    let root = executable.parent().and_then(std::path::Path::parent)
        .ok_or_else(|| io::Error::other("Blink 工具缺少安装根"))?;
    let package = Package::open(&root.join("Plugins/BlinkLinker/plugin.blplugin"))?;
    let image = match package.name() {
        Some("BlinkLinker") => {
            let artifacts = package.named_artifacts("host-library", "windows-x64", "dll")?;
            let [artifact] = artifacts.as_slice() else {
                return Err(io::Error::new(io::ErrorKind::InvalidData, "BlinkLinker requires one Windows x64 library"));
            };
            artifact.bind()?;
            artifact.path().to_owned()
        }
        Some(_) => return Err(io::Error::new(io::ErrorKind::InvalidData, "Expected the BlinkLinker plugin")),
        None => package.artifact(
            "host-library", "windows-x64", "blink_linker_run", "blink.linker.command", 1, &[], "dll",
        )?,
    };
    let path: Vec<u16> = image.as_os_str().encode_wide().chain(Some(0)).collect();
    const SEARCH_LIBRARY_DIRECTORY: u32 = 0x0000_0100;
    const SEARCH_DEFAULT_DIRECTORIES: u32 = 0x0000_1000;
    let module = unsafe {
        LoadLibraryExW(path.as_ptr(), std::ptr::null_mut(),
            SEARCH_LIBRARY_DIRECTORY | SEARCH_DEFAULT_DIRECTORIES)
    };
    if module.is_null() {
        return Err(io::Error::last_os_error());
    }

    let result = unsafe { GetProcAddress(module, c"blink_linker_run".as_ptr()) }
        .ok_or_else(io::Error::last_os_error)
        .map(|value| {
            let run: unsafe extern "C" fn() -> u32 = unsafe { std::mem::transmute(value) };
            unsafe { run() }
        });
    let released = unsafe { FreeLibrary(module) };
    let exit = result?;
    if released == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(exit)
}

fn main() -> ExitCode {
    match run() {
        Ok(code) => ExitCode::from(code as u8),
        Err(error) => {
            eprintln!("{error}");
            ExitCode::FAILURE
        }
    }
}
