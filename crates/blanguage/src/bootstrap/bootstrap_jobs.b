module bootstrap.bootstrap_jobs;
import codec.value_wire;
import bootstrap.host_sdk;
import bootstrap.host_file;
import bootstrap.build_schedule;
import blink.windows.environment;
import blink.windows.error;
import blink.windows.memory;
import blink.windows.process;
import blink.windows.system;

void path_field(address output,UnitSpan path) on cpu {
    wide(path.length,output,c_function(append_encoded));
    append_encoded(output,path.data,path.length*size_of<u16>());
}

extern "C" ArtifactBuffer encode_bootstrap_jobs(JobSpan jobs) on cpu {
    ArtifactBuffer bytes=ArtifactBuffer(address(),0u64,0u64,false);
    let output=address_of(bytes);
    wide(jobs.count,output,c_function(append_encoded));
    // Slot two is zero in the installed seed's compiler-only request.
    wide(0u64,output,c_function(append_encoded));
    u64 index=0u64;
    while(index<jobs.count){
        let job=unsafe_position<BootstrapJob>(unsafe_address(address_bits(jobs.rows)+index*size_of<BootstrapJob>()));
        path_field(output,job.source);
        path_field(output,job.root);
        path_field(output,job.output);
        wide(job.dependencies.count,output,c_function(append_encoded));
        append_encoded(output,job.dependencies.rows,job.dependencies.count*size_of<u64>());
        wide(job.instances.count,output,c_function(append_encoded));
        u64 instance=0u64;
        while(instance<job.instances.count){
            let name=unsafe_position<JobBytes>(unsafe_address(address_bits(job.instances.rows)+instance*size_of<JobBytes>()));
            wide(name.length,output,c_function(append_encoded));
            append_encoded(output,name.data,name.length);
            instance+=1u64;
        }
        index+=1u64;
    }
    return bytes;
}

BootstrapResult bootstrap_result(BootstrapOperation operation,u32 status) on cpu {
    return BootstrapResult(operation,0u64,status);
}

BootstrapJob bootstrap_job(JobSpan jobs,u64 ordinal) on cpu {
    return unsafe_position<BootstrapJob>(unsafe_address(address_bits(jobs.rows)+ordinal*size_of<BootstrapJob>()));
}

BootstrapResult compile_jobs(BootstrapInputs inputs) on cpu {
    let tool=array<u16,10>(u16(98),u16(105),u16(110),u16(47),u16(98),u16(99),u16(46),u16(101),u16(120),u16(101));
    let compiler=join_owned_path(inputs.seed,UnitSpan(address_of(tool[0]),u64(tool.length)));
    if(compiler.status!=0){return bootstrap_result(BootstrapOperation::SeedPath,compiler.status);}

    let request=encode_bootstrap_jobs(inputs.jobs);
    if(request.failed){
        release_artifact_bytes(request.data);
        release_native_path(compiler);
        return bootstrap_result(BootstrapOperation::Request,8);
    }
    let pipe=create_uninherited_host_pipe();
    if(pipe.status!=0){
        release_artifact_bytes(request.data);
        release_native_path(compiler);
        return bootstrap_result(BootstrapOperation::Compile,pipe.status);
    }
    let command=array<u16,10>(u16(98),u16(111),u16(111),u16(116),u16(115),u16(116),u16(114),u16(97),u16(112),u16(0));
    let child=start_attached_host_process(UnitSpan(compiler.name,compiler.units),
        UnitSpan(address_of(command[0]),u64(command.length)),UnitSpan(address(),0u64),pipe.read_end);
    CloseHandle(pipe.read_end);
    release_native_path(compiler);
    if(child.status!=0){
        CloseHandle(pipe.write_end);
        release_artifact_bytes(request.data);
        return bootstrap_result(BootstrapOperation::Compile,child.status);
    }
    let written=write_host_bytes(pipe.write_end,request.data,request.length);
    CloseHandle(pipe.write_end);
    release_artifact_bytes(request.data);
    let result=finish_host_child(child.process);
    if(result.status!=0){return bootstrap_result(BootstrapOperation::Compile,result.status);}
    if(result.exit_code!=0){return bootstrap_result(BootstrapOperation::CompileExit,result.exit_code);}
    if(written.kind!=HostWriteKind::Written){return bootstrap_result(BootstrapOperation::CompileInput,written.status);}
    return bootstrap_result(BootstrapOperation::Complete,0);
}

void argument(inout ArtifactBuffer arguments,UnitSpan value) on cpu {
    let ending=u16(0);
    append_encoded(address_of(arguments),value.data,value.length*size_of<u16>());
    append_encoded(address_of(arguments),address_of(ending),size_of<u16>());
}

