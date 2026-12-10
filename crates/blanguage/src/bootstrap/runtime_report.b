module bootstrap.runtime_report;
import blink.windows.error;
import blink.windows.memory;
import blink.windows.path_core;
import bootstrap.host_file;
import bootstrap.host_sdk;
import bootstrap.plugin_dependencies;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.plugin_paths;

const array<u16,3> ARCHIVE_EXTENSION=array<u16,3>(u16(108),u16(105),u16(98));
const array<u16,3> REPORT_EXTENSION=array<u16,3>(u16(116),u16(120),u16(116));
const u32 UTF8=65001;
const u32 INVALID_DATA=13;
const u32 OUT_OF_MEMORY=8;
const u32 INVALID_PARAMETER=87;
const u32 REJECT_INVALID_UTF8=8;
const u32 REJECT_INVALID_UTF16=128;

extern "C" i32 WideCharToMultiByte(u32 page,u32 flags,address input,i32 units,
    address output,i32 capacity,address replacement,address used_replacement) on cpu from "KERNEL32.dll";
extern "C" i32 MultiByteToWideChar(u32 page,u32 flags,address input,i32 bytes,
    address output,i32 capacity) on cpu from "KERNEL32.dll";

struct RuntimeLibrarySink {
    address context;
    cfn<void,address,ReportPart> library;
};

address report_offset(address data,usize offset) on cpu {
    return unsafe_address(address_bits(data)+offset);
}

bool report_separator(ReportPart report,usize offset) on cpu {
    let byte=unsafe_position<u8>(report_offset(report.data,offset));
    return byte==u8(32)||byte==u8(9)||byte==u8(10)||byte==u8(13);
}

result<PluginArtifact,PluginError> runtime_declaration(result<PluginArtifact,ManifestError> selected) on cpu {
    match (selected) {
        Ok(artifact) { return Ok(artifact); }
        Err(error) { return Err(PluginError::Description(error)); }
    }
}

result<void,PluginError> emit_archive_path(UnitSpan path,RuntimeLibrarySink sink) on cpu
    requires nonzero(sink.library) {
    if (path.length>2147483647u64) { return Err(PluginError::Native(INVALID_PARAMETER)); }
    let units=i32(path.length);
    let size=WideCharToMultiByte(UTF8,REJECT_INVALID_UTF16,path.data,units,address(),i32(0),address(),address());
    if (size==i32(0)) { return Err(PluginError::Native(GetLastError())); }
    let heap=GetProcessHeap();
    let text=HeapAlloc(heap,0,usize(size));
    if (text==address()) { return Err(PluginError::Native(OUT_OF_MEMORY)); }
    let written=WideCharToMultiByte(UTF8,REJECT_INVALID_UTF16,path.data,units,text,size,address(),address());
    if (written==i32(0)) {
        let status=GetLastError();
        HeapFree(heap,0,text);
        return Err(PluginError::Native(status));
    }
    sink.library(sink.context,ReportPart(text,usize(written)));
    HeapFree(heap,0,text);
    return Ok();
}

result<void,PluginError> emit_native_archive(read OpenPlugin package,PluginArtifact artifact,
    RuntimeLibrarySink sink) on cpu requires nonzero(sink.library) {
    let archive=try(plugin_artifact_path(package,artifact,ARCHIVE_EXTENSION));
    let result=emit_archive_path(native_span(archive),sink);
    release_native_path(archive);
    return result;
}

result<void,PluginError> emit_dependency_archive(read OpenPlugin provider,RuntimeLibrarySink sink) on cpu
    requires nonzero(sink.library) {
    let artifact=try(runtime_declaration(select_native_host_archive(provider.text,provider.description)));
    try(bind_plugin_artifact(provider,artifact));
    return emit_native_archive(provider,artifact,sink);
}

result<void,PluginError> emit_runtime_archives(read OpenPlugin package,PluginArtifact artifact,
    RuntimeLibrarySink sink) on cpu requires nonzero(sink.library) {
    let requirements=artifact.requires;
    if (requirements.kind!=JsonKind::Array) { return Err(PluginError::Dependency()); }
    try(emit_native_archive(package,artifact,sink));
    let root=plugin_root(native_span(package.directory));
    usize at=requirements.first+1u64;
    while (at<requirements.end-1u64) {
        let requirement=next_element(package.text,at);
        if (requirement.kind==JsonKind::Invalid) { break; }
        let provider=try(open_dependency(package,root,requirement));
        let result=emit_dependency_archive(provider,sink);
        close_plugin(provider);
        try(result);
    }
    return Ok();
}

