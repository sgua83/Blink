fn main() {
    #[cfg(feature = "compiler")]
    if let Err(error) = compiler_image() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

#[cfg(feature = "compiler")]
fn compiler_image() -> blanguage::build::Result<()> {
    use std::{env, fs, io, path::PathBuf};

    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("bc.manifest");
    println!("cargo:rerun-if-changed={}", manifest.display());
    println!("cargo:rustc-link-arg-bin=bc=/MANIFEST:EMBED");
    println!("cargo:rustc-link-arg-bin=bc=/MANIFESTINPUT:{}", manifest.display());

    let source = PathBuf::from("src/compiler_devices");
    let output = PathBuf::from(env::var_os("OUT_DIR").ok_or("缺少 OUT_DIR")?);
    for name in ["raw_required.b", "raw_required.h"] {
        println!("cargo:rerun-if-changed={}", source.join(name).display());
    }
    let compiler = blanguage::Compiler::bootstrap_worker()?;
    let compiled = compiler.build_entry(
        &source.join("raw_required.b"),
        &source,
        "evaluate",
        blanguage::ast::Target::Gpu,
        &output,
    )?;
    let [image] = compiled
        .programs
        .try_into()
        .map_err(|_| io::Error::other("条件图编译应产生一个可执行 GPU 映像"))?;
    let bytes = image.into_gpu()?.compiler_output_bytes();
    fs::write(output.join("compiler_proof.blri"), bytes)?;
    Ok(())
}
