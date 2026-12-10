module bootstrap.plugin_paths;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.host_file;
import blink.windows.memory;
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
    usize end=path.length;
    while (end>first&&lexical_separator(unit(path,end-1u64),false)) { end-=1u64; }
    return UnitSpan(unsafe_address(address_bits(path.data)+first*2u64),end-first);
}

void close_plugin(OpenPlugin package) on cpu {
    release_host_bytes(package.text.bytes);
    release_native_path(package.directory);
}

NativePath manifest_path(UnitSpan directory,UnitSpan name) on cpu {
    if (name.length==0u64||name.length>0x3ffffffffffffff0u64) {
        return NativePath(address(),address(),0u64,87);
    }
    let heap=GetProcessHeap();
    let units=name.length+9u64;
    let file=HeapAlloc(heap,0,units*2u64);
    if (file==address()) { return NativePath(address(),address(),0u64,8); }
    usize index=0u64;
    while (index<name.length) {
        unsafe_position<u16>(unsafe_address(address_bits(file)+index*2u64))=unit(name,index);
        index+=1u64;
    }
    let suffix=".blplugin";
    for (tail in 0..9) {
        unsafe_position<u16>(unsafe_address(address_bits(file)+(name.length+u64(tail))*2u64))=u16(suffix[tail]);
    }
    let path=join_owned_path(directory,UnitSpan(file,units));
    HeapFree(heap,0,file);
    return path;
}

NativePath join_ascii<const N:u32>(UnitSpan base,read array<u8,N> part) on cpu {
    array<u16,N> text;
    for (index in 0..N) { text[index]=u16(part[index]); }
    return join_owned_path(base,UnitSpan(address_of(text),u64(N)));
}

bool is_manifest_extension(UnitSpan extension) on cpu {
    if (extension.length!=8u64) { return false; }
    let expected="blplugin";
    for (index in 0..8) {
        if (unit(extension,u64(index))!=u16(expected[index])) { return false; }
    }
    return true;
}

result<OpenPlugin,PluginError> open_description(UnitSpan directory,UnitSpan manifest_leaf,JsonText text) on cpu {
    match (read_description(text)) {
        Err(error) { return Err(PluginError::Description(error)); }
        Ok(description) {
            let canonical=canonicalize_path(directory.data,directory.length,address(),0);
            if (canonical.status!=0) { return Err(PluginError::Native(canonical.status)); }
            if (!equal_units(text,description.identity,leaf_span(native_span(canonical)))||
                !is_manifest_extension(file_extension(manifest_leaf))||
                !equal_units(text,description.identity,file_stem(manifest_leaf))) {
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
    let canonical_manifest=canonicalize_path(manifest.name,manifest.units,address(),0);
    if (canonical_manifest.status!=0) {
        release_host_bytes(source.bytes.data);
        release_native_path(manifest);
        return Err(PluginError::Native(canonical_manifest.status));
    }
    let directory=parent_span(native_span(manifest));
    let terminator=unsafe_address(address_bits(directory.data)+directory.length*2u64);
    unsafe_position<u16>(terminator)=u16(0);
    let text=JsonText(source.bytes.data,source.bytes.length);
    let opened=open_description(directory,leaf_span(native_span(canonical_manifest)),text);
    release_native_path(canonical_manifest);
    release_native_path(manifest);
    match (opened) {
        Ok(package) { return Ok(package); }
        Err(error) {
            release_host_bytes(source.bytes.data);
            return Err(error);
        }
    }
}

result<OpenPlugin,PluginError> open_plugin_path(UnitSpan manifest) on cpu {
    NativePath path=absolute_path(manifest.data,manifest.length);
    if (path.status!=0) { return Err(PluginError::Native(path.status)); }
    // The manifest reader uses writable storage when it separates the directory.
    if (path.allocation==address()) {
        path=join_owned_path(UnitSpan(address(),0u64),native_span(path));
        if (path.status!=0) { return Err(PluginError::Native(path.status)); }
    }
    return open_plugin_file(path);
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
