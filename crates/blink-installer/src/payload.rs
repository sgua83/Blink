use std::{env, fs, io, os::windows::ffi::OsStrExt, path::Path};

#[derive(Clone, Copy)]
#[repr(C)]
struct Bytes { data: *const u8, length: u64 }

impl Bytes {
    fn borrow(data: &[u8]) -> Self {
        Self { data: data.as_ptr(), length: data.len() as u64 }
    }
}

#[repr(C)]
struct UnitSpan { data: *const u16, length: u64 }

#[repr(C)]
pub(super) struct PackResult { error: u32, pub(super) files: u32, pub(super) bytes: u64 }

#[repr(C)]
pub(super) struct Buffer { bytes: Bytes, error: u32, os_error: u32 }

#[repr(C)]
struct OpenPayload { content: Buffer, stub_length: u64, entries: u32 }

unsafe extern "C" {
    #[link_name = "installer_files::pack_directory"]
    fn pack_directory(root: UnitSpan, output: *const u16, output_units: u64) -> PackResult;
    #[link_name = "installer_payload::open_payload"]
    fn open_payload(image: Bytes) -> OpenPayload;
    #[link_name = "installer_payload::release_payload"]
    fn release_payload(bytes: Bytes);
}

impl Buffer {
    fn checked(self) -> io::Result<Self> {
        if self.error == 0 { return Ok(self); }
        if self.os_error != 0 { return Err(io::Error::from_raw_os_error(self.os_error as i32)); }
        Err(io::Error::other(match self.error {
            1 => "安装程序没有Blink安装内容",
            2 => "安装内容长度与程序不符",
            3 => "安装文件名无效或不在Blink目录内",
            4 => "安装载荷内存分配失败",
            5 => "安装内容无法压缩",
            6 => "解压长度与安装内容不符",
            _ => "安装载荷文件读取失败",
        }))
    }

}

impl Drop for Buffer {
    fn drop(&mut self) { unsafe { release_payload(self.bytes) }; }
}

pub(super) fn pack(root: &Path, destination: &Path) -> io::Result<PackResult> {
    let input = root.as_os_str().encode_wide().collect::<Vec<_>>();
    let output = destination.as_os_str().encode_wide().chain([0]).collect::<Vec<_>>();
    let span = UnitSpan { data: input.as_ptr(), length: input.len() as u64 };
    let result = unsafe { pack_directory(span, output.as_ptr(), (output.len() - 1) as u64) };
    if result.error != 0 { return Err(io::Error::from_raw_os_error(result.error as i32)); }
    Ok(result)
}

pub(super) struct Package { content: Buffer, count: u32 }

impl Package {
    pub(super) fn open() -> super::Result<Self> {
        Self::from_image(&fs::read(env::current_exe()?)?)
    }

    pub(super) fn from_image(input: &[u8]) -> super::Result<Self> {
        let OpenPayload { content, entries, .. } = unsafe { open_payload(Bytes::borrow(input)) };
        Ok(Self { content: content.checked()?, count: entries })
    }
}

fn record_error(error: u32) -> io::Error {
    io::Error::other(match error {
        1 => "安装记录不是UTF-8",
        2 => "安装记录缺少文件清单",
        3 => "安装记录files无值",
        4 => "安装记录files不是数组",
        5 => "安装文件清单不是字符串",
        6 => "安装文件名未结束",
        7 => "安装文件名转义无效",
        8 => "安装文件名Unicode无效",
        9 => "安装文件必须位于Blink目录内",
        10 => "安装文件数组未结束",
        11 => "安装记录内存分配失败",
        12 => "安装记录缺少Git身份",
        _ => "安装记录Git身份无值",
    })
}

#[repr(C)]
struct InstallResult { error: u32, code: u32, tool: u32, already: bool }

unsafe extern "C" {
    #[link_name = "installer_install::install_release"]
    fn install_release(content: Bytes, count: u32, root: UnitSpan, expected: Bytes) -> InstallResult;
}

impl Package {
    pub(super) fn install(&self, root: Option<&Path>, version: &str) -> io::Result<bool> {
        let wide = root.map(|path| path.as_os_str().encode_wide().chain([0]).collect::<Vec<_>>());
        let root = match wide.as_ref() {
            Some(path) => UnitSpan { data: path.as_ptr(), length: (path.len() - 1) as u64 },
            None => UnitSpan { data: std::ptr::null(), length: 0 },
        };
        let result = unsafe { install_release(self.content.bytes, self.count, root, Bytes::borrow(version.as_bytes())) };
        match result.error {
            0 => Ok(result.already),
            1 => Err(io::Error::from_raw_os_error(result.code as i32)),
            2 => Err(io::Error::other("安装包缺少VERSION")),
            3 => Err(io::Error::other("VERSION不是UTF-8")),
            4 => Err(io::Error::other("安装内容与安装程序版本不符")),
            5 => Err(io::Error::other("缺少ProgramFiles安装根")),
            6 => Err(io::Error::other("安装包缺少release.json")),
            7 => Err(record_error(result.code)),
            8 => Err(io::Error::other("无法完成安装文件或工具输出的读写")),
            9 => Err(io::Error::other("工具版本输出不是UTF-8")),
            10 => {
                let name = ["bc", "blink", "brun"][result.tool as usize];
                Err(io::Error::other(format!("{name}未报告发行版本{version}")))
            }
            _ => Err(super::windows::install_path_error(result.code)),
        }
    }
}
