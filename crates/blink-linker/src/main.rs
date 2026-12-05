use std::process::ExitCode;

#[link(name = "blinklinker", kind = "raw-dylib")]
unsafe extern "C" {
    fn blink_linker_run() -> u32;
}

fn main() -> ExitCode {
    ExitCode::from(unsafe { blink_linker_run() } as u8)
}
