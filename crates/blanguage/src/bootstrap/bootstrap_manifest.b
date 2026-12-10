module bootstrap.bootstrap_manifest;
import bootstrap.host_file;
import bootstrap.artifact_buffer;
import blink.windows.error;
import blink.windows.memory;

struct ManifestRow { BootstrapRole role; bool library; JobBytes name; JobBytes file; JobBytes needs; JobBytes instances; };
enum ManifestLine:u32 { Invalid()=0; Module(ManifestRow)=1; };
struct ManifestJob { NativePath source; NativePath output; ArtifactBuffer needs; ArtifactBuffer instances; };
struct ManifestJobs { address definitions; address inputs; address owners; u64 count; };

extern "C" i32 MultiByteToWideChar(u32 page,u32 flags,address input,i32 bytes,address output,i32 capacity) on cpu
    from "KERNEL32.dll";

u8 manifest_byte(JobBytes bytes,u64 index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(bytes.data)+index));
}

JobBytes manifest_field(inout JobBytes input,u8 delimiter) on cpu {
    u64 length=0u64;
    while(length<input.length&&manifest_byte(input,length)!=delimiter){length+=1u64;}
    let field=JobBytes(input.data,length);
    let consumed=length+(length<input.length?1u64:0u64);
    input=JobBytes(unsafe_address(address_bits(input.data)+consumed),input.length-consumed);
    return field;
}

ManifestLine manifest_row(JobBytes line) on cpu {
    JobBytes fields=line;
    while(fields.length!=0u64&&manifest_byte(fields,fields.length-1u64)==u8(13)){fields.length-=1u64;}
    let role_name=manifest_field(fields,u8(9));
    let root_name=manifest_field(fields,u8(9));
    let name=manifest_field(fields,u8(9));
    let file=manifest_field(fields,u8(9));
    let needs=manifest_field(fields,u8(9));
    if(role_name.length!=1u64||root_name.length!=1u64||name.length==0u64||file.length==0u64){
        return ManifestLine::Invalid();
    }
    let code=manifest_byte(role_name,0u64);
    let root=manifest_byte(root_name,0u64);
    if((code!=u8(115)&&code!=u8(108)&&code!=u8(99))||(root!=u8(108)&&root!=u8(115))){
        return ManifestLine::Invalid();
    }
    let role=code==u8(115)?BootstrapRole::Runtime:(code==u8(108)?BootstrapRole::Linker:BootstrapRole::Compiler);
    return ManifestLine::Module(ManifestRow(role,root==u8(108),name,file,needs,fields));
}

bool same_job(JobBytes left,JobBytes right) on cpu {
    if(left.length!=right.length){return false;}
    u64 index=0u64;
    while(index<left.length){
        if(manifest_byte(left,index)!=manifest_byte(right,index)){return false;}
        index+=1u64;
    }
    return true;
}

address manifest_definition(ManifestJobs jobs,u64 index) on cpu {
    return unsafe_address(address_bits(jobs.definitions)+index*size_of<ManifestRow>());
}

address manifest_owner(ManifestJobs jobs,u64 index) on cpu {
    return unsafe_address(address_bits(jobs.owners)+index*size_of<ManifestJob>());
}

address manifest_input(ManifestJobs jobs,u64 index) on cpu {
    return unsafe_address(address_bits(jobs.inputs)+index*size_of<BootstrapJob>());
}

NativePath job_path(UnitSpan root,JobBytes relative) on cpu {
    if(relative.length>2147483647u64){return NativePath(address(),address(),0u64,87);}
    let text=HeapAlloc(GetProcessHeap(),0,relative.length*size_of<u16>());
    if(text==address()){return NativePath(address(),address(),0u64,8);}
    let units=MultiByteToWideChar(65001,8,relative.data,i32(relative.length),text,i32(relative.length));
    NativePath path=NativePath(address(),address(),0u64,0);
    if(units==0){path.status=GetLastError();}
    else{path=join_owned_path(root,UnitSpan(text,u64(units)));}
    HeapFree(GetProcessHeap(),0,text);
    return path;
}

