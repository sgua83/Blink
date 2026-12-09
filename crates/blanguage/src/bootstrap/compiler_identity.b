module bootstrap.compiler_identity;
import bootstrap.build_digest;
import bootstrap.host_file;
import bootstrap.host_sdk;
import bootstrap.names;
import blink.text_core;
import codec.asset_file;
import blink.windows.directory;
import blink.windows.environment;
import blink.windows.error;
import blink.windows.file_native;
import blink.windows.native_rows;
import blink.windows.path_core;
import blink.windows.process;
import blink.windows.system;

struct IdentityFailure { u32 operation; u32 code; };

const u32 IDENTITY_ARCHIVE=1;
const u32 IDENTITY_SOURCE=2;
const u32 IDENTITY_CONFIGURATION=3;
const u32 IDENTITY_TOOLCHAIN=4;
const u32 IDENTITY_OUTPUT=5;
const u32 NOT_ENOUGH_MEMORY=8;
const u32 BAD_DATA=13;
const u32 FILE_NOT_FOUND=2;
const u32 NO_MORE_FILES=18;
const u32 DIRECTORY_ENTRY=16;

extern "C" i32 WideCharToMultiByte(u32 page,u32 flags,address input,i32 units,address target,i32 capacity,
    address default_char,address used_default) on cpu from "KERNEL32.dll";

IdentityFailure valid_identity() on cpu { return IdentityFailure(0,0); }

UnitSpan identity_path(NativePath path) on cpu { return UnitSpan(path.name,u64(path.units)); }

NativePath identity_child<const N:u32>(UnitSpan parent,array<u8,N> name) on cpu requires nonzero(N) {
    array<u16,N> wide=array<u16,N>(u16(0));
    for(index in 0..N){wide[index]=u16(name[index]);}
    return join_owned_path(parent,UnitSpan(address_of(wide[0]),u64(N)));
}

struct IdentityText { address bytes; u64 length; u32 status; };

IdentityText identity_utf8(UnitSpan path) on cpu {
    if(path.length==0u64){return IdentityText(address(),0u64,0);}
    let length=WideCharToMultiByte(65001,128,path.data,i32(path.length),address(),i32(0),address(),address());
    if(length==i32(0)){return IdentityText(address(),0u64,GetLastError());}
    let bytes=alloc_bytes(u64(length));
    let actual=WideCharToMultiByte(65001,128,path.data,i32(path.length),bytes,length,address(),address());
    if(actual==i32(0)){
        let status=GetLastError();
        free_bytes(bytes);
        return IdentityText(address(),0u64,status);
    }
    return IdentityText(bytes,u64(actual),0);
}

u32 write_identity(handle lines,address data,u64 bytes) on cpu {
    let written=write_host_bytes(lines,data,bytes);
    if(written.kind==HostWriteKind::Written){return 0;}
    return written.kind==HostWriteKind::NoProgress?29:written.status;
}

u32 emit_identity<const N:u32>(handle lines,array<u8,N> text) on cpu
    requires nonzero(N) {
    return write_identity(lines,address_of(text[0]),u64(N));
}

u32 rerun_text(IdentityText text,handle lines) on cpu {
    u32 status=emit_identity(lines,"cargo:rerun-if-changed=");
    if(status==0){status=write_identity(lines,text.bytes,text.length);}
    if(status==0){status=emit_identity(lines,"\n");}
    return status;
}

u32 rerun_input(UnitSpan path,handle lines) on cpu {
    let text=identity_utf8(path);
    if(text.status!=0){return text.status;}
    let status=rerun_text(text,lines);
    free_bytes(text.bytes);
    return status;
}

u32 remember_source(NativePath path,inout Rows paths) on cpu {
    if(path.status!=0){return path.status;}
    if(!reserve_one(paths,size_of<address>())){release_native_path(path);return NOT_ENOUGH_MEMORY;}
    let owner=alloc_bytes(size_of<NativePath>());
    unsafe_position<NativePath>(owner)=path;
    unsafe_position<address>(unsafe_address(address_bits(paths.data)+paths.count*size_of<address>()))=owner;
    paths.count+=1u64;
    return 0;
}

u64 entry_units(read FindData entry) on cpu {
    u32 length=0;
    while(length<260&&entry.name[length]!=u16(0)){length+=1;}
    return u64(length);
}

