module installer_install;
import installer_payload;
import blink.windows.path_core;

enum InstallError:u32 {
    None=0; System=1; VersionMissing=2; VersionText=3; VersionMismatch=4; RootMissing=5;
    RecordMissing=6; Record=7; Output=8; ToolText=9; ToolVersion=10; Path=11;
};
struct InstallResult { InstallError error; u32 code; u32 tool; bool already; };

// The validated package and NUL-terminated root are borrowed until the installation ends.
// A null root indicates that ProgramFiles was absent in the calling process.
extern "C" InstallResult install_release(PayloadBytes content,u32 count,UnitSpan root,PayloadBytes expected) on cpu;
