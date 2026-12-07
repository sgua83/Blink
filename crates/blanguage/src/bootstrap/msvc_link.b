module bootstrap.msvc_link;
import blink.windows.path_core;
import bootstrap.archive;
import bootstrap.bindings;
import bootstrap.host_sdk;
import bootstrap.host_file;
import bootstrap.metadata;
import bootstrap.native_select;
import bootstrap.native_resources;

extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address allocation) on cpu from "ucrtbase.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" i32 MultiByteToWideChar(u32 page,u32 flags,address bytes,i32 length,address output,i32 size)
    on cpu from "KERNEL32.dll";
extern "C" u32 GetLastError() on cpu from "KERNEL32.dll";
extern "C" void SetLastError(u32 status) on cpu from "KERNEL32.dll";
extern "C" u32 GetEnvironmentVariableW(address name,address buffer,u32 capacity) on cpu from "KERNEL32.dll";
extern "C" handle GetModuleHandleW(address name) on cpu from "KERNEL32.dll";
extern "C" address GetProcAddress(handle library,address name) on cpu from "KERNEL32.dll";
extern "C" u32 GetTempPathW(u32 capacity,address output) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address destination,address source,usize count) on cpu from "KERNEL32.dll";
extern "C" i32 WideCharToMultiByte(u32 page,u32 flags,address text,i32 units,address output,i32 length,
    address default_char,address used_default) on cpu from "KERNEL32.dll";
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

const u32 ERROR_NOT_ENOUGH_MEMORY=8;
const u32 UTF8=65001;
const u32 REJECT_INVALID_UTF16=128;

address advance(address source,usize offset) on cpu {
    return unsafe_address(address_bits(source)+offset);
}

address allocate(usize bytes) on cpu {
    if(bytes==0u64){return address();}
    let result=malloc(bytes);
    if(address_bits(result)==0u64){abort();}
    return result;
}

UnitSpan empty_span() on cpu {return UnitSpan(address(),0u64);}

u16 unit_at(UnitSpan view,usize index) on cpu {
    return unsafe_position<u16>(advance(view.data,index*2u64));
}

struct MsvcText { u64 start; u64 units; };
struct MsvcWide { address data; u64 units; };
struct MsvcGroup { address spans; u64 count; };
struct MsvcArguments {
    address text;
    MsvcWide output;
    MsvcGroup inputs;
    MsvcWide import_library;
    MsvcGroup search_paths;
    MsvcGroup libraries;
    MsvcGroup exports;
    u64 stack_reserve;
};
// Paths borrow MsvcWide rows. Libraries and exports use MsvcText ranges into
// the caller's encoded names. The caller owns those inputs and the output.
struct MsvcWriter { address data; u64 units; };

void msvc_unit(inout MsvcWriter writer, u16 value) on cpu {
    unsafe_position<u16>(unsafe_address(address_bits(writer.data) + writer.units * 2u64)) = value;
    writer.units += 1u64;
}

void msvc_ascii<const N:u32 in {4,5,6,7,8,9,12,18}>(inout MsvcWriter writer, read array<u8,N> text) on cpu {
    u32 index = 0;
    while (index < N) {
        msvc_unit(writer, u16(text[index]));
        index += 1;
    }
}

void msvc_flag<const N:u32 in {4,6,7,8,9,12,18}>(inout MsvcWriter writer, read array<u8,N> flag) on cpu {
    msvc_ascii(writer, flag);
    msvc_unit(writer, u16(0));
}

void msvc_wide(inout MsvcWriter writer, MsvcWide span) on cpu {
    u64 index = 0u64;
    while (index < span.units) {
        address unit = unsafe_address(address_bits(span.data) + index * 2u64);
        msvc_unit(writer, unsafe_position<u16>(unit));
        index += 1u64;
    }
    msvc_unit(writer, u16(0));
}

void msvc_text(inout MsvcWriter writer, address text, MsvcText span) on cpu {
    address first = unsafe_address(address_bits(text) + span.start * 2u64);
    msvc_wide(writer, MsvcWide(first, span.units));
}

