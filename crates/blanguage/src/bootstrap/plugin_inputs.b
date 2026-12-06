module bootstrap.plugin_inputs;
import bootstrap.host_file;
import bootstrap.ordered_tree;
import bootstrap.plugin_dependencies;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.plugin_paths;
import blink.windows.path;
import blink.windows.path_core;

struct ModulePackage {
    OpenPlugin package;
    UnitSpan parent;
    usize next_artifact;
    usize next_requirement;
    usize end_requirements;
    bool found_archive;
    bool ready;
};
struct ModulePackageRow {
    OrderedNode links;
    ModulePackage package;
};

const array<u16,3> ARCHIVE_EXTENSION=array<u16,3>(u16(108),u16(105),u16(98));
const array<u16,3> REPORT_EXTENSION=array<u16,3>(u16(116),u16(120),u16(116));

PluginInputIssue describe_manifest_error(ManifestError error) on cpu {
    match (error) {
        ManifestError::Description() { return PluginInputIssue(3,0); }
        ManifestError::Identity() { return PluginInputIssue(4,0); }
        ManifestError::Artifacts() { return PluginInputIssue(5,0); }
        ManifestError::Entry() { return PluginInputIssue(13,0); }
        ManifestError::Repeated() { return PluginInputIssue(14,0); }
        ManifestError::System(code) { return PluginInputIssue(1,code); }
    }
}

PluginInputIssue describe_plugin_error(PluginError error) on cpu {
    match (error) {
        PluginError::Native(code) { return PluginInputIssue(1,code); }
        PluginError::Source(read_error) {
            if (read_error.kind==4) { return PluginInputIssue(1,read_error.native_code); }
            return PluginInputIssue(2,read_error.kind);
        }
        PluginError::Description(manifest_error) { return describe_manifest_error(manifest_error); }
        PluginError::DirectoryIdentity() { return PluginInputIssue(6,0); }
        PluginError::ArtifactPath() { return PluginInputIssue(7,0); }
        PluginError::OutsidePackage() { return PluginInputIssue(8,0); }
        PluginError::Dependency() { return PluginInputIssue(9,0); }
        PluginError::Exists(exists_error) {
            match (exists_error) {
                ExistsError::Query(code) { return PluginInputIssue(1,code); }
                ExistsError::Close(closing) { return PluginInputIssue(1,closing.code); }
            }
        }
        PluginError::AmbiguousDependency() { return PluginInputIssue(10,0); }
        PluginError::DependencyVersion() { return PluginInputIssue(11,0); }
        PluginError::InstallRoot() { return PluginInputIssue(12,0); }
    }
}

extern "C" i32 order_package_path(address key,address value) on cpu {
    let wanted=unsafe_position<UnitSpan>(key);
    let package=unsafe_position<ModulePackage>(value);
    return output_name_order(wanted,native_span(package.package.directory),1);
}

OrderedPlace find_package(address packages,UnitSpan path) on cpu {
    return ordered_tree_seek(packages,size_of<ModulePackageRow>(),address_of(path),c_function(order_package_path));
}

struct PackagePush { PluginInputIssue issue; UnitSpan top; };

PackagePush push_module_package(address packages,OpenPlugin package,UnitSpan parent) on cpu {
    let directory=native_span(package.directory);
    let place=find_package(packages,directory);
    if (place.entry!=address()) {
        let ready=unsafe_position<ModulePackage>(place.entry).ready;
        close_plugin(package);
        return PackagePush(PluginInputIssue(ready ? 0 : 15,0),parent);
    }

    let slot=ordered_tree_insert_slot(packages,size_of<ModulePackageRow>(),place.parent,place.order);
    unsafe_position<ModulePackage>(slot)=ModulePackage(package,parent,package.description.artifacts.first+1u64,
        0u64,0u64,false,false);
    return PackagePush(PluginInputIssue(0,0),directory);
}

PluginInputIssue emit_module_archive(OpenPlugin package,PluginArtifact artifact,address context,
    cfn<void,address,UnitSpan> archive) on cpu requires nonzero(archive) {
    if (artifact.requires.kind!=JsonKind::Array) { return PluginInputIssue(9,0); }
    match (plugin_artifact_path(package,artifact,ARCHIVE_EXTENSION)) {
        Err(error) { return describe_plugin_error(error); }
        Ok(path) {
            archive(context,native_span(path));
            release_native_path(path);
            return PluginInputIssue(0,0);
        }
    }
}

