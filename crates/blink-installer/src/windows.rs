use std::{ffi::OsStr, io, os::windows::ffi::OsStrExt, path::Path};

#[repr(C)]
struct Status { error: u32, code: u32 }
#[repr(C)]
struct Elevation { status: Status, elevated: u32 }

unsafe extern "C" {
    #[link_name = "installer_windows::installer_elevation"]
    fn token_elevation() -> Elevation;
    #[link_name = "installer_windows::installer_elevate"]
    fn request_elevation(executable: *const u16) -> Status;
    #[link_name = "installer_windows::installer_message"]
    fn show_message(text: *const u16, failed: u32);
    #[link_name = "installer_windows::installer_replace"]
    fn replace_owned(candidate: *const u16, destination: *const u16) -> Status;
    #[link_name = "installer_windows::installer_configure_path"]
    fn set_install_path(binary: *const u16, units: u64) -> Status;
    #[link_name = "installer_windows::installer_refresh_environment"]
    fn notify_environment() -> Status;
}

impl Status {
    fn finish(self) -> io::Result<()> {
        match self.error {
            0 => Ok(()),
            1 => Err(io::Error::from_raw_os_error(self.code as i32)),
            2 => Err(io::Error::other("机器PATH不是Windows字符串")),
            3 => Err(io::Error::other("机器PATH不是合法UTF-16")),
            4 => Err(io::Error::other("安装路径不是Unicode")),
            5 => Err(io::Error::other("机器PATH长度超过Windows注册表字段范围")),
            _ => Err(io::Error::other(format!("Windows管理员授权未完成：{}", self.code as i32))),
        }
    }
}

fn wide(text: impl AsRef<OsStr>) -> Vec<u16> { text.as_ref().encode_wide().chain([0]).collect() }

pub fn elevated() -> io::Result<bool> {
    let result = unsafe { token_elevation() };
    result.status.finish()?;
    Ok(result.elevated != 0)
}

pub fn elevate() -> super::Result<()> {
    let executable = wide(std::env::current_exe()?);
    Ok(unsafe { request_elevation(executable.as_ptr()) }.finish()?)
}

pub fn message(text: &str, failed: bool) {
    unsafe { show_message(wide(text).as_ptr(), u32::from(failed)) };
}

pub fn replace(candidate: &Path, destination: &Path) -> io::Result<()> {
    unsafe { replace_owned(wide(candidate).as_ptr(), wide(destination).as_ptr()) }.finish()
}

pub fn configure_path(binary: &Path) -> io::Result<()> {
    let path = binary.as_os_str().encode_wide().collect::<Vec<_>>();
    unsafe { set_install_path(path.as_ptr(), path.len() as u64) }.finish()?;
    println!("PATH_CONFIGURED {}", binary.display());
    Ok(())
}

pub fn refresh_environment() -> io::Result<()> {
    unsafe { notify_environment() }.finish()
        .map_err(|error| io::Error::other(format!("Windows未完成环境更新通知：{error}")))?;
    println!("ENVIRONMENT_REFRESHED");
    Ok(())
}