u32 discover_sources(UnitSpan parent,inout Rows paths) on cpu {
    let pattern=identity_child(parent,"*");
    if(pattern.status!=0){return pattern.status;}
    FindData entry;
    let search=FindFirstFileW(pattern.name,entry);
    u32 status=GetLastError();
    release_native_path(pattern);
    if(search==INVALID_HANDLE_VALUE){
        return status==FILE_NOT_FOUND?0:status;
    }
    status=0;
    while(true){
        let units=entry_units(entry);
        let dot=entry.name[0]==u16(46);
        let second=entry.name[1]==u16(46);
        if(!(dot&&(units==1u64||(units==2u64&&second)))){
            let child=join_owned_path(parent,UnitSpan(address_of(entry.name[0]),units));
            if(child.status!=0){status=child.status;break;}
            if((entry.attributes&DIRECTORY_ENTRY)!=0){
                status=discover_sources(identity_path(child),paths);
                release_native_path(child);
            }else{
                status=remember_source(child,paths);
            }
            if(status!=0){break;}
        }
        if(FindNextFileW(search,entry)==0){
            let code=GetLastError();
            if(code!=NO_MORE_FILES){status=code;}
            break;
        }
    }
    let closed=FindClose(search);
    if(status==0&&closed==0){status=GetLastError();}
    return status;
}

address identity_path_slot(Rows paths,u64 at) on cpu {
    return unsafe_position<address>(unsafe_address(address_bits(paths.data)+at*size_of<address>()));
}

extern "C" bool identity_path_less(address left,address right,address context) on cpu {
    let first=unsafe_position<NativePath>(unsafe_position<address>(left));
    let last=unsafe_position<NativePath>(unsafe_position<address>(right));
    return output_name_order(identity_path(first),identity_path(last),1)<i32(0);
}

u32 identity_read_status(HostReadError error) on cpu {
    if(error.kind==0){return 0;}
    if(error.native_code!=0){return error.native_code;}
    if(error.kind==2){return NOT_ENOUGH_MEMORY;}
    return BAD_DATA;
}

u32 digest_source(inout DigestState digest,NativePath path,handle lines) on cpu
    {
    let text=identity_utf8(identity_path(path));
    if(text.status!=0){return text.status;}
    let reported=rerun_text(text,lines);
    if(reported==0){digest_field(digest,DigestField(text.bytes,text.length));}
    free_bytes(text.bytes);
    if(reported!=0){return reported;}
    let file=read_host_file(path.name,path.units);
    if(file.open_status!=0){return file.open_status;}
    if(file.bytes.error.kind!=0){
        release_host_bytes(file.bytes.data);
        return identity_read_status(file.bytes.error);
    }
    digest_field(digest,DigestField(file.bytes.data,file.bytes.length));
    release_host_bytes(file.bytes.data);
    return 0;
}

u32 digest_source_tree(inout DigestState digest,handle lines) on cpu {
    let root=array<u16,3>(u16(115),u16(114),u16(99));
    let empty=UnitSpan(address(),0u64);
    let src=UnitSpan(address_of(root[0]),3u64);
    Rows paths=empty_rows();
    u32 status=discover_sources(src,paths);
    if(status==0){status=remember_source(identity_child(empty,"build-sdk.rs"),paths);}
    if(status==0){status=remember_source(identity_child(empty,"Cargo.toml"),paths);}
    if(status==0){status=remember_source(identity_child(empty,"..\\..\\Cargo.toml"),paths);}
    if(status==0){
        sort_rows<address>(paths.data,paths.count,address(),c_function(identity_path_less));
        u64 index=0u64;
        while(index<paths.count&&status==0){
            status=digest_source(digest,unsafe_position<NativePath>(identity_path_slot(paths,index)),lines);
            index+=1u64;
        }
    }
    u64 index=0u64;
    while(index<paths.count){
        let owner=identity_path_slot(paths,index);
        release_native_path(unsafe_position<NativePath>(owner));
        free_bytes(owner);
        index+=1u64;
    }
    free_bytes(paths.data);
    if(status==0){return rerun_input(src,lines);}
    return status;
}

u32 archive_failure(AssetFailure failure) on cpu {
    if(failure.kind==AssetFailureKind::None){return 0;}
    if(failure.kind==AssetFailureKind::System){return failure.code;}
    if(failure.kind==AssetFailureKind::UnexpectedEnd){return 38;}
    if(failure.kind==AssetFailureKind::WriteZero){return 29;}
    return BAD_DATA;
}

u32 stream_archive(inout DigestState digest,address input,address output,address buffer) on cpu {
    let extent=asset_length(input);
    if(extent.kind!=BldataLengthKind::Disk){
        let reason=archive_failure(unsafe_position<AssetFile>(input).failure);
        return reason!=0?reason:BAD_DATA;
    }
    u64 expected=extent.bytes;
    sha256_update(digest,address_of(expected),8u64);
    u64 remaining=expected;
    while(remaining!=0u64){
        let count=min(remaining,65536u64);
        if(asset_read_exact(input,buffer,count)==0){return archive_failure(unsafe_position<AssetFile>(input).failure);}
        if(asset_write_all(output,buffer,count)==0){return archive_failure(unsafe_position<AssetFile>(output).failure);}
        sha256_update(digest,buffer,count);
        remaining-=count;
    }
    if(asset_flush(output)==0){return archive_failure(unsafe_position<AssetFile>(output).failure);}
    return 0;
}

