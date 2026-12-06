module blink_entry;
import bootstrap.host_file;
import bootstrap.link_command;
import bootstrap.linker_plugin_entry;
import bootstrap.plugin_dependencies;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.plugin_paths;
import blink.windows.path;
import blink.windows.path_core;
import blink.windows.process;

extern "C" void ExitProcess(u32 status) on cpu from "KERNEL32.dll";

result<NativePath,PluginError> select_linker_image(read OpenPlugin package) on cpu {
    if (package.description.schema!=2) { return Err(PluginError::Description(ManifestError::Description())); }
    if (!equal_ascii(package.text,package.description.identity,"BLinker")) {
        return Err(PluginError::DirectoryIdentity());
    }
    match (select_artifact(package.text,package.description,"host-library","windows-x64")) {
        Err(error) { return Err(PluginError::Description(error)); }
        Ok(artifact) {
            let image=try(plugin_artifact_path(package,artifact,array<u16,3>(u16(100),u16(108),u16(108))));
            match (bind_plugin_artifact(package,artifact)) {
                Ok() { return Ok(image); }
                Err(error) { release_native_path(image); return Err(error); }
            }
        }
    }
}

result<OpenPlugin,PluginError> open_linker() on cpu {
    let executable=executable_path();
    if (executable.status!=0) { return Err(PluginError::Native(executable.status)); }
    let root=parent_span(parent_span(native_span(executable)));
    if (root.length==0u64) {
        release_native_path(executable);
        return Err(PluginError::InstallRoot());
    }
    let manifest=join_ascii(root,"Plugins\\BLinker\\plugin.blplugin");
    release_native_path(executable);
    if (manifest.status!=0) { return Err(PluginError::Native(manifest.status)); }
    return open_plugin_file(manifest);
}

result<NativePath,PluginError> linker_image() on cpu {
    match (open_linker()) {
        Err(error) { return Err(error); }
        Ok(package) {
            let image=select_linker_image(package);
            close_plugin(package);
            return image;
        }
    }
}

void message<const N:u32>(handle output,read array<u8,N> text) on cpu {
    write_host_bytes(output,address_of(text),u64(N));
}

void native_message(handle output,u32 status) on cpu {
    message(output,"Windows error ");
    array<u8,10> digits=array<u8,10>(u8(0));
    usize begin=10u64;
    u32 value=status;
    while (true) {
        begin-=1u64;
        unsafe_position<u8>(unsafe_address(address_bits(address_of(digits))+begin))=u8(48+value%10);
        value/=10;
        if (value==0) { break; }
    }
    write_host_bytes(output,unsafe_address(address_bits(address_of(digits))+begin),10u64-begin);
    message(output,"\n");
}

void show_source_error(handle output,HostReadError error) on cpu {
    message(output,"BLinker plugin.blplugin: ");
    if (error.native_code!=0) { native_message(output,error.native_code); }
    else { message(output,"cannot read manifest bytes\n"); }
}

void show_plugin_error(handle output,PluginError error) on cpu {
    match (error) {
        PluginError::Native(status) { native_message(output,status); }
        PluginError::Source(source) { show_source_error(output,source); }
        PluginError::Description(problem) {
            match (problem) {
                ManifestError::Entry() { message(output,"BLinker requires one Windows x64 library\n"); }
                ManifestError::Repeated() { message(output,"BLinker requires one Windows x64 library\n"); }
                ManifestError::Description() { message(output,"Invalid Blink plugin description\n"); }
                ManifestError::Identity() { message(output,"Invalid Blink plugin identity\n"); }
                ManifestError::Artifacts() { message(output,"Invalid Blink plugin artifact list\n"); }
                ManifestError::System(status) { native_message(output,status); }
            }
        }
        PluginError::InstallRoot() { message(output,"Blink tool has no installation root\n"); }
        PluginError::DirectoryIdentity() { message(output,"Expected the BLinker plugin\n"); }
        PluginError::ArtifactPath() { message(output,"Invalid BLinker DLL path\n"); }
        PluginError::OutsidePackage() { message(output,"BLinker DLL is outside the plugin directory\n"); }
        PluginError::Dependency() { message(output,"Missing or invalid BLinker dependency\n"); }
        PluginError::AmbiguousDependency() { message(output,"BLinker dependency has multiple providers\n"); }
        PluginError::DependencyVersion() { message(output,"BLinker dependency version differs\n"); }
        PluginError::Exists(exists) {
            match (exists) {
                ExistsError::Query(code) { native_message(output,code); }
                ExistsError::Close(close) { native_message(output,close.code); }
            }
        }
    }
}

u32 launch() on cpu {
    match (linker_image()) {
        Err(error) {
            show_plugin_error(GetStdHandle(STD_ERROR_HANDLE),error);
            return 1;
        }
        Ok(image) {
            let result=invoke_linker_plugin(image.name,function_address(c_function(run_link_command)));
            release_native_path(image);
            if (result.phase==LinkerEntryPhase::Exited) { return result.code; }
            native_message(GetStdHandle(STD_ERROR_HANDLE),result.code);
            return 1;
        }
    }
}

extern "C" void entry() on cpu { ExitProcess(launch()); }
