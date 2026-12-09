use std::{fs::OpenOptions, io, os::windows::fs::OpenOptionsExt};

#[cfg(not(feature = "compiler"))]
fn link_archives() -> io::Result<()> {
    use std::{env, fs::File, path::PathBuf};

    let out = PathBuf::from(env::var_os("OUT_DIR").ok_or_else(|| io::Error::other("缺少OUT_DIR"))?);
    for name in ["blink_value_format", #[cfg(feature = "linker")] "blink_compiled_targets"] {
        let input = format!("native/{name}.lib");
        println!("cargo:rerun-if-changed={input}");
        let mut source = File::open(input)?;
        let mut target = File::create(out.join(format!("{name}.lib")))?;
        io::copy(&mut source, &mut target)?;
        println!("cargo:rustc-link-lib=static:-bundle={name}");
    }
    println!("cargo:rustc-link-search=native={}", out.display());
    Ok(())
}

#[cfg(feature = "compiler")]
fn link_archives() -> io::Result<()> {
    let tool = "native/BBuildInputs.exe";
    println!("cargo:rerun-if-changed={tool}");
    let status = std::process::Command::new(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(tool))
        .status()?;
    if !status.success() {
        return Err(io::Error::other(format!("BBuildInputs failed: {status}")));
    }
    Ok(())
}

fn main() -> io::Result<()> {
    println!("cargo:rerun-if-changed=build-sdk.rs");
    let _sdk_use = OpenOptions::new().read(true).share_mode(1).open("../../VERSION")?;
    link_archives()
}