MsvcWide msvc_path(MsvcGroup group, u64 index) on cpu {
    return unsafe_position<MsvcWide>(
        unsafe_address(address_bits(group.spans) + index * size_of<MsvcWide>()));
}

MsvcText msvc_span(MsvcGroup group, u64 index) on cpu {
    return unsafe_position<MsvcText>(
        unsafe_address(address_bits(group.spans) + index * size_of<MsvcText>()));
}

void msvc_decimal(inout MsvcWriter writer, u64 number) on cpu {
    u64 value = number;
    u64 scale = 10000000000000000000u64;
    bool started = false;
    while (scale != 0u64) {
        u64 digit = value / scale;
        started = started || digit != 0u64;
        if (started) { msvc_unit(writer, u16(48u64 + digit)); }
        value -= digit * scale;
        scale /= 10u64;
    }
    msvc_unit(writer, u16(0));
}

u64 write_msvc_arguments(MsvcArguments input, address output) on cpu {
    MsvcWriter writer = MsvcWriter(output, 0u64);
    msvc_flag(writer, "/NOLOGO");
    msvc_flag(writer, "/MACHINE:X64");
    msvc_flag(writer, "/OPT:REF");
    msvc_flag(writer, "/OPT:ICF");
    msvc_flag(writer, "/NOEXP");
    msvc_ascii(writer, "/OUT:");
    msvc_wide(writer, input.output);
    u64 index = 0u64;
    while (index < input.inputs.count) {
        msvc_wide(writer, msvc_path(input.inputs, index));
        index += 1u64;
    }
    if (input.stack_reserve == 0u64) {
        msvc_flag(writer, "/DLL");
    } else {
        msvc_flag(writer, "/SUBSYSTEM:CONSOLE");
        msvc_ascii(writer, "/STACK:");
        msvc_decimal(writer, input.stack_reserve);
    }
    if (input.import_library.units == 0u64) {
        msvc_flag(writer, "/NOIMPLIB");
    } else {
        msvc_ascii(writer, "/IMPLIB:");
        msvc_wide(writer, input.import_library);
    }
    index = 0u64;
    while (index < input.search_paths.count) {
        msvc_ascii(writer, "/LIBPATH:");
        msvc_wide(writer, msvc_path(input.search_paths, index));
        index += 1u64;
    }
    index = 0u64;
    while (index < input.libraries.count) {
        msvc_text(writer, input.text, msvc_span(input.libraries, index));
        index += 1u64;
    }
    index = 0u64;
    while (index < input.exports.count) {
        msvc_ascii(writer, "/EXPORT:");
        msvc_text(writer, input.text, msvc_span(input.exports, index));
        index += 1u64;
    }
    return writer.units;
}

UnitSpan path_at(MsvcGroup view,usize index) on cpu {
    return unsafe_position<UnitSpan>(advance(view.spans,index*size_of<UnitSpan>()));
}

MsvcName name_at(MsvcGroup view,usize index) on cpu {
    return unsafe_position<MsvcName>(advance(view.spans,index*size_of<MsvcName>()));
}

bool has_nul(UnitSpan value) on cpu {
    usize index=0u64;
    while(index<value.length){
        if(unit_at(value,index)==u16(0)){return true;}
        index+=1u64;
    }
    return false;
}

struct WideWriter { address data; usize length; };

void put_unit(inout WideWriter writer,u16 value) on cpu {
    unsafe_position<u16>(advance(writer.data,writer.length*2u64))=value;
    writer.length+=1u64;
}

void put_wide(inout WideWriter writer,UnitSpan span) on cpu {
    usize index=0u64;
    while(index<span.length){
        put_unit(writer,unit_at(span,index));
        index+=1u64;
    }
}

void put_ascii<const N:u32>(inout WideWriter writer,read array<u8,N> value) on cpu {
    for(index in 0..N){put_unit(writer,u16(value[index]));}
}