NativePath job_output(UnitSpan root,JobBytes name) on cpu {
    let value="value_format";
    let prefix="blink_compiler_";
    let shared="blink_";
    let extension=".obj";
    let first=same_job(name,JobBytes(address_of(value[0]),12u64))?JobBytes(address_of(shared[0]),6u64):JobBytes(address_of(prefix[0]),15u64);
    ArtifactBuffer filename=ArtifactBuffer(address(),0u64,0u64,false);
    append_encoded(address_of(filename),first.data,first.length);
    append_encoded(address_of(filename),name.data,name.length);
    append_encoded(address_of(filename),address_of(extension[0]),4u64);
    NativePath output=NativePath(address(),address(),0u64,8);
    if(!filename.failed){output=job_path(root,JobBytes(filename.data,filename.length));}
    release_artifact_bytes(filename.data);
    return output;
}

u32 resolve_job(ManifestJobs jobs,BootstrapRoots roots,u64 index) on cpu {
    let row=unsafe_position<ManifestRow>(manifest_definition(jobs,index));
    let owner=manifest_owner(jobs,index);
    let root=row.library?roots.library:roots.source;
    unsafe_position<ManifestJob>(owner).source=job_path(root,row.file);
    if(unsafe_position<ManifestJob>(owner).source.status!=0){return unsafe_position<ManifestJob>(owner).source.status;}
    unsafe_position<ManifestJob>(owner).output=job_output(roots.output,row.name);
    if(unsafe_position<ManifestJob>(owner).output.status!=0){return unsafe_position<ManifestJob>(owner).output.status;}

    JobBytes needs=row.needs;
    let dependencies=address_of(unsafe_position<ManifestJob>(owner).needs);
    while(needs.length!=0u64){
        let name=manifest_field(needs,u8(59));
        u64 dependency=0u64;
        while(dependency<jobs.count&&!same_job(name,unsafe_position<ManifestRow>(manifest_definition(jobs,dependency)).name)){
            dependency+=1u64;
        }
        if(dependency==jobs.count){return 2;}
        append_encoded(dependencies,address_of(dependency),size_of<u64>());
    }

    JobBytes instances=row.instances;
    let names=address_of(unsafe_position<ManifestJob>(owner).instances);
    while(instances.length!=0u64){
        let name=manifest_field(instances,u8(59));
        append_encoded(names,address_of(name),size_of<JobBytes>());
    }
    let owned=unsafe_position<ManifestJob>(owner);
    if(owned.needs.failed||owned.instances.failed){return 8;}
    unsafe_position<BootstrapJob>(manifest_input(jobs,index))=BootstrapJob(
        UnitSpan(owned.source.name,owned.source.units),root,UnitSpan(owned.output.name,owned.output.units),
        JobSpan(owned.needs.data,owned.needs.length/size_of<u64>()),
        JobSpan(owned.instances.data,owned.instances.length/size_of<JobBytes>()));
    return 0;
}

