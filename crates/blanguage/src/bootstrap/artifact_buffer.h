module bootstrap.artifact_buffer;

struct ArtifactBuffer { address data; u64 length; u64 capacity; bool failed; };
extern "C" void append_encoded(address context,address bytes,u64 count) on cpu;
extern "C" void release_artifact_bytes(address data) on cpu;
// Infallible text APIs use the same allocation-failure behavior as their original owner.
extern "C" u64 completed_artifact_length(address owner) on cpu;
