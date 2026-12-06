module bootstrap.artifact_publish;
import bootstrap.host_file;
import blink.windows.path_core;

// A present identity selects a BLBI envelope around the original image.
struct HostArtifact { HostFilePart data; HostFilePart identity; HostFilePart contracts; };
enum ArtifactPublication:u32 { None=0; Generation=1; Relink=2; };
extern "C" ArtifactPublication entry_publication(u32 reused,u32 changed) on cpu;

extern "C" HostPublishResult publish_host_file(UnitSpan target,UnitSpan parent,HostArtifact artifact,
    u32 replace_existing,ArtifactPublication mode) on cpu;