void put_number(inout WideWriter writer,u64 value) on cpu {
    array<u8,20> digits=array<u8,20>(u8(0));
    u32 start=19;
    u64 remaining=value;
    for(index in 0..20){
        start=19-index;
        digits[start]=u8(48u64+remaining%10u64);
        remaining/=10u64;
        if(remaining==0u64){break;}
    }
    for(index in start..20){put_unit(writer,u16(digits[index]));}
}

UnitSpan input_name(address output,UnitSpan identity,LinkInputKind kind,usize index,bool is_archive) on cpu {
    WideWriter name=WideWriter(output,0u64);
    put_ascii(name,".blink-link-");
    put_wide(name,identity);
    put_ascii(name,"-");
    if(kind==LinkInputKind::Archive){
        put_number(name,index);
        if(is_archive){put_ascii(name,".lib");}else{put_ascii(name,".obj");}
    } else if(kind==LinkInputKind::Code){
        put_ascii(name,"code-");
        put_number(name,index);
        put_ascii(name,".obj");
    } else if(kind==LinkInputKind::Imports){
        put_ascii(name,"imports.lib");
    } else {
        put_ascii(name,"resources.obj");
    }
    return UnitSpan(output,name.length);
}

usize name_capacity(MsvcGroup names,UnitSpan sdk) on cpu {
    usize capacity=0u64;
    usize index=0u64;
    while(index<names.count){
        let name=name_at(names,index);
        capacity+=name.name.length;
        if(name.sdk_relative!=0u64){capacity+=sdk.length+1u64;}
        index+=1u64;
    }
    return capacity;
}

struct NameStatus { MsvcFailure failure; u32 status; };

NameStatus encode_names(inout WideWriter writer,MsvcGroup names,UnitSpan sdk,address ranges) on cpu {
    usize index=0u64;
    while(index<names.count){
        let name=name_at(names,index);
        let count=name.name.length;
        let first=writer.length;
        usize byte=0u64;
        while(byte<count){
            if(unsafe_position<u8>(advance(name.name.bytes,byte))==u8(0)){
                return NameStatus(MsvcFailure::InvalidText,0);
            }
            byte+=1u64;
        }
        if(count!=0u64){
            // UTF-16 never uses more code units than the original UTF-8 bytes.
            if(count>2147483647u64){return NameStatus(MsvcFailure::TextLength,0);}
            let size=MultiByteToWideChar(65001,8,name.name.bytes,i32(count),
                advance(writer.data,writer.length*2u64),i32(count));
            if(size==i32(0)){return NameStatus(MsvcFailure::TextSystem,GetLastError());}
            if(name.sdk_relative!=0u64){
                let relative=UnitSpan(advance(writer.data,writer.length*2u64),usize(size));
                let path=join_tool_path(sdk,relative);
                if(address_bits(path.data)==0u64){return NameStatus(MsvcFailure::TextSystem,8);}
                put_wide(writer,path);
                release_host_wide(path.data);
            } else {
                writer.length+=usize(size);
            }
        }
        unsafe_position<MsvcText>(advance(ranges,index*size_of<MsvcText>()))=
            MsvcText(first,writer.length-first);
        index+=1u64;
    }
    return NameStatus(MsvcFailure::None,0);
}

UnitSpan import_path(UnitSpan output) on cpu {
    array<u16,3> suffix=array<u16,3>(u16(108),u16(105),u16(98));
    let extension=UnitSpan(address_of(suffix[0]),3u64);
    let plan=extension_prepare(output,extension.length);
    let data=allocate(plan.length*2u64);
    extension_encode(output,extension,plan,data);
    return UnitSpan(data,plan.length);
}

struct PackedArguments { UnitSpan units; NameStatus status; };
struct LinkPaths {
    UnitSpan directory;
    UnitSpan executable;
    UnitSpan output;
    MsvcGroup search_paths;
    UnitSpan identity;
    u64 stack_reserve;
    u32 import_library;
};

