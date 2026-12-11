module bootstrap.cpu_observation;
import bootstrap.artifact_encoding;
import bootstrap.abi_observation_read;

enum RangeStatus:u32 {
    Ready=0; Unrecognized=1; NoImages=2; CountMismatch=3; SourceError=4;
    Truncated=5; Extra=6; BadTailKind=7; MissingTail=8; Identity=9;
    Function=10; Region=11; Coverage=12; Memory=13;
};
struct RestoreResult {
    SavedSourceError source;
    RangeStatus status;
};

extern "C" RangeStatus capture_cpu_ranges(address handles, u64 count, ArtifactSink sink) on cpu
    requires nonzero(sink.append);

extern "C" RestoreResult restore_cpu_ranges(EncodedBytes bytes, address handles, u64 images) on cpu;
extern "C" u32 write_cpu_range_error(RangeStatus status, SavedSourceError source, ArtifactSink sink) on cpu
    requires nonzero(sink.append);
