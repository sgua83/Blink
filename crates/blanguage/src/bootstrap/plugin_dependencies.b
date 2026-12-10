module bootstrap.plugin_dependencies;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.plugin_paths;
import blink.windows.directory;
import blink.windows.error;
import blink.windows.file_native;
import blink.windows.path_core;

const u32 FILE_ATTRIBUTE_DIRECTORY=0x10;
const u32 IO_REPARSE_TAG_SYMLINK=0xa000000c;
const u32 IO_REPARSE_TAG_MOUNT_POINT=0xa0000003;
const u32 ERROR_NO_MORE_FILES=18;

result<bool,PluginError> has_description(UnitSpan directory) on cpu {
    let name=leaf_span(directory);
    if (name.length==0u64) { return Ok(false); }
    let manifest=manifest_path(directory,name);
    if (manifest.status!=0) { return Err(PluginError::Native(manifest.status)); }
    let found=native_path_exists(manifest.name);
    release_native_path(manifest);
    match (found) {
        Ok(exists) { return Ok(exists); }
        Err(error) { return Err(PluginError::Exists(error)); }
    }
}

result<void,PluginError> consider_provider(UnitSpan group,UnitSpan name,inout NativePath found) on cpu {
    let directory=join_owned_path(group,name);
    if (directory.status!=0) { return Err(PluginError::Native(directory.status)); }
    let candidate=manifest_path(native_span(directory),name);
    release_native_path(directory);
    if (candidate.status!=0) { return Err(PluginError::Native(candidate.status)); }
    match (native_path_exists(candidate.name)) {
        Err(error) { release_native_path(candidate); return Err(PluginError::Exists(error)); }
        Ok(exists) {
            if (!exists) { release_native_path(candidate); return Ok(); }
            if (found.name!=address()) {
                release_native_path(candidate);
                return Err(PluginError::AmbiguousDependency());
            }
            found=candidate;
            return Ok();
        }
    }
}

result<void,PluginError> scan_group(UnitSpan root,UnitSpan name,read FindData entry,inout NativePath found) on cpu {
    if ((entry.attributes&FILE_ATTRIBUTE_DIRECTORY)==0||
        entry.reserved0==IO_REPARSE_TAG_SYMLINK||entry.reserved0==IO_REPARSE_TAG_MOUNT_POINT) {
        return Ok();
    }
    u32 units=0;
    while (units<260&&entry.name[units]!=u16(0)) { units+=1; }
    if (units==1&&entry.name[0]==u16(46)) { return Ok(); }
    if (units==2&&entry.name[0]==u16(46)&&entry.name[1]==u16(46)) { return Ok(); }

    let group=join_owned_path(root,UnitSpan(address_of(entry.name[0]),u64(units)));
    if (group.status!=0) { return Err(PluginError::Native(group.status)); }
    let group_span=native_span(group);
    match (has_description(group_span)) {
        Err(error) { release_native_path(group); return Err(error); }
        Ok(is_package) {
            if (is_package) { release_native_path(group); return Ok(); }
            let result=consider_provider(group_span,name,found);
            release_native_path(group);
            return result;
        }
    }
}

result<void,PluginError> consider_groups(UnitSpan root,UnitSpan name,inout NativePath found) on cpu {
    let pattern=join_ascii(root,"*");
    if (pattern.status!=0) { return Err(PluginError::Native(pattern.status)); }
    FindData entry;
    let search=FindFirstFileW(pattern.name,entry);
    if (search==INVALID_HANDLE_VALUE) {
        let error=GetLastError();
        release_native_path(pattern);
        return Err(PluginError::Native(error));
    }
    release_native_path(pattern);

    result<void,PluginError> scanned=Ok();
    while (true) {
        match (scan_group(root,name,entry,found)) {
            Err(error) { scanned=Err(error); break; }
            Ok() { }
        }
        if (FindNextFileW(search,entry)==0) {
            let error=GetLastError();
            if (error!=ERROR_NO_MORE_FILES) { scanned=Err(PluginError::Native(error)); }
            break;
        }
    }
    if (FindClose(search)==0) {
        let error=GetLastError();
        try(scanned);
        return Err(PluginError::Native(error));
    }
    return scanned;
}