PackedArguments pack_arguments(LinkPaths paths,MsvcGroup inputs,MsvcGroup libraries,MsvcGroup exports,
    UnitSpan sdk) on cpu {
    if(has_nul(paths.executable)){
        return PackedArguments(empty_span(),NameStatus(MsvcFailure::InvalidTool,0));
    }
    usize index=0u64;
    usize native_units=paths.output.length;
    while(index<paths.search_paths.count){
        let path=path_at(paths.search_paths,index);
        if(has_nul(path)){return PackedArguments(empty_span(),NameStatus(MsvcFailure::InvalidText,0));}
        native_units+=path.length;
        index+=1u64;
    }
    index=0u64;
    while(index<inputs.count){
        native_units+=path_at(inputs,index).length;
        index+=1u64;
    }
    let library_ranges=allocate(libraries.count*size_of<MsvcText>());
    let export_ranges=allocate(exports.count*size_of<MsvcText>());
    let data=allocate((name_capacity(libraries,sdk)+name_capacity(exports,empty_span()))*2u64);
    WideWriter text=WideWriter(data,0u64);
    NameStatus status=encode_names(text,libraries,sdk,library_ranges);
    if(status.failure==MsvcFailure::None){
        status=encode_names(text,exports,empty_span(),export_ranges);
    }
    UnitSpan result=empty_span();
    if(status.failure==MsvcFailure::None){
        let implib=paths.import_library==0 ? empty_span() : import_path(paths.output);
        let capacity=128u64+text.length+native_units+implib.length+inputs.count+
            paths.search_paths.count*10u64+libraries.count+exports.count*9u64;
        let packed=allocate(capacity*2u64);
        let input=MsvcArguments(text.data,MsvcWide(paths.output.data,paths.output.length),inputs,
            MsvcWide(implib.data,implib.length),paths.search_paths,MsvcGroup(library_ranges,libraries.count),
            MsvcGroup(export_ranges,exports.count),paths.stack_reserve);
        result=UnitSpan(packed,write_msvc_arguments(input,packed));
        free(implib.data);
    }
    free(data);
    free(export_ranges);
    free(library_ranges);
    return PackedArguments(result,status);
}

struct ArchiveRow { LinkArchive archive; usize object; };
struct LinkSources { MsvcGroup archives; MsvcGroup libraries; MsvcGroup exports; };

ArchiveRow archive_at(address rows,usize index) on cpu {
    return unsafe_position<ArchiveRow>(advance(rows,index*size_of<ArchiveRow>()));
}

LinkSources link_sources(usize objects,LinkHost host) on cpu
    requires nonzero(host.archive) requires nonzero(host.name) {
    address rows=allocate(objects*size_of<ArchiveRow>());
    usize archives=0u64;
    usize libraries=0u64;
    usize exports=0u64;
    usize index=0u64;
    while(index<objects){
        LinkArchive archive=host.archive(host.context,index);
        if(archive.bytes.data!=address()){
            unsafe_position<ArchiveRow>(advance(rows,archives*size_of<ArchiveRow>()))=ArchiveRow(archive,index);
            archives+=1u64;
            libraries+=archive.libraries;
            exports+=archive.exports;
        }
        index+=1u64;
    }
    address library_names=allocate(libraries*size_of<MsvcName>());
    address export_names=allocate(exports*size_of<MsvcName>());
    usize library=0u64;
    usize exported=0u64;
    index=0u64;
    while(index<archives){
        let row=archive_at(rows,index);
        usize slot=0u64;
        while(slot<row.archive.libraries){
            let name=host.name(host.context,row.object,false,slot);
            unsafe_position<MsvcName>(advance(library_names,library*size_of<MsvcName>()))=MsvcName(name,0u64);
            library+=1u64;
            slot+=1u64;
        }
        slot=0u64;
        while(slot<row.archive.exports){
            let name=host.name(host.context,row.object,true,slot);
            unsafe_position<MsvcName>(advance(export_names,exported*size_of<MsvcName>()))=MsvcName(name,0u64);
            exported+=1u64;
            slot+=1u64;
        }
        index+=1u64;
    }
    return LinkSources(MsvcGroup(rows,archives),MsvcGroup(library_names,libraries),MsvcGroup(export_names,exports));
}

