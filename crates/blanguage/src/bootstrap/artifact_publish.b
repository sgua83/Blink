module bootstrap.artifact_publish;
import bootstrap.host_file;
import bootstrap.metadata;

extern "C" HostPublishResult publish_host_file(address target,usize target_units,
    address temporary,usize temporary_units,HostArtifact artifact,u32 replace_existing) on cpu {
    if (artifact.identity.data == address()) {
        return publish_file_parts(target,target_units,temporary,temporary_units,
            address_of(artifact.data),1u64,replace_existing);
    }

    let header = array<u64,3>(BUILD_IMAGE_MAGIC,artifact.identity.bytes,artifact.data.bytes);
    let parts = array<HostFilePart,4>(
        HostFilePart(address_of(header[0]),16u64),artifact.identity,
        HostFilePart(address_of(header[2]),8u64),artifact.data);
    return publish_file_parts(target,target_units,temporary,temporary_units,
        address_of(parts[0]),4u64,replace_existing);
}
