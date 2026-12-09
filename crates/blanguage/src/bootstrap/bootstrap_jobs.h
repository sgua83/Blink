module bootstrap.bootstrap_jobs;
import bootstrap.artifact_buffer;
import blink.windows.path_core;

struct JobBytes { address data; u64 length; };
struct JobSpan { address rows; u64 count; };

struct BootstrapJob {
    UnitSpan source;
    UnitSpan root;
    UnitSpan output;
    JobSpan dependencies;
    JobSpan instances;
};

// The caller lends the complete selected batch. The returned buffer owns the
// request bytes for the installed seed's existing "bc bootstrap" entry.
extern "C" ArtifactBuffer encode_bootstrap_jobs(JobSpan jobs) on cpu;

// All objects and archive names are relative to the one output directory.
struct BootstrapArchive { UnitSpan filename; u64 first; u64 count; };
struct BootstrapInputs { UnitSpan seed; UnitSpan library; UnitSpan output; handle semaphore; JobSpan jobs; JobSpan archives; };
enum BootstrapOperation:u32 {
    Complete=0; SeedPath=1; Jobserver=2; Environment=3; Request=4;
    Compile=5; CompileExit=6; CompileInput=7; Archive=8; ArchiveExit=9; Manifest=10;
};
struct BootstrapResult { BootstrapOperation operation; u64 ordinal; u32 status; };

// The launcher holds the selected SDK while the driver runs its compiler and archiver children.
extern "C" BootstrapResult run_bootstrap_jobs(BootstrapInputs inputs) on cpu;
