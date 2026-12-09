module bootstrap.bootstrap_manifest;
import bootstrap.bootstrap_jobs;
import blink.windows.path_core;

enum BootstrapRole:u32 { Runtime=0; Linker=1; Compiler=2; };
struct BootstrapRoots { UnitSpan seed; UnitSpan library; UnitSpan source; UnitSpan output; handle semaphore; };

// The manifest provides the shared, linker and compiler roles in archive order.
extern "C" BootstrapResult run_bootstrap_manifest(UnitSpan manifest,BootstrapRoots roots,BootstrapRole role) on cpu;
