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

result<u32,PluginError> decode_gpu_file(HostFileRead source,address context,
    cfn<u32,address,address,usize> decode) on cpu requires nonzero(decode) {
    if (source.open_status!=0) { return Err(PluginError::Native(source.open_status)); }
    if (source.bytes.error.kind!=0) {
        if (source.bytes.data!=address()) { release_host_bytes(source.bytes.data); }
        return Err(PluginError::Source(source.bytes.error));
    }
    let status=decode(context,source.bytes.data,source.bytes.length);
    release_host_bytes(source.bytes.data);
    return Ok(status);
}

result<u32,PluginError> read_gpu_artifact(read OpenPlugin package,PluginArtifact artifact,
    address context,cfn<u32,address,address,usize> decode) on cpu requires nonzero(decode) {
    let path=try(plugin_artifact_path(package,artifact,GPU_EXTENSION));
    let source=read_host_file(path.name,path.units);
    release_native_path(path);
    return decode_gpu_file(source,context,decode);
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

bool extension_is<const N:u32>(UnitSpan extension,read array<u8,N> expected) on cpu {
    if (extension.length!=u64(N)) { return false; }
    for (index in 0..N) {
        if (unit(extension,u64(index))!=u16(expected[index])) { return false; }
    }
    return true;
}

extern "C" PluginInputIssue load_gpu_program(UnitSpan input,address context,
    cfn<u32,address,address,usize> decode) on cpu requires nonzero(decode) {
    let extension=file_extension(input);
    if (extension_is(extension,"bll")) {
        match (decode_gpu_file(read_host_file(input.data,input.length),context,decode)) {
            Err(error) { return describe_plugin_error(error); }
            Ok(status) {
                if (status==2) { return PluginInputIssue(20,0); }
                if (status==0) { return PluginInputIssue(22,0); }
                return PluginInputIssue(0,0);
            }
        }
    }
    if (!extension_is(extension,"blplugin")) { return PluginInputIssue(21,0); }
    match (open_plugin_path(input)) {
        Err(error) { return describe_plugin_error(error); }
        Ok(package) {
            let issue=select_gpu_image(package,context,decode);
            close_plugin(package);
            return issue;
        }
    }
}