LinkResult link_result(LinkOutputFailure output) on cpu {
    let empty=HostBytes(address(),0u64,HostReadError(0,0));
    return LinkResult(HostWriteResult(HostWriteKind::Written,0),HostProcessOutput(empty,empty,0,0),
        HostWide(address(),0,0,i32(0)),0,MsvcFailure::None,0,MsvcDiscovery::Found,output,ResourceIssue(0u64,BindingBytes(address(),0u64)),0);
}

bool process_output_ready(HostProcessOutput output) on cpu {
    return output.status==0 && output.stdout.error.kind==0 && output.stderr.error.kind==0;
}

HostWide decode_diagnostics(HostProcessOutput process) on cpu {
    let bytes=process.stdout.length+process.stderr.length;
    if(bytes==0u64){return HostWide(address(),0,0,i32(0));}
    // The original combined diagnostic is decoded as one stdout/stderr byte stream.
    address joined=address();
    address data=process.stdout.data;
    if(process.stdout.length==0u64){
        data=process.stderr.data;
    } else if(process.stderr.length!=0u64){
        joined=allocate(bytes);
        RtlMoveMemory(joined,process.stdout.data,process.stdout.length);
        RtlMoveMemory(advance(joined,process.stdout.length),process.stderr.data,process.stderr.length);
        data=joined;
    }
    let decoded=decode_host_text(data,i32(bytes),HostText::LinkOutput);
    free(joined);
    return decoded;
}

struct StagedInputs { address paths; usize count; address filename; UnitSpan directory; UnitSpan identity; };
struct StagedResult { HostWriteResult written; bool complete; };

HostWriteResult stage_input(inout StagedInputs staged,HostFilePart input,LinkInputKind kind,usize item) on cpu {
    let archive=kind==LinkInputKind::Archive && has_signature(input.data,input.bytes);
    let path=join_tool_path(staged.directory,input_name(staged.filename,staged.identity,kind,item,archive));
    if(path.data==address()){return HostWriteResult(HostWriteKind::OpenError,8);}
    let written=write_host_input(path.data,path.length,input.data,input.bytes);
    if(written.kind==HostWriteKind::OpenError){
        release_host_wide(path.data);
    } else {
        unsafe_position<UnitSpan>(advance(staged.paths,staged.count*size_of<UnitSpan>()))=path;
        staged.count+=1u64;
    }
    return written;
}

StagedResult stage_inputs(inout StagedInputs staged,MsvcGroup archives,usize objects,HostFilePart resources,LinkHost host) on cpu
    requires nonzero(host.input) {
    usize index=0u64;
    while(index<archives.count){
        let archive=archive_at(archives.spans,index);
        let written=stage_input(staged,archive.archive.bytes,LinkInputKind::Archive,index);
        if(written.kind!=HostWriteKind::Written){return StagedResult(written,false);}
        index+=1u64;
    }
    index=0u64;
    while(index<objects){
        let input=host.input(host.context,LinkInputKind::Code,index);
        if(input.failed!=0){return StagedResult(HostWriteResult(HostWriteKind::Written,0),false);}
        let written=stage_input(staged,input.bytes,LinkInputKind::Code,index);
        if(written.kind!=HostWriteKind::Written){return StagedResult(written,false);}
        index+=1u64;
    }
    let imports=host.input(host.context,LinkInputKind::Imports,0u64);
    if(imports.failed!=0){return StagedResult(HostWriteResult(HostWriteKind::Written,0),false);}
    if(imports.bytes.data!=address()){
        let written=stage_input(staged,imports.bytes,LinkInputKind::Imports,0u64);
        if(written.kind!=HostWriteKind::Written){return StagedResult(written,false);}
    }
    if(resources.data!=address()){
        let written=stage_input(staged,resources,LinkInputKind::Resources,0u64);
        return StagedResult(written,written.kind==HostWriteKind::Written);
    }
    return StagedResult(HostWriteResult(HostWriteKind::Written,0),true);
}

