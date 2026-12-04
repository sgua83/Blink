use std::{
    io::{self, Write},
    ops::Range,
    os::windows::ffi::OsStrExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

#[path = "../worker_protocol.rs"]
mod worker_protocol;

pub struct Job {
    pub name: &'static str,
    pub source: PathBuf,
    pub root: PathBuf,
    pub output: PathBuf,
    pub inputs: Vec<usize>,
    pub instances: &'static [&'static str],
}

pub struct Archive<'a> {
    pub output: &'a Path,
    pub members: Range<usize>,
}

fn number(bytes: &mut Vec<u8>, value: usize) {
    bytes.extend_from_slice(&(value as u64).to_le_bytes());
}

fn path(bytes: &mut Vec<u8>, value: &Path) {
    let value = value.as_os_str();
    number(bytes, value.encode_wide().count());
    for unit in value.encode_wide() {
        bytes.extend_from_slice(&unit.to_le_bytes());
    }
}

fn indices(bytes: &mut Vec<u8>, values: impl ExactSizeIterator<Item = usize>) {
    number(bytes, values.len());
    for value in values {
        number(bytes, value);
    }
}

// bc bootstrap reads this little-endian request from its standard input.
fn request(modules: &[Job], archives: &[Archive<'_>]) -> Vec<u8> {
    let mut bytes = Vec::new();
    number(&mut bytes, modules.len());
    number(&mut bytes, archives.len());
    for module in modules {
        path(&mut bytes, &module.source);
        path(&mut bytes, &module.root);
        path(&mut bytes, &module.output);
        indices(&mut bytes, module.inputs.iter().copied());
        number(&mut bytes, module.instances.len());
        for name in module.instances {
            number(&mut bytes, name.len());
            bytes.extend_from_slice(name.as_bytes());
        }
    }
    for archive in archives {
        path(&mut bytes, archive.output);
        indices(&mut bytes, archive.members.clone());
    }
    bytes
}

pub fn run(seed: &Path, modules: &[Job], archives: &[Archive<'_>], library: &Path, cargo: jobserver::Client) -> io::Result<()> {
    let bytes = request(modules, archives);
    let compiler = seed.join("bin/bc.exe");
    let mut command = Command::new(&compiler);
    cargo.configure(&mut command);
    let mut child = command
        .arg("bootstrap")
        .env(worker_protocol::BOOTSTRAP_JOBSERVER, "1")
        .env(worker_protocol::BOOTSTRAP_LIBRARY, library)
        .stdin(Stdio::piped())
        .spawn()?;
    let sent = child.stdin.take().expect("configured child stdin").write_all(&bytes);
    let status = child.wait()?;
    if !status.success() {
        return Err(io::Error::other(format!("B引导构建 {} 返回 {status}", compiler.display())));
    }
    sent
}
