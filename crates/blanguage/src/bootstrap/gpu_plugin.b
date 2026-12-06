module bootstrap.gpu_plugin;
import bootstrap.host_file;
import bootstrap.plugin_dependencies;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.plugin_paths;
import blink.windows.path_core;

const array<u16,3> GPU_EXTENSION=array<u16,3>(u16(98),u16(108),u16(108));

bool version_one(JsonText text,JsonValue value) on cpu {
    match (unsigned_value(text,value)) {
        Ok(version) { return version==1u64; }
        Err(_) { return false; }
    }
}

bool legacy_requirement(JsonText text,JsonValue requirement) on cpu {
    if (requirement.kind!=JsonKind::Object) { return false; }
    JsonValue interface=JsonValue(JsonKind::Invalid,requirement.first,requirement.first);
    JsonValue abi=interface;
    usize at=requirement.first+1u64;
    while (at<requirement.end-1u64) {
        let field=next_member(text,at);
        if (equal_ascii(text,field.name,"interface")) { interface=field.value; }
        else if (equal_ascii(text,field.name,"abi")) { abi=field.value; }
    }
    return equal_ascii(text,interface,"blink.runtime.gpu-image")&&version_one(text,abi);
}

bool legacy_contract(JsonText text,PluginArtifact artifact) on cpu {
    if (!equal_ascii(text,artifact.interface,"blink.runtime.gpu-program")||
        !version_one(text,artifact.abi)||artifact.requires.kind!=JsonKind::Array) {
        return false;
    }
    usize at=artifact.requires.first+1u64;
    while (at<artifact.requires.end-1u64) {
        let requirement=next_element(text,at);
        if (requirement.kind==JsonKind::Invalid) { break; }
        if (!legacy_requirement(text,requirement)) { return false; }
    }
    return true;
}

PluginArtifact next_gpu_image(read OpenPlugin package,inout usize at) on cpu {
    return next_artifact(package.text,package.description.artifacts,at,"gpu-image","vulkan");
}

PluginArtifact next_legacy_entry(read OpenPlugin package,UnitSpan entry,inout usize at) on cpu {
    while (true) {
        let next=next_gpu_image(package,at);
        if (next.kind.kind==JsonKind::Invalid||equal_units(package.text,next.entry,entry)) { return next; }
    }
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

PluginInputIssue gpu_read_issue(u32 status) on cpu {
    if (status==2) { return PluginInputIssue(20,0); }
    if (status==0) { return PluginInputIssue(17,0); }
    return PluginInputIssue(0,0);
}

PluginInputIssue select_legacy_gpu(read OpenPlugin package,UnitSpan entry,address context,
    cfn<u32,address,address,usize> decode) on cpu requires nonzero(decode) {
    usize at=package.description.artifacts.first+1u64;
    let artifact=next_legacy_entry(package,entry,at);
    if (artifact.kind.kind==JsonKind::Invalid) { return PluginInputIssue(17,0); }
    let repeated=next_legacy_entry(package,entry,at);
    if (repeated.kind.kind!=JsonKind::Invalid) { return PluginInputIssue(18,0); }
    if (!legacy_contract(package.text,artifact)) { return PluginInputIssue(19,0); }
    match (read_gpu_artifact(package,artifact,context,decode)) {
        Ok(status) { return gpu_read_issue(status); }
        Err(error) { return describe_plugin_error(error); }
    }
}

PluginInputIssue select_named_gpu(read OpenPlugin package,address context,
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

extern "C" PluginInputIssue load_gpu_plugin(UnitSpan manifest,UnitSpan entry,address context,
    cfn<u32,address,address,usize> decode) on cpu requires nonzero(decode) {
    match (open_plugin_path(manifest)) {
        Err(error) { return describe_plugin_error(error); }
        Ok(package) {
            let issue=package.description.schema==1
                ? select_legacy_gpu(package,entry,context,decode)
                : select_named_gpu(package,context,decode);
            close_plugin(package);
            return issue;
        }
    }
}
