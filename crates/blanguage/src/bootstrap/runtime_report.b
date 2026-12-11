module bootstrap.runtime_report;
import blink.windows.error;
import blink.windows.memory;
import blink.windows.native_rows;
import blink.windows.path_core;
import blink.windows.system;
import bootstrap.bindings;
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

struct ReportPart { address data; usize bytes; };
struct RuntimeBuilder { Rows rows; address arena; };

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

result<void,PluginError> append_library(address builder,address data,usize bytes) on cpu {
    RuntimeBuilder state=unsafe_position<RuntimeBuilder>(builder);
    if (state.arena==address()) {
        state.arena=scratch_create();
        if (state.arena==address()) { return Err(PluginError::Native(OUT_OF_MEMORY)); }
    }
    address stored=address();
    if (bytes!=0u64) {
        stored=scratch_alloc(state.arena,u64(bytes));
        if (stored==address()) {
            unsafe_position<RuntimeBuilder>(builder)=state;
            return Err(PluginError::Native(OUT_OF_MEMORY));
        }
        copy_bytes(stored,data,u64(bytes));
    }
    if (!reserve_one(state.rows,size_of<BindingBytes>())) {
        unsafe_position<RuntimeBuilder>(builder)=state;
        return Err(PluginError::Native(OUT_OF_MEMORY));
    }
    unsafe_position<BindingBytes>(report_offset(state.rows.data,usize(state.rows.count)*size_of<BindingBytes>()))=
        BindingBytes(stored,u64(bytes));
    state.rows.count+=1u64;
    unsafe_position<RuntimeBuilder>(builder)=state;
    return Ok();
}

result<void,PluginError> emit_archive_path(UnitSpan path,address builder) on cpu {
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
    let appended=append_library(builder,text,usize(written));
    HeapFree(heap,0,text);
    return appended;
}

result<void,PluginError> emit_native_archive(read OpenPlugin package,PluginArtifact artifact,address builder) on cpu {
    let archive=try(plugin_artifact_path(package,artifact,ARCHIVE_EXTENSION));
    let result=emit_archive_path(native_span(archive),builder);
    release_native_path(archive);
    return result;
}

result<void,PluginError> emit_dependency_archive(read OpenPlugin provider,address builder) on cpu {
    let artifact=try(runtime_declaration(select_native_host_archive(provider.text,provider.description)));
    try(bind_plugin_artifact(provider,artifact));
    return emit_native_archive(provider,artifact,builder);
}

result<void,PluginError> emit_runtime_archives(read OpenPlugin package,PluginArtifact artifact,address builder) on cpu {
    let requirements=artifact.requires;
    if (requirements.kind!=JsonKind::Array) { return Err(PluginError::Dependency()); }
    try(emit_native_archive(package,artifact,builder));
    let root=plugin_root(native_span(package.directory));
    usize at=requirements.first+1u64;
    while (at<requirements.end-1u64) {
        let requirement=next_element(package.text,at);
        if (requirement.kind==JsonKind::Invalid) { break; }
        let provider=try(open_dependency(package,root,requirement));
        let result=emit_dependency_archive(provider,builder);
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

result<void,PluginError> emit_system_libraries(ReportPart report,address builder) on cpu {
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
            try(append_library(builder,word.data,word.bytes));
        }
    }
    return Ok();
}

result<void,PluginError> emit_system_file(read OpenPlugin package,PluginArtifact artifact,address builder) on cpu {
    try(bind_plugin_artifact(package,artifact));
    let path=try(plugin_artifact_path(package,artifact,REPORT_EXTENSION));
    let input=read_host_file(path.name,path.units);
    release_native_path(path);
    if (input.open_status!=0) { return Err(PluginError::Native(input.open_status)); }
    let bytes=input.bytes;
    result<void,PluginError> result=Ok();
    if (bytes.error.native_code!=0) { result=Err(PluginError::Native(bytes.error.native_code)); }
    else if (bytes.error.kind!=0) { result=Err(PluginError::Source(bytes.error)); }
    else { result=emit_system_libraries(ReportPart(bytes.data,bytes.length),builder); }
    if (bytes.data!=address()) { release_host_bytes(bytes.data); }
    return result;
}

result<void,PluginError> emit_runtime_libraries(read OpenPlugin package,address builder) on cpu {
    let archive=try(runtime_declaration(select_artifact(package.text,package.description,"native-runtime","windows-x64")));
    let system=try(runtime_declaration(select_artifact(package.text,package.description,"system-link-inputs","windows-x64")));
    try(emit_runtime_archives(package,archive,builder));
    return emit_system_file(package,system,builder);
}

extern "C" void release_runtime_libraries(RuntimeLibraries list) on cpu {
    free_bytes(list.rows.data);
    if (list.arena!=address()) { scratch_destroy(list.arena); }
}

extern "C" RuntimeLibraries collect_runtime_libraries(UnitSpan root) on cpu {
    let manifest=join_ascii(root,"Plugins\\runtime\\BRuntime\\BRuntime.blplugin");
    if (manifest.status!=0) {
        return RuntimeLibraries(empty_rows(),address(),PluginInputIssue(1,manifest.status));
    }
    match (open_plugin_file(manifest)) {
        Err(error) {
            return RuntimeLibraries(empty_rows(),address(),describe_plugin_error(error));
        }
        Ok(package) {
            RuntimeBuilder state=RuntimeBuilder(empty_rows(),address());
            let result=emit_runtime_libraries(package,address_of(state));
            close_plugin(package);
            match (result) {
                Err(error) {
                    release_runtime_libraries(RuntimeLibraries(state.rows,state.arena,PluginInputIssue(0,0)));
                    return RuntimeLibraries(empty_rows(),address(),describe_plugin_error(error));
                }
                Ok() { return RuntimeLibraries(state.rows,state.arena,PluginInputIssue(0,0)); }
            }
        }
    }
}