LinkResult link_selected(LinkSources sources,LinkPaths paths,usize objects,HostFilePart resources,LinkHost host) on cpu
    requires nonzero(host.input) requires nonzero(host.consumed) requires nonzero(host.sdk) {
    LinkResult result=link_result(LinkOutputFailure::Native);
    let nodes=allocate(max(sources.libraries.count,sources.exports.count)*size_of<BindingNode>());
    let sdk_prefix=SDK_RUNTIME_PREFIX;
    let names=select_msvc_names(sources.libraries.spans,sources.libraries.count,sources.exports.spans,
        sources.exports.count,address_of(sdk_prefix[0]),u64(SDK_RUNTIME_PREFIX_BYTES),nodes);
    free(nodes);
    UnitSpan sdk=empty_span();
    if(names.needs_sdk!=0u64){
        sdk=host.sdk(host.context);
        if(address_bits(sdk.data)==0u64){return result;}
    }
    let count=sources.archives.count+objects+2u64;
    let input_paths=allocate(count*size_of<UnitSpan>());
    let filename=allocate((paths.identity.length+42u64)*2u64);
    StagedInputs staged=StagedInputs(input_paths,0u64,filename,paths.directory,paths.identity);
    let prepared=stage_inputs(staged,sources.archives,objects,resources,host);
    result.written=prepared.written;
    free(filename);
    host.consumed(host.context);
    bool linked=false;
    let inputs=MsvcGroup(input_paths,staged.count);
    if(prepared.complete){
        let packed=pack_arguments(paths,inputs,MsvcGroup(sources.libraries.spans,names.libraries),
            MsvcGroup(sources.exports.spans,names.exports),sdk);
        result.failure=packed.status.failure;
        result.status=packed.status.status;
        if(result.failure==MsvcFailure::None){
            result.process=run_host_process(paths.executable.data,paths.executable.length,
                packed.units.data,packed.units.length);
            free(packed.units.data);
            if(process_output_ready(result.process)){
                linked=result.process.exit_code==0;
                if(!linked){
                    if(result.process.stdout.length+result.process.stderr.length>2147483647u64){
                        result.diagnostic=HostWide(address(),0,0,i32(-1));
                    } else {
                        result.diagnostic=decode_diagnostics(result.process);
                    }
                }
            }
        }
    }
    usize at=0u64;
    while(at<staged.count){
        let path=path_at(inputs,at);
        let removed=remove_host_input(path.data,path.length);
        release_host_wide(path.data);
        if(linked && result.cleanup==0){result.cleanup=removed;}
        at+=1u64;
    }
    free(input_paths);
    if(linked && result.cleanup==0){result.output=LinkOutputFailure::None;}
    return result;
}

NativePath msvc_program_files() on cpu {
    let name=array<u16,18>(u16(80),u16(114),u16(111),u16(103),u16(114),u16(97),u16(109),u16(70),u16(105),
        u16(108),u16(101),u16(115),u16(40),u16(120),u16(56),u16(54),u16(41),u16(0));
    let key=address_of(name[0]);
    u32 capacity=GetEnvironmentVariableW(key,address(),0);
    if(capacity==0){return NativePath(address(),address(),0u64,GetLastError());}
    let heap=GetProcessHeap();
    while (true) {
        let data=HeapAlloc(heap,0,u64(capacity)*2u64);
        if (data==address()) { return NativePath(address(),address(),0u64,8); }
        SetLastError(0);
        let units=GetEnvironmentVariableW(key,data,capacity);
        let status=units==0 ? GetLastError() : 0;
        if (units<capacity && status==0) { return NativePath(data,data,u64(units),0); }
        HeapFree(heap,0,data);
        if (status!=0) { return NativePath(address(),address(),0u64,status); }
        capacity=units>capacity ? units : capacity+1;
    }
}

u32 msvc_temp_path(address output,u32 capacity) on cpu {
    let module_name=array<u16,13>(u16(75),u16(69),u16(82),u16(78),u16(69),u16(76),
        u16(51),u16(50),u16(46),u16(100),u16(108),u16(108),u16(0));
    let api_name=array<u8,14>(u8(71),u8(101),u8(116),u8(84),u8(101),u8(109),u8(112),u8(80),
        u8(97),u8(116),u8(104),u8(50),u8(87),u8(0));
    let kernel=GetModuleHandleW(address_of(module_name[0]));
    let entry=kernel==handle() ? address() : GetProcAddress(kernel,address_of(api_name[0]));
    if (entry==address()) { return GetTempPathW(capacity,output); }
    let temp=unsafe_function<cfn<u32,u32,address>>(entry);
    return temp(capacity,output);
}

