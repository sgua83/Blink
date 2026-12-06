module bootstrap.artifact_publish;
import bootstrap.host_file;
import bootstrap.metadata;
import blink.windows.path_core;

extern "C" ArtifactPublication entry_publication(u32 reused,u32 changed) on cpu {
    if (reused == 0) { return ArtifactPublication::Generation; }
    return changed != 0 ? ArtifactPublication::Relink : ArtifactPublication::None;
}

HostPublishResult publish_error(u32 status) on cpu {
    return HostPublishResult(HostWriteResult(HostWriteKind::OpenError,status),0,0);
}

HostPublishResult publish_artifact_parts(UnitSpan target, NativePath temporary, HostArtifact artifact,
    u32 replace_existing) on cpu {
    if (artifact.identity.data == address()) {
        return publish_file_parts(target.data,target.length,temporary.name,temporary.units,
            address_of(artifact.data),1u64,replace_existing);
    }
    bool cpu_object = artifact.contracts.data != address();
    let header = array<u64,4>(cpu_object ? CPU_ENTRY_OBJECT_MAGIC : BUILD_IMAGE_MAGIC,
        artifact.identity.bytes,artifact.data.bytes,artifact.contracts.bytes);
    let parts = array<HostFilePart,6>(
        HostFilePart(address_of(header[0]),16u64),artifact.identity,
        HostFilePart(address_of(header[2]),8u64),artifact.data,
        HostFilePart(address_of(header[3]),8u64),artifact.contracts);
    return publish_file_parts(target.data,target.length,temporary.name,temporary.units,
        address_of(parts[0]),cpu_object ? 6u64 : 4u64,replace_existing);
}

extern "C" HostPublishResult publish_host_file(UnitSpan target,HostArtifact artifact,
    u32 replace_existing,ArtifactPublication mode) on cpu {
    let parent = UnitSpan(target.data,canonical_parent_length(target));
    if (mode == ArtifactPublication::Generation && parent.length != 0u64) {
        let directory = join_owned_path(parent,UnitSpan(address(),0u64));
        if (directory.status != 0) { return publish_error(directory.status); }
        let created = create_output_directories(directory.name,directory.units);
        release_native_path(directory);
        if (created != 0) { return publish_error(created); }
    }
    let identity = temporary_identity();
    if (identity.status != 0) { return publish_error(identity.status); }
    array<u16,43> name;
    let prefix = ".blink-";
    for (index in 0..7) { name[index] = u16(prefix[index]); }
    for (index in 0..32) { name[index+7] = identity.units[index]; }
    let suffix = ".tmp";
    for (index in 0..4) { name[index+39] = u16(suffix[index]); }
    let temporary = join_owned_path(parent,UnitSpan(address_of(name[0]),43u64));
    if (temporary.status != 0) { return publish_error(temporary.status); }
    let result = publish_artifact_parts(target,temporary,artifact,replace_existing);
    release_native_path(temporary);
    return result;
}
