module bootstrap.gpu_plugin;
import bootstrap.host_file;
import bootstrap.plugin_dependencies;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.plugin_paths;
import blink.windows.path_core;

const array<u16,3> GPU_EXTENSION=array<u16,3>(u16(98),u16(108),u16(108));

PluginArtifact next_gpu_image(read OpenPlugin package,inout usize at) on cpu {
    return next_artifact(package.text,package.description.artifacts,at,"gpu-image","vulkan");
}

result<u32,PluginError> read_gpu_artifact(read OpenPlugin package,PluginArtifact artifact,
    address context,cfn<u32,address,address,usize> decode) on cpu requires nonzero(decode) {
    let path=try(plugin_artifact_path(package,artifact,GPU_EXTENSION));
    let source=read_host_file(path.name,path.units);
    release_native_path(path);
    if (source.open_status!=0) { return Err(PluginError::Native(source.open_status)); }
    if (source.bytes.error.kind!=0) {
        if (source.bytes.data!=address()) { release_host_bytes(source.bytes.data); }
        return Err(PluginError::Source(source.bytes.error));
    }
    let status=decode(context,source.bytes.data,source.bytes.length);
    release_host_bytes(source.bytes.data);
    return Ok(status);
}

PluginInputIssue select_gpu_image(read OpenPlugin package,address context,
    cfn<u32,address,address,usize> decode) on cpu requires nonzero(decode) {
    usize at=package.description.artifacts.first+1u64;
    PluginArtifact selected=next_gpu_image(package,at);
    PluginArtifact artifact=selected;
    bool found=false;
    while (artifact.kind.kind!=JsonKind::Invalid) {
        match (read_gpu_artifact(package,artifact,context,decode)) {
            Err(error) { return describe_plugin_error(error); }
            Ok(status) {
                if (status==2) { return PluginInputIssue(20,0); }
                if (status==1) {
                    if (found) { return PluginInputIssue(18,0); }
                    selected=artifact;
                    found=true;
                }
            }
        }
        artifact=next_gpu_image(package,at);
    }
    if (!found) { return PluginInputIssue(17,0); }
    match (bind_plugin_artifact(package,selected)) {
        Ok() { return PluginInputIssue(0,0); }
        Err(error) { return describe_plugin_error(error); }
    }
}

extern "C" PluginInputIssue load_gpu_plugin(UnitSpan manifest,UnitSpan _entry,address context,
    cfn<u32,address,address,usize> decode) on cpu requires nonzero(decode) {
    match (open_plugin_path(manifest)) {
        Err(error) { return describe_plugin_error(error); }
        Ok(package) {
            let issue=select_gpu_image(package,context,decode);
            close_plugin(package);
            return issue;
        }
    }
}