LinkResult link_with_resources(LinkRequest request,LinkHost host,bool dll,HostFilePart resources) on cpu
    requires nonzero(host.archive) requires nonzero(host.name)
    requires nonzero(host.input) requires nonzero(host.consumed) requires nonzero(host.sdk) {
    LinkResult result=link_result(LinkOutputFailure::Native);
    let program_files=msvc_program_files();
    if(program_files.status==203){return link_result(LinkOutputFailure::MissingProgramFiles);}
    if(program_files.status!=0){
        result.discovery=MsvcDiscovery::System;
        result.status=program_files.status;
        return result;
    }
    MsvcTools tools=discover_msvc_tools(UnitSpan(program_files.name,program_files.units));
    release_native_path(program_files);
    if(tools.failure==MsvcDiscovery::Found){
        array<u16,261> directory=array<u16,261>(u16(0));
        let units=msvc_temp_path(address_of(directory[0]),261);
        if(units==0||units>=261){
            result.discovery=MsvcDiscovery::System;
            result.status=units==0 ? GetLastError() : 206;
        } else {
            let identity=temporary_identity();
            if(identity.status!=0){
                result.discovery=MsvcDiscovery::System;
                result.status=identity.status;
            } else {
                LinkSources sources=link_sources(request.objects,host);
                let paths=LinkPaths(UnitSpan(address_of(directory[0]),u64(units)),tools.paths[0],request.path,
                    MsvcGroup(address_of(tools.paths[1]),3u64),UnitSpan(address_of(identity.units[0]),32u64),
                    dll ? 0u64 : request.plan.stack_reserve,u32(dll));
                result=link_selected(sources,paths,request.objects,resources,host);
                free(sources.archives.spans);
                free(sources.libraries.spans);
                free(sources.exports.spans);
            }
        }
    } else {
        result.discovery=tools.failure;
        result.status=tools.status;
        result.process=tools.output;
    }
    for(index in 0..4){
        if(tools.paths[index].data!=address()){release_host_wide(tools.paths[index].data);}
    }
    return result;
}

LinkResult link_msvc(LinkRequest request,LinkHost host,bool dll) on cpu
    requires nonzero(host.archive) requires nonzero(host.name) requires nonzero(host.resource)
    requires nonzero(host.input) requires nonzero(host.consumed) requires nonzero(host.sdk) {
    let object=encode_object(ResourceFeed(host.context,request.objects,host.resource));
    if(object.issue.error!=0u64 || object.coff!=0){
        LinkResult result=link_result(LinkOutputFailure::Native);
        result.resources=object.issue;
        result.coff=object.coff;
        return result;
    }
    let result=link_with_resources(request,host,dll,HostFilePart(object.bytes.bytes,object.bytes.length));
    release_object(object.bytes.bytes);
    return result;
}

HostWriteResult write_link_companion(UnitSpan target, UnitSpan extension, MetadataBytes content) on cpu {
    ExtensionPlan plan = extension_prepare(target, extension.length);
    handle heap = GetProcessHeap();
    address path = HeapAlloc(heap, 0, (plan.length + 1u64) * 2u64);
    if (address_bits(path) == 0u64) {
        return HostWriteResult(HostWriteKind::OpenError, u32(ERROR_NOT_ENOUGH_MEMORY));
    }
    extension_encode(target, extension, plan, path);
    unsafe_position<u16>(unsafe_address(address_bits(path) + plan.length * 2u64)) = u16(0);
    HostWriteResult written = write_host_output(path, plan.length, content.bytes, content.length);
    HeapFree(heap, 0, path);
    return written;
}

