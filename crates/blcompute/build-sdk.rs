#[cfg(feature = "compiler")]
fn main() -> std::io::Result<()> {
    use std::{env, fs, io, os::windows::fs::OpenOptionsExt, path::PathBuf};

    let _sdk_use = fs::OpenOptions::new().read(true).share_mode(1).open("../../VERSION")?;
    let output = PathBuf::from(env::var_os("OUT_DIR").ok_or("缺少OUT_DIR")
        .map_err(io::Error::other)?);
    println!("cargo:rerun-if-changed=native/compiler_proof.blri");
    fs::copy("native/compiler_proof.blri", output.join("compiler_proof.blri"))?;
    Ok(())
}

#[cfg(not(feature = "compiler"))]
fn main() {}