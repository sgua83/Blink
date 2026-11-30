module installer_windows;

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
