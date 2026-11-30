use std::{env, fs, io, os::windows::ffi::OsStrExt, path::{Path, PathBuf}, slice};

#[derive(Clone, Copy)]
#[repr(C)]
struct Bytes { data: *const u8, length: u64 }

impl Bytes {
    fn borrow(data: &[u8]) -> Self {
        Self { data: data.as_ptr(), length: data.len() as u64 }
    }
}

#[repr(C)]
struct SourceFile { name: Bytes, path: *const u16, units: u64 }

#[repr(C)]
struct RawEntry { name: Bytes, data: Bytes }

#[repr(C)]
pub(super) struct Buffer { bytes: Bytes, error: u32, os_error: u32 }

#[repr(C)]
struct OpenPayload { content: Buffer, stub_length: u64, entries: u32 }

#[repr(C)]
struct Cursor { offset: u64, remaining: u32 }

unsafe extern "C" {
    #[link_name = "installer_payload::pack_files"]
    fn pack_files(stub: Bytes, files: *const SourceFile, count: u32) -> Buffer;
    #[link_name = "installer_payload::open_payload"]
    fn open_payload(image: Bytes) -> OpenPayload;
    #[link_name = "installer_payload::next_payload_entry"]
    fn next_entry(content: Bytes, cursor: &mut Cursor) -> RawEntry;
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

    pub(super) fn as_slice(&self) -> &[u8] {
        unsafe { slice::from_raw_parts(self.bytes.data, self.bytes.length as usize) }
    }
}

impl Drop for Buffer {
    fn drop(&mut self) { unsafe { release_payload(self.bytes) }; }
}

pub(super) fn pack(root: &Path, files: &[PathBuf]) -> super::Result<Buffer> {
    let names = files.iter().map(|relative| relative.to_str()
        .map(|name| name.replace('\\', "/"))
        .ok_or_else(|| super::error("安装文件名不是UTF-8"))).collect::<io::Result<Vec<_>>>()?;
    let paths = files.iter().map(|relative|
        root.join(relative).as_os_str().encode_wide().chain([0]).collect::<Vec<_>>()
    ).collect::<Vec<_>>();
    let inputs = names.iter().zip(&paths).map(|(name, path)| SourceFile {
        name: Bytes::borrow(name.as_bytes()), path: path.as_ptr(), units: (path.len() - 1) as u64,
    }).collect::<Vec<_>>();
    let stub = fs::read(env::current_exe()?)?;
    let count = u32::try_from(inputs.len())?;
    Ok(unsafe { pack_files(Bytes::borrow(&stub), inputs.as_ptr(), count) }.checked()?)
}

pub(super) struct Entry<'a> { pub(super) name: &'a str, pub(super) data: &'a [u8] }
pub(super) struct Package { content: Buffer, count: u32 }

impl Package {
    pub(super) fn open() -> super::Result<Self> {
        Self::from_image(&fs::read(env::current_exe()?)?)
    }

    pub(super) fn from_image(input: &[u8]) -> super::Result<Self> {
        let OpenPayload { content, entries, .. } = unsafe { open_payload(Bytes::borrow(input)) };
        Ok(Self { content: content.checked()?, count: entries })
    }

    pub(super) fn entries(&self) -> impl Iterator<Item = Entry<'_>> {
        let mut cursor = Cursor { offset: 4, remaining: self.count };
        std::iter::from_fn(move || {
            if cursor.remaining == 0 { return None; }
            let entry = unsafe { next_entry(self.content.bytes, &mut cursor) };
            // The Blink reader validated the complete payload and each UTF-8 name.
            // These views retain the immutable payload for the iterator lifetime.
            let name = unsafe { slice::from_raw_parts(entry.name.data, entry.name.length as usize) };
            let data = unsafe { slice::from_raw_parts(entry.data.data, entry.data.length as usize) };
            Some(Entry { name: unsafe { std::str::from_utf8_unchecked(name) }, data })
        })
    }

    pub(super) fn file(&self, name: &str) -> super::Result<&[u8]> {
        self.entries().find(|entry| entry.name == name).map(|entry| entry.data)
            .ok_or_else(|| super::error(format!("安装包缺少{name}")).into())
    }
}
