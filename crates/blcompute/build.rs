fn main() {
    #[cfg(feature = "compiler")]
    {
        let manifest = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("bc.manifest");
        println!("cargo:rerun-if-changed={}", manifest.display());
        println!("cargo:rustc-link-arg-bin=bc=/MANIFEST:EMBED");
        println!("cargo:rustc-link-arg-bin=bc=/MANIFESTINPUT:{}", manifest.display());
    }
}