UnitSpan plugin_root(UnitSpan directory) on cpu {
    let parent=parent_span(directory);
    let installed=array<u16,7>(u16(80),u16(108),u16(117),u16(103),u16(105),u16(110),u16(115));
    let name=UnitSpan(address_of(installed[0]),7u64);
    UnitSpan cursor=parent;
    while (cursor.length!=0u64) {
        if (output_name_order(leaf_span(cursor),name,1)==i32(0)) { return cursor; }
        cursor=parent_span(cursor);
    }
    return UnitSpan(address(),0u64);
}

result<void,PluginError> collect_provider(UnitSpan root,UnitSpan name,inout NativePath found) on cpu {
    try(consider_provider(root,name,found));
    try(consider_groups(root,name,found));
    if (found.name==address()) { return Err(PluginError::Dependency()); }
    return Ok();
}

result<OpenPlugin,PluginError> dependency(UnitSpan root,UnitSpan name) on cpu {
    NativePath found=NativePath(address(),address(),0u64,0);
    match (collect_provider(root,name,found)) {
        Err(error) { release_native_path(found); return Err(error); }
        Ok() {
            return open_plugin_file(found);
        }
    }
}

result<void,PluginError> dependency_fields(read OpenPlugin package,JsonValue requirement,
    inout JsonValue name,inout JsonValue version) on cpu {
    if (requirement.kind!=JsonKind::Object) { return Err(PluginError::Dependency()); }
    usize at=requirement.first+1u64;
    while (at<requirement.end-1u64) {
        let field=next_member(package.text,at);
        if (equal_ascii(package.text,field.name,"name")) { name=field.value; }
        else if (equal_ascii(package.text,field.name,"version")) { version=field.value; }
    }
    return Ok();
}

result<void,PluginError> match_dependency(read OpenPlugin provider,UnitSpan name,
    read OpenPlugin package,JsonValue version) on cpu {
    if (output_name_order(leaf_span(native_span(provider.directory)),name,1)!=i32(0)) {
        return Err(PluginError::Dependency());
    }
    if (version.kind==JsonKind::Invalid) { return Ok(); }
    match (string_units(package.text,version)) {
        Err(code) { return Err(code==8 ? PluginError::Native(code) : PluginError::Dependency()); }
        Ok(expected) {
            let wanted=native_span(expected);
            if (!valid_version(wanted)) {
                release_native_path(expected);
                return Err(PluginError::Dependency());
            }
            let matches=equal_units(provider.text,provider.description.version,wanted);
            release_native_path(expected);
            if (!matches) { return Err(PluginError::DependencyVersion()); }
        }
    }
    return Ok();
}

result<OpenPlugin,PluginError> open_dependency(read OpenPlugin package,UnitSpan root,JsonValue requirement) on cpu {
    if (root.length==0u64) { return Err(PluginError::InstallRoot()); }
    JsonValue name=JsonValue(JsonKind::Invalid,requirement.first,requirement.first);
    JsonValue version=name;
    try(dependency_fields(package,requirement,name,version));
    match (string_units(package.text,name)) {
        Err(code) { return Err(code==8 ? PluginError::Native(code) : PluginError::Dependency()); }
        Ok(units) {
            let key=native_span(units);
            if (!valid_name(key)) {
                release_native_path(units);
                return Err(PluginError::Dependency());
            }
            let matched=dependency(root,key);
            match (matched) {
                Err(error) { release_native_path(units); return Err(error); }
                Ok(provider) {
                    let result=match_dependency(provider,key,package,version);
                    release_native_path(units);
                    match (result) {
                        Ok() { return Ok(provider); }
                        Err(error) { close_plugin(provider); return Err(error); }
                    }
                }
            }
        }
    }
}

result<void,PluginError> bind_plugin_artifact(read OpenPlugin package,PluginArtifact artifact) on cpu {
    let requirements=artifact.requires;
    if (requirements.kind!=JsonKind::Array) { return Err(PluginError::Dependency()); }
    usize at=requirements.first+1u64;
    let root=plugin_root(native_span(package.directory));
    while (at<requirements.end-1u64) {
        let requirement=next_element(package.text,at);
        if (requirement.kind==JsonKind::Invalid) { break; }
        let provider=try(open_dependency(package,root,requirement));
        close_plugin(provider);
    }
    return Ok();
}