PackagePush walk_module_packages(address packages,UnitSpan start,address context,
    cfn<void,address,UnitSpan> archive) on cpu requires nonzero(archive) {
    UnitSpan top=start;
    while (top.data!=address()) {
        let current=find_package(packages,top).entry;
        let frame=unsafe_position<ModulePackage>(current);
        let package=frame.package;
        if (frame.next_requirement<frame.end_requirements) {
            usize at=frame.next_requirement;
            let requirement=next_element(package.text,at);
            if (requirement.kind!=JsonKind::Invalid) {
                let root=plugin_root(native_span(package.directory));
                unsafe_position<ModulePackage>(current).next_requirement=at;
                match (open_dependency(package,root,requirement)) {
                    Err(error) { return PackagePush(describe_plugin_error(error),top); }
                    Ok(provider) {
                        let pushed=push_module_package(packages,provider,top);
                        if (pushed.issue.kind!=0) { return PackagePush(pushed.issue,top); }
                        top=pushed.top;
                    }
                }
                continue;
            }
        }

        usize at=frame.next_artifact;
        let artifact=next_artifact(package.text,package.description.artifacts,at,"module-library","windows-x64");
        if (artifact.kind.kind==JsonKind::Invalid) {
            if (!frame.found_archive) { return PackagePush(PluginInputIssue(16,0),top); }
            unsafe_position<ModulePackage>(current).ready=true;
            release_host_bytes(package.text.bytes);
            top=frame.parent;
        } else {
            let emitted=emit_module_archive(package,artifact,context,archive);
            if (emitted.kind!=0) { return PackagePush(emitted,top); }
            unsafe_position<ModulePackage>(current).next_artifact=at;
            unsafe_position<ModulePackage>(current).next_requirement=artifact.requires.first+1u64;
            unsafe_position<ModulePackage>(current).end_requirements=artifact.requires.end-1u64;
            unsafe_position<ModulePackage>(current).found_archive=true;
        }
    }
    return PackagePush(PluginInputIssue(0,0),top);
}

void discard_open_packages(address packages,UnitSpan start) on cpu {
    UnitSpan top=start;
    while (top.data!=address()) {
        let current=find_package(packages,top).entry;
        let frame=unsafe_position<ModulePackage>(current);
        top=frame.parent;
        ordered_tree_erase_slot(packages,size_of<ModulePackageRow>(),current);
        close_plugin(frame.package);
    }
}

PluginInputIssue collect_modules(address packages,OpenPlugin package,address context,
    cfn<void,address,UnitSpan> archive) on cpu requires nonzero(archive) {
    let pushed=push_module_package(packages,package,UnitSpan(address(),0u64));
    let result=walk_module_packages(packages,pushed.top,context,archive);
    discard_open_packages(packages,result.top);
    return result.issue;
}

extern "C" PluginInputIssue resolve_module_inputs(address packages,UnitSpan manifest,address context,
    cfn<void,address,UnitSpan> archive) on cpu requires nonzero(archive) {
    NativePath path=absolute_path(manifest.data,manifest.length);
    if (path.status!=0) { return PluginInputIssue(1,path.status); }
    // The manifest reader takes writable ownership of an absolute spelling.
    if (path.allocation==address()) {
        path=join_owned_path(UnitSpan(address(),0u64),native_span(path));
        if (path.status!=0) { return PluginInputIssue(1,path.status); }
    }
    match (open_plugin_file(path)) {
        Err(error) { return describe_plugin_error(error); }
        Ok(package) { return collect_modules(packages,package,context,archive); }
    }
}

extern "C" void close_module_inputs(address packages) on cpu {
    FactCursor cursor=ordered_tree_cursor(packages,size_of<ModulePackageRow>());
    while (true) {
        let row=ordered_tree_step(packages,size_of<ModulePackageRow>(),address_of(cursor),0);
        if (row==address()) { break; }
        release_native_path(unsafe_position<ModulePackage>(row).package.directory);
    }
    fact_tree_clear(packages);
}

result<NativePath,PluginError> bind_runtime_file(read OpenPlugin package,PluginArtifact artifact,
    read array<u16,3> extension) on cpu {
    try(bind_plugin_artifact(package,artifact));
    return plugin_artifact_path(package,artifact,extension);
}

result<void,PluginError> visit_runtime_inputs(read OpenPlugin package,address context,
    cfn<void,address,UnitSpan,UnitSpan> inputs) on cpu requires nonzero(inputs) {
    let archive_declaration=try(runtime_declaration(select_artifact(package.text,package.description,"native-runtime","windows-x64")));
    let report_declaration=try(runtime_declaration(select_artifact(package.text,package.description,"system-link-inputs","windows-x64")));
    let archive=try(bind_runtime_file(package,archive_declaration,ARCHIVE_EXTENSION));
    match (bind_runtime_file(package,report_declaration,REPORT_EXTENSION)) {
        Err(error) { release_native_path(archive); return Err(error); }
        Ok(report) {
            inputs(context,native_span(archive),native_span(report));
            release_native_path(report);
            release_native_path(archive);
            return Ok();
        }
    }
}

result<PluginArtifact,PluginError> runtime_declaration(result<PluginArtifact,ManifestError> selected) on cpu {
    match (selected) {
        Ok(artifact) { return Ok(artifact); }
        Err(error) { return Err(PluginError::Description(error)); }
    }
}

extern "C" PluginInputIssue resolve_runtime_inputs(UnitSpan root,address context,
    cfn<void,address,UnitSpan,UnitSpan> inputs) on cpu requires nonzero(inputs) {
    let manifest=join_ascii(root,"Plugins\\runtime\\BRuntime\\plugin.blplugin");
    if (manifest.status!=0) { return PluginInputIssue(1,manifest.status); }
    match (open_plugin_file(manifest)) {
        Err(error) { return describe_plugin_error(error); }
        Ok(package) {
            let result=visit_runtime_inputs(package,context,inputs);
            close_plugin(package);
            match (result) {
                Err(error) { return describe_plugin_error(error); }
                Ok() { return PluginInputIssue(0,0); }
            }
        }
    }
}