HostChild start_archive(BootstrapInputs inputs,UnitSpan linker,u64 ordinal) on cpu {
    let archive=unsafe_position<BootstrapArchive>(unsafe_address(address_bits(inputs.archives.rows)+ordinal*size_of<BootstrapArchive>()));
    let mode=array<u16,14>(u16(45),u16(45),u16(104),u16(111),u16(115),u16(116),u16(45),u16(97),u16(114),u16(99),u16(104),u16(105),u16(118),u16(101));
    let option=array<u16,2>(u16(45),u16(111));
    ArtifactBuffer arguments=ArtifactBuffer(address(),0u64,0u64,false);
    argument(arguments,UnitSpan(address_of(mode[0]),u64(mode.length)));
    u64 index=0u64;
    while(index<archive.count){
        let output=bootstrap_job(inputs.jobs,archive.first+index).output;
        let parent=canonical_parent_length(output);
        let separator=parent<output.length&&lexical_separator(unit(output,parent),false)?1u64:0u64;
        let name=parent+separator;
        argument(arguments,UnitSpan(unsafe_address(address_bits(output.data)+name*size_of<u16>()),output.length-name));
        index+=1u64;
    }
    argument(arguments,UnitSpan(address_of(option[0]),u64(option.length)));
    argument(arguments,archive.filename);
    HostChild child=HostChild(handle(),8);
    if(!arguments.failed){
        child=start_attached_host_process(linker,UnitSpan(arguments.data,arguments.length/size_of<u16>()),
            inputs.output,GetStdHandle(STD_INPUT_HANDLE));
    }
    release_artifact_bytes(arguments.data);
    return child;
}

struct ArchiveChild { handle process; u64 ordinal; };

BootstrapResult archive_exit(handle process,u64 ordinal) on cpu {
    let exit=finish_host_child(process);
    if(exit.status!=0){return BootstrapResult(BootstrapOperation::Archive,ordinal,exit.status);}
    if(exit.exit_code!=0){return BootstrapResult(BootstrapOperation::ArchiveExit,ordinal,exit.exit_code);}
    return bootstrap_result(BootstrapOperation::Complete,0);
}

BootstrapResult archive_jobs(BootstrapInputs inputs,handle semaphore) on cpu {
    let tool=array<u16,13>(u16(98),u16(105),u16(110),u16(47),u16(98),u16(108),u16(105),u16(110),u16(107),u16(46),u16(101),u16(120),u16(101));
    let linker=join_owned_path(inputs.seed,UnitSpan(address_of(tool[0]),u64(tool.length)));
    if(linker.status!=0){return bootstrap_result(BootstrapOperation::SeedPath,linker.status);}
    let children=HeapAlloc(GetProcessHeap(),0,inputs.archives.count*size_of<ArchiveChild>());
    if(children==address()){
        release_native_path(linker);
        return bootstrap_result(BootstrapOperation::Archive,8);
    }
    u64 started=0u64;
    u64 ordinal=0u64;
    BootstrapResult result=bootstrap_result(BootstrapOperation::Complete,0);
    while(ordinal<inputs.archives.count){
        let permit=WaitForSingleObject(semaphore,0);
        if(permit!=WAIT_OBJECT_0&&permit!=WAIT_TIMEOUT){
            result=bootstrap_result(BootstrapOperation::Jobserver,GetLastError());
            break;
        }
        let child=start_archive(inputs,UnitSpan(linker.name,linker.units),ordinal);
        if(child.status!=0){
            if(permit==WAIT_OBJECT_0){release_jobserver_permit(semaphore);}
            result=BootstrapResult(BootstrapOperation::Archive,ordinal,child.status);
            break;
        }
        if(permit==WAIT_OBJECT_0){
            unsafe_position<ArchiveChild>(unsafe_address(address_bits(children)+started*size_of<ArchiveChild>()))=ArchiveChild(child.process,ordinal);
            started+=1u64;
        }else{
            result=archive_exit(child.process,ordinal);
            if(result.operation!=BootstrapOperation::Complete){break;}
        }
        ordinal+=1u64;
    }
    release_native_path(linker);
    u64 index=0u64;
    while(index<started){
        let child=unsafe_position<ArchiveChild>(unsafe_address(address_bits(children)+index*size_of<ArchiveChild>()));
        let exit=archive_exit(child.process,child.ordinal);
        release_jobserver_permit(semaphore);
        if(result.operation==BootstrapOperation::Complete){result=exit;}
        index+=1u64;
    }
    HeapFree(GetProcessHeap(),0,children);
    return result;
}

extern "C" BootstrapResult run_bootstrap_jobs(BootstrapInputs inputs) on cpu {
    let jobserver=array<u16,26>(u16(66),u16(76),u16(73),u16(78),u16(75),u16(95),u16(66),u16(79),u16(79),u16(84),u16(83),u16(84),u16(82),u16(65),u16(80),u16(95),u16(74),u16(79),u16(66),u16(83),u16(69),u16(82),u16(86),u16(69),u16(82),u16(0));
    let enabled=array<u16,2>(u16(49),u16(0));
    let library=array<u16,24>(u16(66),u16(76),u16(73),u16(78),u16(75),u16(95),u16(66),u16(79),u16(79),u16(84),u16(83),u16(84),u16(82),u16(65),u16(80),u16(95),u16(76),u16(73),u16(66),u16(82),u16(65),u16(82),u16(89),u16(0));
    if(SetEnvironmentVariableW(address_of(jobserver[0]),address_of(enabled[0]))==0){
        return bootstrap_result(BootstrapOperation::Environment,GetLastError());
    }
    if(SetEnvironmentVariableW(address_of(library[0]),inputs.library.data)==0){
        return bootstrap_result(BootstrapOperation::Environment,GetLastError());
    }
    let compiled=compile_jobs(inputs);
    if(compiled.operation!=BootstrapOperation::Complete){return compiled;}
    return archive_jobs(inputs,inputs.semaphore);
}
