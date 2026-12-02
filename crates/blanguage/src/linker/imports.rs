//! Share native import members between static hosts and MSVC.
use super::Result;
use crate::object::{self, HostMembers, NativeImports};
use std::path::Path;

/// 保存已编译模块及其原生导入材料，供C／C++／Rust静态宿主链接。
/// 不读取B源码、不生成执行代码；原生IAT成员不作为B接口模块装入。
pub fn host_archive(inputs: &[impl AsRef<Path>], path: &Path) -> Result<()> {
    let output = {
        let sources = object::library_member_sources(inputs)?;
        let mut members = HostMembers::default();
        let mut imports = NativeImports::default();
        for original in sources.iter().flat_map(|source| source.members()) {
            original.append_host_members(&mut imports, &mut members)?;
        }
        imports.append_archive(Some(&members))?
    };
    if let Some(parent) = path.parent() {
        crate::file_bytes::create_dir_all(parent)?;
    }
    crate::file_bytes::write(&path, &output)?;
    Ok(())
}