HostWriteResult write_link_bindings(UnitSpan path, LinkBindings bindings, MetadataBytes library) on cpu {
    let header = array<u16,5>(u16(97), u16(98), u16(105), u16(46), u16(104));
    HostWriteResult written = write_link_companion(path, UnitSpan(address_of(header[0]), 5u64), bindings.header);
    if (written.kind != HostWriteKind::Written) { return written; }

    MetadataBytes binding = bindings.rust;
    usize size = rust_link_binding(binding, bindings.prefix, library, address());
    address rendered = address();
    handle heap = GetProcessHeap();
    if (size != 0u64) {
        rendered = HeapAlloc(heap, 0, size);
        if (address_bits(rendered) == 0u64) {
            return HostWriteResult(HostWriteKind::OpenError, u32(ERROR_NOT_ENOUGH_MEMORY));
        }
        usize bytes = rust_link_binding(binding, bindings.prefix, library, rendered);
        binding = MetadataBytes(rendered, bytes);
    }
    let rust = array<u16,2>(u16(114), u16(115));
    written = write_link_companion(path, UnitSpan(address_of(rust[0]), 2u64), binding);
    if (address_bits(rendered) != 0u64) { HeapFree(heap, 0, rendered); }
    return written;
}

LinkResult link_dll(LinkRequest request,LinkHost host) on cpu
    requires nonzero(host.archive) requires nonzero(host.name) requires nonzero(host.resource)
    requires nonzero(host.input) requires nonzero(host.consumed) requires nonzero(host.sdk) {
    UnitSpan stem=file_stem(request.path);
    if(stem.length==0u64){return link_result(LinkOutputFailure::LibraryName);}
    i32 size=WideCharToMultiByte(UTF8,REJECT_INVALID_UTF16,stem.data,i32(stem.length),
        address(),i32(0),address(),address());
    if(size==i32(0)){return link_result(LinkOutputFailure::LibraryName);}
    handle heap=GetProcessHeap();
    address bytes=HeapAlloc(heap,0,usize(size));
    if(bytes==address()){
        LinkResult result=link_result(LinkOutputFailure::None);
        result.written=HostWriteResult(HostWriteKind::OpenError,ERROR_NOT_ENOUGH_MEMORY);
        return result;
    }
    i32 written=WideCharToMultiByte(UTF8,REJECT_INVALID_UTF16,stem.data,i32(stem.length),
        bytes,size,address(),address());
    LinkResult result=link_result(LinkOutputFailure::LibraryName);
    if(written!=i32(0)){
        result=link_msvc(request,host,true);
        if(result.output==LinkOutputFailure::None){
            result.written=write_link_bindings(request.path,request.bindings,MetadataBytes(bytes,usize(written)));
        }
    }
    HeapFree(heap,0,bytes);
    return result;
}

extern "C" LinkResult deliver_link_output(LinkRequest request,LinkHost host) on cpu
    requires nonzero(host.archive) requires nonzero(host.name) requires nonzero(host.resource)
    requires nonzero(host.input) requires nonzero(host.consumed) requires nonzero(host.sdk)
    requires nonzero(host.pe) {
    u32 directory=create_output_directories(request.parent.data,request.parent.length);
    if(directory!=0){
        LinkResult result=link_result(LinkOutputFailure::None);
        result.written=HostWriteResult(HostWriteKind::OpenError,directory);
        return result;
    }
    if(request.plan.product==EntryProduct::Pe){
        HostFilePart image=host.pe(host.context,request.plan.stack_reserve);
        if(image.data==address()){return link_result(LinkOutputFailure::Native);}
        LinkResult result=link_result(LinkOutputFailure::None);
        result.written=write_host_output(request.path.data,request.path.length,image.data,image.bytes);
        return result;
    }
    if(request.plan.product==EntryProduct::HostApplication){return link_msvc(request,host,false);}
    if(request.plan.product==EntryProduct::Dll){return link_dll(request,host);}
    return link_result(request.plan.product==EntryProduct::DllWithoutArchive
        ? LinkOutputFailure::MissingArchive : LinkOutputFailure::NoProduct);
}
