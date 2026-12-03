module bootstrap.artifact_publish;
import bootstrap.host_file;

// A present identity selects a BLBI envelope around the original image.
struct HostArtifact { HostFilePart data; HostFilePart identity; };
extern "C" HostPublishResult publish_host_file(address target,usize target_units,
    address temporary,usize temporary_units,HostArtifact artifact,u32 replace_existing) on cpu;
