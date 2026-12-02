module bootstrap.msvc_link;
import blink.windows.path_core;
import bootstrap.ast_storage;
import bootstrap.bindings;
import bootstrap.cli;
import bootstrap.host_sdk;

extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address allocation) on cpu from "ucrtbase.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" i32 MultiByteToWideChar(u32 page,u32 flags,address bytes,i32 length,address output,i32 size)
    on cpu from "KERNEL32.dll";
extern "C" u32 GetLastError() on cpu from "KERNEL32.dll";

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

UnitSpan input_name(address output,UnitSpan identity,LinkInputKind kind,usize index) on cpu {
    WideWriter name=WideWriter(output,0u64);
    put_ascii(name,".blink-link-");
    put_wide(name,identity);
    put_ascii(name,"-");
    if(kind==LinkInputKind::Archive){
        put_number(name,index);
        put_ascii(name,".lib");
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

extern "C" LinkResult link_selected(LinkSources sources,LinkPaths paths,LinkHost host) on cpu
    requires nonzero(host.input) requires nonzero(host.consumed) requires nonzero(host.sdk) {
    let empty=SourceBytes(address(),0u64,StorageError(0,0));
    LinkResult result=LinkResult(HostWriteResult(HostWriteKind::Written,0),
        HostProcessOutput(empty,empty,0,0),0,MsvcFailure::None,0);
    let nodes=allocate(max(sources.libraries.count,sources.exports.count)*size_of<BindingNode>());
    let names=select_msvc_names(sources.libraries.spans,sources.libraries.count,sources.exports.spans,
        sources.exports.count,sources.sdk_prefix.bytes,sources.sdk_prefix.length,nodes);
    free(nodes);
    UnitSpan sdk=empty_span();
    if(names.needs_sdk!=0u64){
        sdk=host.sdk(host.context);
        if(address_bits(sdk.data)==0u64){return result;}
    }
    let code_end=sources.archives+sources.objects;
    let count=code_end+2u64;
    let input_paths=allocate(count*size_of<UnitSpan>());
    let filename=allocate((paths.identity.length+42u64)*2u64);
    usize index=0u64;
    usize created=0u64;
    while(index<count){
        LinkInputKind kind=LinkInputKind::Archive;
        usize item=index;
        if(index>=code_end){
            kind=index==code_end ? LinkInputKind::Imports : LinkInputKind::Resources;
            item=0u64;
        } else if(index>=sources.archives){
            kind=LinkInputKind::Code;
            item-=sources.archives;
        }
        let next=host.input(host.context,kind,item);
        if(next.failed!=0){break;}
        index+=1u64;
        if(address_bits(next.bytes.data)==0u64){continue;}
        let path=join_tool_path(paths.directory,input_name(filename,paths.identity,kind,item));
        if(address_bits(path.data)==0u64){
            result.written=HostWriteResult(HostWriteKind::OpenError,8);
            break;
        }
        result.written=write_host_input(path.data,path.length,next.bytes.data,next.bytes.bytes);
        if(result.written.kind==HostWriteKind::OpenError){
            release_host_wide(path.data);
            break;
        }
        unsafe_position<UnitSpan>(advance(input_paths,created*size_of<UnitSpan>()))=path;
        created+=1u64;
        if(result.written.kind!=HostWriteKind::Written){break;}
    }
    free(filename);
    host.consumed(host.context);
    bool linked=false;
    let inputs=MsvcGroup(input_paths,created);
    if(index==count && result.written.kind==HostWriteKind::Written){
        let packed=pack_arguments(paths,inputs,MsvcGroup(sources.libraries.spans,names.libraries),
            MsvcGroup(sources.exports.spans,names.exports),sdk);
        result.failure=packed.status.failure;
        result.status=packed.status.status;
        if(result.failure==MsvcFailure::None){
            result.process=run_host_process(paths.executable.data,paths.executable.length,
                packed.units.data,packed.units.length);
            free(packed.units.data);
            linked=result.process.status==0 && result.process.exit_code==0 &&
                result.process.stdout.error.kind==0 && result.process.stderr.error.kind==0;
        }
    }
    usize at=0u64;
    while(at<created){
        let path=path_at(inputs,at);
        let removed=remove_host_input(path.data,path.length);
        release_host_wide(path.data);
        if(linked && result.cleanup==0){result.cleanup=removed;}
        at+=1u64;
    }
    free(input_paths);
    return result;
}