bool is_package_path(ReportPart word) on cpu {
    if (word.bytes<u64(SDK_RUNTIME_PREFIX_BYTES)) { return false; }
    let prefix=SDK_RUNTIME_PREFIX;
    for (index in 0..SDK_RUNTIME_PREFIX_BYTES) {
        if (unsafe_position<u8>(report_offset(word.data,u64(index)))!=prefix[index]) { return false; }
    }
    return true;
}

result<void,PluginError> emit_system_libraries(ReportPart report,RuntimeLibrarySink sink) on cpu
    requires nonzero(sink.library) {
    if (report.bytes==0u64) { return Ok(); }
    if (report.bytes>2147483647u64) { return Err(PluginError::Native(INVALID_PARAMETER)); }
    if (MultiByteToWideChar(UTF8,REJECT_INVALID_UTF8,report.data,i32(report.bytes),address(),i32(0))==i32(0)) {
        return Err(PluginError::Native(GetLastError()));
    }
    usize offset=0u64;
    while (offset<report.bytes) {
        while (offset<report.bytes&&report_separator(report,offset)) { offset+=1u64; }
        let first=offset;
        while (offset<report.bytes&&!report_separator(report,offset)) {
            if (unsafe_position<u8>(report_offset(report.data,offset))==u8(0)) {
                return Err(PluginError::Native(INVALID_DATA));
            }
            offset+=1u64;
        }
        if (offset!=first) {
            let word=ReportPart(report_offset(report.data,first),offset-first);
            if (is_package_path(word)) { return Err(PluginError::Native(INVALID_DATA)); }
            sink.library(sink.context,word);
        }
    }
    return Ok();
}

result<void,PluginError> emit_system_file(read OpenPlugin package,PluginArtifact artifact,
    RuntimeLibrarySink sink) on cpu requires nonzero(sink.library) {
    try(bind_plugin_artifact(package,artifact));
    let path=try(plugin_artifact_path(package,artifact,REPORT_EXTENSION));
    let input=read_host_file(path.name,path.units);
    release_native_path(path);
    if (input.open_status!=0) { return Err(PluginError::Native(input.open_status)); }
    let bytes=input.bytes;
    result<void,PluginError> result=Ok();
    if (bytes.error.native_code!=0) { result=Err(PluginError::Native(bytes.error.native_code)); }
    else if (bytes.error.kind!=0) { result=Err(PluginError::Source(bytes.error)); }
    else { result=emit_system_libraries(ReportPart(bytes.data,bytes.length),sink); }
    if (bytes.data!=address()) { release_host_bytes(bytes.data); }
    return result;
}

result<void,PluginError> emit_runtime_libraries(read OpenPlugin package,RuntimeLibrarySink sink) on cpu
    requires nonzero(sink.library) {
    let archive=try(runtime_declaration(select_artifact(package.text,package.description,"native-runtime","windows-x64")));
    let system=try(runtime_declaration(select_artifact(package.text,package.description,"system-link-inputs","windows-x64")));
    try(emit_runtime_archives(package,archive,sink));
    return emit_system_file(package,system,sink);
}

extern "C" PluginInputIssue visit_runtime_libraries(UnitSpan root,address context,
    cfn<void,address,ReportPart> library) on cpu requires nonzero(library) {
    let manifest=join_ascii(root,"Plugins\\runtime\\BRuntime\\BRuntime.blplugin");
    if (manifest.status!=0) { return PluginInputIssue(1,manifest.status); }
    match (open_plugin_file(manifest)) {
        Err(error) { return describe_plugin_error(error); }
        Ok(package) {
            let result=emit_runtime_libraries(package,RuntimeLibrarySink(context,library));
            close_plugin(package);
            match (result) {
                Err(error) { return describe_plugin_error(error); }
                Ok() { return PluginInputIssue(0,0); }
            }
        }
    }
}
