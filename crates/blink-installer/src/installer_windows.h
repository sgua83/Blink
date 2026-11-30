module installer_windows;
import installer_payload;

enum InstallerError:u32 {
    None=0; System=1; RegistryValueType=2; RegistryText=3; InstallPath=4; PathLength=5; Elevation=6;
};
struct InstallerStatus { InstallerError error; u32 code; };
struct InstallerElevation { InstallerStatus status; u32 elevated; };

extern "C" InstallerElevation installer_elevation() on cpu;
extern "C" InstallerStatus installer_elevate(address executable) on cpu;
extern "C" void installer_message(address text,u32 failed) on cpu;
extern "C" InstallerStatus installer_replace(address candidate,address destination) on cpu;
extern "C" InstallerStatus installer_configure_path(address binary,u64 units) on cpu;
extern "C" InstallerStatus installer_refresh_environment() on cpu;

enum VersionError:u32 { None=0; Process=1; Output=2; Text=3; Version=4; };
struct VersionOutput { PayloadBytes output; VersionError error; u32 code; };
// A successful result owns the child's unmodified UTF-8 stdout.
extern "C" VersionOutput installer_check_version(address tool,u64 units,PayloadBytes expected) on cpu;
extern "C" void release_version_output(PayloadBytes output) on cpu;

// UTF-8 text is written as UTF-16 on a Windows console and as bytes on redirected output.
extern "C" void installer_write_text(handle stream,PayloadBytes text) on cpu;
