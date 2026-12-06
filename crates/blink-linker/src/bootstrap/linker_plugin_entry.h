module bootstrap.linker_plugin_entry;

enum LinkerEntryPhase : u32 { Exited=0; Load=1; FindEntry=2; Unload=3; };
struct LinkerEntryResult { LinkerEntryPhase phase; u32 code; };

// The resolved NUL-terminated filename remains borrowed through DLL unload.
LinkerEntryResult invoke_linker_plugin(address image,address command) on cpu;
