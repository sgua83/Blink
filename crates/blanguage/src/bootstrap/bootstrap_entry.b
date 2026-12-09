module bootstrap.bootstrap_entry;
import bootstrap.bootstrap_jobs;
import bootstrap.bootstrap_manifest;
import bootstrap.command_arguments;
import blink.windows.path_core;
import blink.windows.process_core;
import blink.windows.error;
import blink.windows.environment;
import blink.windows.system;
import codec.number_text;

UnitSpan native_path_argument(NativeArguments arguments,u64 index) on cpu {
    let address=unsafe_address(address_bits(arguments.spans)+index*size_of<CommandLineSpan>());
    let span=unsafe_position<CommandLineSpan>(address);
    return UnitSpan(span.data,u64(span.length));
}

extern "C" u32 GetCurrentProcessId() on cpu from "KERNEL32.dll";
extern "C" handle CreateSemaphoreW(address attributes,i32 initial,i32 maximum,address name) on cpu
    from "KERNEL32.dll";

struct BootstrapQuota { handle semaphore; u32 status; };

BootstrapQuota bootstrap_quota(u32 workers) on cpu {
    let prefix="--jobserver-auth=blink-bootstrap-";
    let variable=array<u16,16>(u16(67),u16(65),u16(82),u16(71),u16(79),u16(95),u16(77),u16(65),
        u16(75),u16(69),u16(70),u16(76),u16(65),u16(71),u16(83),u16(0));
    array<u16,44> configuration=array<u16,44>(u16(0));
    for(index in 0..33){configuration[index]=u16(prefix[index]);}
    let base=address_bits(address_of(configuration[0]));
    let process=GetCurrentProcessId();
    u32 value=process;
    u32 width=1;
    while(value>=10){width+=1;value/=10;}
    value=process;
    u32 cursor=33+width;
    while(cursor>33){
        cursor-=1;
        unsafe_position<u16>(unsafe_address(base+u64(cursor)*2u64))=u16(48+value%10);
        value/=10;
    }
    let name=unsafe_address(base+17u64*2u64);
    SetLastError(0);
    let semaphore=CreateSemaphoreW(address(),i32(workers-1),i32(workers),name);
    let status=GetLastError();
    if(semaphore==handle()){return BootstrapQuota(handle(),status);}
    if(status==183){
        CloseHandle(semaphore);
        return BootstrapQuota(handle(),status);
    }
    if(SetEnvironmentVariableW(address_of(variable[0]),address_of(configuration[0]))==0){
        let failure=GetLastError();
        CloseHandle(semaphore);
        return BootstrapQuota(handle(),failure);
    }
    return BootstrapQuota(semaphore,0);
}

BootstrapResult run_bootstrap_entry(NativeArguments arguments) on cpu {
    if(arguments.count!=7u64){return BootstrapResult(BootstrapOperation::Manifest,0u64,87);}
    let selected=argument_at(arguments.rows,0u64);
    BootstrapRole role=BootstrapRole::Runtime;
    if(is_token(selected,"linker")){role=BootstrapRole::Linker;}
    else if(is_token(selected,"compiler")){role=BootstrapRole::Compiler;}
    else if(!is_token(selected,"runtime")){return BootstrapResult(BootstrapOperation::Manifest,0u64,87);}

    let jobs=argument_at(arguments.rows,6u64);
    let workers=decimal_number(jobs.bytes,jobs.length,2147483647u64);
    if(workers.error!=NumberError::None||workers.value==0u64){
        return BootstrapResult(BootstrapOperation::Jobserver,0u64,87);
    }
    let quota=bootstrap_quota(u32(workers.value));
    if(quota.status!=0){return BootstrapResult(BootstrapOperation::Jobserver,0u64,quota.status);}
    let roots=BootstrapRoots(native_path_argument(arguments,1u64),native_path_argument(arguments,2u64),
        native_path_argument(arguments,3u64),native_path_argument(arguments,4u64),quota.semaphore);
    let result=run_bootstrap_manifest(native_path_argument(arguments,5u64),roots,role);
    CloseHandle(quota.semaphore);
    return result;
}

u32 main() on cpu {
    let arguments=read_tool_arguments();
    let result=run_bootstrap_entry(arguments);
    release_tool_arguments(arguments);
    if(result.operation==BootstrapOperation::Complete){return 0;}
    if(!println(u32(result.operation))||!println(result.ordinal)||!println(result.status)){return 1;}
    return u32(result.operation);
}
