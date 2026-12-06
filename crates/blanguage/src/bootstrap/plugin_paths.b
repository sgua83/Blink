module bootstrap.plugin_paths;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.host_file;
import blink.windows.path_core;

UnitSpan native_span(NativePath path) on cpu {
    return UnitSpan(path.name,path.units);
}

UnitSpan parent_span(UnitSpan path) on cpu {
    return UnitSpan(path.data,canonical_parent_length(path));
}

UnitSpan leaf_span(UnitSpan path) on cpu {
    usize first=canonical_parent_length(path);
    while (first<path.length&&lexical_separator(unit(path,first),false)) { first+=1u64; }
    return UnitSpan(unsafe_address(address_bits(path.data)+first*2u64),path.length-first);
}

void close_plugin(OpenPlugin package) on cpu {
    release_host_bytes(package.text.bytes);
    release_native_path(package.directory);
}

NativePath join_ascii<const N:u32>(UnitSpan base,read array<u8,N> part) on cpu {
    array<u16,N> text;
    for (index in 0..N) { text[index]=u16(part[index]); }
    return join_owned_path(base,UnitSpan(address_of(text),u64(N)));
}

result<OpenPlugin,PluginError> open_description(UnitSpan directory,JsonText text) on cpu {
    match (read_description(text)) {
        Err(error) { return Err(PluginError::Description(error)); }
        Ok(description) {
            let canonical=canonicalize_path(directory.data,directory.length,address(),0);
            if (canonical.status!=0) { return Err(PluginError::Native(canonical.status)); }
            if (description.schema==2&&!equal_units(text,description.identity,leaf_span(native_span(canonical)))) {
                release_native_path(canonical);
                return Err(PluginError::DirectoryIdentity());
            }
            return Ok(OpenPlugin(canonical,text,description));
        }
    }
}

result<OpenPlugin,PluginError> open_plugin_file(NativePath manifest) on cpu {
    let source=read_host_file(manifest.name,manifest.units);
    if (source.open_status!=0) {
        release_native_path(manifest);
        return Err(PluginError::Native(source.open_status));
    }
    if (source.bytes.error.kind!=0) {
        if (source.bytes.data!=address()) { release_host_bytes(source.bytes.data); }
        release_native_path(manifest);
        return Err(PluginError::Source(source.bytes.error));
    }
    let directory=parent_span(native_span(manifest));
    let terminator=unsafe_address(address_bits(directory.data)+directory.length*2u64);
    unsafe_position<u16>(terminator)=u16(0);
    let text=JsonText(source.bytes.data,source.bytes.length);
    let opened=open_description(directory,text);
    release_native_path(manifest);
    match (opened) {
        Ok(package) { return Ok(package); }
        Err(error) {
            release_host_bytes(source.bytes.data);
            return Err(error);
        }
    }
}

bool relative_file(UnitSpan path,read array<u16,3> extension) on cpu {
    if (path.length<5u64||lexical_prefix(path,false).end!=0u64||
        lexical_separator(unit(path,0u64),false)) { return false; }
    usize first=0u64;
    usize last=0u64;
    while (last<path.length) {
        let current=unit(path,last);
        if (current==u16(0)) { return false; }
        if (lexical_separator(current,false)) {
            usize length=last-first;
            if (length==2u64&&unit(path,first)==u16(46)&&unit(path,first+1u64)==u16(46)) { return false; }
            if (first==0u64&&length==1u64&&unit(path,first)==u16(46)) { return false; }
            first=last+1u64;
        }
        last+=1u64;
    }
    if (path.length-first<5u64) { return false; }
    return unit(path,path.length-4u64)==u16(46)&&
        unit(path,path.length-3u64)==extension[0]&&
        unit(path,path.length-2u64)==extension[1]&&
        unit(path,path.length-1u64)==extension[2];
}

result<NativePath,PluginError> plugin_artifact_path(read OpenPlugin package,PluginArtifact artifact,
    read array<u16,3> extension) on cpu {
    match (string_units(package.text,artifact.path)) {
        Err(code) { return Err(code==8 ? PluginError::Native(code) : PluginError::ArtifactPath()); }
        Ok(units) {
            let name=native_span(units);
            if (!relative_file(name,extension)) {
                release_native_path(units);
                return Err(PluginError::ArtifactPath());
            }
            let root=native_span(package.directory);
            let candidate=join_owned_path(root,name);
            release_native_path(units);
            if (candidate.status!=0) { return Err(PluginError::Native(candidate.status)); }
            let canonical=canonicalize_path(candidate.name,candidate.units,address(),0);
            release_native_path(candidate);
            if (canonical.status!=0) { return Err(PluginError::Native(canonical.status)); }
            let resolved=native_span(canonical);
            if (resolved.length<=root.length||!lexical_separator(unit(resolved,root.length),true)||
                output_name_order(root,UnitSpan(resolved.data,root.length),1)!=i32(0)) {
                release_native_path(canonical);
                return Err(PluginError::OutsidePackage());
            }
            return Ok(canonical);
        }
    }
}