u32 capture_archive<const N:u32>(inout DigestState digest,UnitSpan output,array<u8,N> name,
    address buffer,handle lines) on cpu requires nonzero(N) {
    let native=array<u16,6>(u16(110),u16(97),u16(116),u16(105),u16(118),u16(101));
    let source=identity_child(UnitSpan(address_of(native[0]),6u64),name);
    if(source.status!=0){return source.status;}
    let reported=rerun_input(identity_path(source),lines);
    if(reported!=0){release_native_path(source);return reported;}
    AssetFile input=open_asset_file(source.name,source.units,0);
    release_native_path(source);
    if(input.failure.kind!=AssetFailureKind::None){return archive_failure(input.failure);}
    let target=identity_child(output,name);
    if(target.status!=0){close_asset_file(address_of(input));return target.status;}
    AssetFile destination=open_asset_file(target.name,target.units,1);
    release_native_path(target);
    if(destination.failure.kind!=AssetFailureKind::None){
        close_asset_file(address_of(input));
        return archive_failure(destination.failure);
    }
    let status=stream_archive(digest,address_of(input),address_of(destination),buffer);
    close_asset_file(address_of(destination));
    close_asset_file(address_of(input));
    return status;
}

struct IdentityVariable { address wide; u64 units; u32 status; };

IdentityVariable read_identity_variable<const N:u32>(array<u8,N> name) on cpu requires nonzero(N) {
    array<u16,N+1> key=array<u16,N+1>(u16(0));
    for(index in 0..N){key[index]=u16(name[index]);}
    SetLastError(0);
    let required=GetEnvironmentVariableW(address_of(key[0]),address(),0);
    if(required==0){return IdentityVariable(address(),0u64,GetLastError());}
    let wide=alloc_bytes(u64(required)*2u64);
    SetLastError(0);
    let units=GetEnvironmentVariableW(address_of(key[0]),wide,required);
    let code=GetLastError();
    if(units>=required||code!=0){
        free_bytes(wide);
        return IdentityVariable(address(),0u64,code!=0?code:122);
    }
    return IdentityVariable(wide,u64(units),0);
}

u32 digest_configuration<const N:u32>(inout DigestState digest,array<u8,N> name) on cpu requires nonzero(N) {
    digest_field(digest,DigestField(address_of(name[0]),u64(N)));
    let value=read_identity_variable(name);
    if(value.status==203){
        let missing="absent";
        digest_field(digest,DigestField(address_of(missing[0]),6u64));
        return 0;
    }
    if(value.status!=0){return value.status;}
    let text=identity_utf8(UnitSpan(value.wide,value.units));
    free_bytes(value.wide);
    if(text.status!=0){return text.status;}
    let present="present";
    digest_field(digest,DigestField(address_of(present[0]),7u64));
    digest_field(digest,DigestField(text.bytes,text.length));
    free_bytes(text.bytes);
    return 0;
}

u32 digest_toolchain(inout DigestState digest) on cpu {
    let rustc=read_identity_variable("RUSTC");
    if(rustc.status!=0){return rustc.status;}
    if(rustc.units==0u64){free_bytes(rustc.wide);return BAD_DATA;}
    let arguments=array<u16,4>(u16(45),u16(118),u16(86),u16(0));
    let tool=capture_host_process(rustc.wide,usize(rustc.units),address_of(arguments[0]),4u64,0);
    free_bytes(rustc.wide);
    u32 status=tool.status;
    if(status==0){status=tool.exit_code;}
    if(status==0){status=identity_read_status(tool.stdout.error);}
    if(status==0){status=identity_read_status(tool.stderr.error);}
    if(status==0){digest_field(digest,DigestField(tool.stdout.data,tool.stdout.length));}
    release_host_bytes(tool.stdout.data);
    release_host_bytes(tool.stderr.data);
    return status;
}

u32 publish_identity(inout DigestState digest,handle lines) on cpu {
    array<u8,32> digest_bytes=array<u8,32>(u8(0));
    array<u8,65> line=array<u8,65>(u8(0));
    sha256_finish(digest,address_of(digest_bytes[0]));
    write_hexadecimal(address_of(digest_bytes[0]),32u64,address_of(line[0]));
    line[64]=u8(10);
    let prefix=emit_identity(lines,"cargo:rustc-env=BLINK_COMPILER_ID=");
    if(prefix!=0){return prefix;}
    return write_identity(lines,address_of(line[0]),65u64);
}