BootstrapResult run_manifest(JobBytes body,BootstrapRoots roots,BootstrapRole role) on cpu {
    ArtifactBuffer definitions=ArtifactBuffer(address(),0u64,0u64,false);
    JobBytes lines=body;
    u64 count=0u64;
    u64 target=0u64;
    u64 compiler=0u64;
    while(lines.length!=0u64){
        match(manifest_row(manifest_field(lines,u8(10)))){
            ManifestLine::Invalid(){
                release_artifact_bytes(definitions.data);
                return BootstrapResult(BootstrapOperation::Manifest,count,87);
            }
            ManifestLine::Module(row){
                if(u32(row.role)>u32(role)){break;}
                if(row.role==BootstrapRole::Runtime){target+=1u64;}
                if(row.role!=BootstrapRole::Compiler){compiler+=1u64;}
                append_encoded(address_of(definitions),address_of(row),size_of<ManifestRow>());
                count+=1u64;
            }
        }
    }
    if(definitions.failed||count==0u64){
        release_artifact_bytes(definitions.data);
        return BootstrapResult(BootstrapOperation::Manifest,count,definitions.failed?8:87);
    }

    let heap=GetProcessHeap();
    let inputs=HeapAlloc(heap,8,count*(size_of<BootstrapJob>()+size_of<ManifestJob>()));
    if(inputs==address()){
        release_artifact_bytes(definitions.data);
        return BootstrapResult(BootstrapOperation::Manifest,0u64,8);
    }
    let owners=unsafe_address(address_bits(inputs)+count*size_of<BootstrapJob>());
    let jobs=ManifestJobs(definitions.data,inputs,owners,count);

    u64 index=0u64;
    BootstrapResult result=BootstrapResult(BootstrapOperation::Complete,0u64,0);
    while(index<count){
        let status=resolve_job(jobs,roots,index);
        if(status!=0){
            result=BootstrapResult(BootstrapOperation::Manifest,index,status);
            break;
        }
        index+=1u64;
    }
    if(result.operation==BootstrapOperation::Complete){
        let shared=array<u16,22>(u16(98),u16(108),u16(105),u16(110),u16(107),u16(95),u16(118),u16(97),u16(108),u16(117),u16(101),u16(95),u16(102),u16(111),u16(114),u16(109),u16(97),u16(116),u16(46),u16(108),u16(105),u16(98));
        let target_file=array<u16,26>(u16(98),u16(108),u16(105),u16(110),u16(107),u16(95),u16(99),u16(111),u16(109),u16(112),u16(105),u16(108),u16(101),u16(100),u16(95),u16(116),u16(97),u16(114),u16(103),u16(101),u16(116),u16(115),u16(46),u16(108),u16(105),u16(98));
        let compiler_file=array<u16,28>(u16(98),u16(108),u16(105),u16(110),u16(107),u16(95),u16(99),u16(111),u16(109),u16(112),u16(105),u16(108),u16(101),u16(114),u16(95),u16(98),u16(111),u16(111),u16(116),u16(115),u16(116),u16(114),u16(97),u16(112),u16(46),u16(108),u16(105),u16(98));
        let archives=array<BootstrapArchive,3>(
            BootstrapArchive(UnitSpan(address_of(shared[0]),u64(shared.length)),0u64,target),
            BootstrapArchive(UnitSpan(address_of(target_file[0]),u64(target_file.length)),target,compiler-target),
            BootstrapArchive(UnitSpan(address_of(compiler_file[0]),u64(compiler_file.length)),compiler,count-compiler)
        );
        result=run_bootstrap_jobs(BootstrapInputs(roots.seed,roots.library,roots.output,roots.semaphore,
            JobSpan(inputs,count),JobSpan(address_of(archives[0]),u64(u32(role))+1u64)));
    }
    index=0u64;
    while(index<count){
        let owned=unsafe_position<ManifestJob>(manifest_owner(jobs,index));
        release_native_path(owned.source);
        release_native_path(owned.output);
        release_artifact_bytes(owned.needs.data);
        release_artifact_bytes(owned.instances.data);
        index+=1u64;
    }
    HeapFree(heap,0,inputs);
    release_artifact_bytes(definitions.data);
    return result;
}

extern "C" BootstrapResult run_bootstrap_manifest(UnitSpan manifest,BootstrapRoots roots,BootstrapRole role) on cpu {
    let read=read_host_file(manifest.data,manifest.length);
    BootstrapResult result=BootstrapResult(BootstrapOperation::Manifest,0u64,read.open_status);
    if(read.open_status==0){
        if(read.bytes.error.kind==0){
            result=run_manifest(JobBytes(read.bytes.data,read.bytes.length),roots,role);
        }else{
            result.status=read.bytes.error.native_code;
        }
        release_host_bytes(read.bytes.data);
    }
    return result;
}
