module installer_files;
import installer_payload;
import blink.windows.path_core;

struct PackResult { u32 error; u32 files; u64 bytes; };
extern "C" PackResult pack_directory(UnitSpan root,address output,u64 output_units) on cpu;

// A successful text conversion owns its UTF-8 allocation.
extern "C" PayloadBytes package_path_text(UnitSpan name) on cpu;

// The returned NUL-terminated path belongs to the caller.
extern "C" UnitSpan package_module_name() on cpu;