IdentityFailure capture_compiler_inputs(UnitSpan output,handle lines) on cpu {
    DigestState digest=sha256_start();
    let scratch=alloc_bytes(65536u64);
    u32 status=capture_archive(digest,output,"blink_value_format.lib",scratch,lines);
    if(status==0){status=capture_archive(digest,output,"blink_compiled_targets.lib",scratch,lines);}
    if(status==0){status=capture_archive(digest,output,"blink_compiler_bootstrap.lib",scratch,lines);}
    free_bytes(scratch);
    if(status!=0){return IdentityFailure(IDENTITY_ARCHIVE,status);}
    status=digest_source_tree(digest,lines);
    if(status!=0){return IdentityFailure(IDENTITY_SOURCE,status);}
    status=digest_configuration(digest,"TARGET");
    if(status==0){status=digest_configuration(digest,"HOST");}
    if(status==0){status=digest_configuration(digest,"PROFILE");}
    if(status==0){status=digest_configuration(digest,"OPT_LEVEL");}
    if(status==0){status=digest_configuration(digest,"DEBUG");}
    if(status==0){status=digest_configuration(digest,"CARGO_ENCODED_RUSTFLAGS");}
    if(status==0){status=digest_configuration(digest,"CARGO_CFG_TARGET_FEATURE");}
    if(status==0){status=digest_configuration(digest,"CARGO_FEATURE_INSTALLED");}
    if(status==0){status=digest_configuration(digest,"CARGO_FEATURE_COMPILER");}
    if(status!=0){return IdentityFailure(IDENTITY_CONFIGURATION,status);}
    status=digest_toolchain(digest);
    if(status!=0){return IdentityFailure(IDENTITY_TOOLCHAIN,status);}
    status=publish_identity(digest,lines);
    if(status!=0){return IdentityFailure(IDENTITY_OUTPUT,status);}
    return valid_identity();
}

u32 publish_link_inputs(UnitSpan root,handle lines) on cpu {
    let text=identity_utf8(root);
    if(text.status!=0){return text.status;}
    u32 status=emit_identity(lines,"cargo:rustc-link-search=native=");
    if(status==0){status=write_identity(lines,text.bytes,text.length);}
    free_bytes(text.bytes);
    if(status==0){status=emit_identity(lines,"\ncargo:rustc-link-lib=static:-bundle=blink_value_format\ncargo:rustc-link-lib=static:-bundle=blink_compiled_targets\ncargo:rustc-link-lib=static:-bundle=blink_compiler_bootstrap\n");}
    return status;
}

IdentityFailure capture_compiler_identity() on cpu {
    let out=read_identity_variable("OUT_DIR");
    if(out.status!=0){return IdentityFailure(IDENTITY_CONFIGURATION,out.status);}
    let root=UnitSpan(out.wide,out.units);
    let lines=GetStdHandle(STD_OUTPUT_HANDLE);
    IdentityFailure result=capture_compiler_inputs(root,lines);
    if(result.operation==0){
        let status=publish_link_inputs(root,lines);
        if(status!=0){result=IdentityFailure(IDENTITY_OUTPUT,status);}
    }
    free_bytes(out.wide);
    return result;
}

void write_identity_status(handle stream,u32 status) on cpu {
    array<u8,11> line=array<u8,11>(u8(0));
    line[10]=u8(10);
    u32 remaining=status;
    u32 start=10;
    while(true){
        start-=1;
        unsafe_position<u8>(unsafe_address(address_bits(address_of(line[0]))+u64(start)))=u8(48+remaining%10);
        remaining/=10;
        if(remaining==0){break;}
    }
    write_identity(stream,unsafe_address(address_bits(address_of(line[0]))+u64(start)),11u64-u64(start));
}

u32 main() on cpu {
    let failure=capture_compiler_identity();
    if(failure.operation==0){return 0;}
    let error=GetStdHandle(STD_ERROR_HANDLE);
    if(failure.operation==IDENTITY_ARCHIVE){emit_identity(error,"Compiler archive capture failed, status ");}
    else if(failure.operation==IDENTITY_SOURCE){emit_identity(error,"Compiler source capture failed, status ");}
    else if(failure.operation==IDENTITY_CONFIGURATION){emit_identity(error,"Compiler build configuration failed, status ");}
    else if(failure.operation==IDENTITY_TOOLCHAIN){emit_identity(error,"Compiler toolchain capture failed, status ");}
    else{emit_identity(error,"Compiler Cargo output failed, status ");}
    write_identity_status(error,failure.code);
    return 1;
}
