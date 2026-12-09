module codec.library_call;
import blink.windows.native_rows;
import blink.windows.native_error;

struct LibraryValue { u32 scalar; u64 bits; };
struct LibraryData { address loaded; LibrarySpan buffers; LibrarySpan outputs; };

LibraryResult library_error(address host) on cpu {
    return LibraryResult(address(),host);
}

LibraryResult library_failure<const N:u32>(array<u8,N> message) on cpu requires nonzero(N) {
    return LibraryResult(new_native_error(address_of(message[0]),u64(N)),address());
}

LibraryResult named_library_failure<const N:u32>(LibraryText name,array<u8,N> message,bool prefix) on cpu
    requires nonzero(N) {
    let length=name.length+u64(N);
    let bytes=alloc_bytes(length);
    if(prefix){
        copy_bytes(bytes,address_of(message[0]),u64(N));
        copy_bytes(library_offset(bytes,u64(N)),name.data,name.length);
    } else {
        copy_bytes(bytes,name.data,name.length);
        copy_bytes(library_offset(bytes,name.length),address_of(message[0]),u64(N));
    }
    let error=new_native_error(bytes,length);
    free_bytes(bytes);
    return LibraryResult(error,address());
}

LibraryResult open_library(u32 backend,address cpu,address gpu,address factories,usize factory_count,address output,
    cfn<address,u32,address,address,usize,address> open) on cpu requires nonzero(open) {
    if(output==address()){return library_failure("null output handle");}
    unsafe_position<address>(output)=address();
    if(backend==0){
        if(cpu==address()){return library_failure("GPU 专属程序不能提交给 CPU");}
        return library_error(open(backend,cpu,factories,factory_count,output));
    }
    if(backend==1){
        if(gpu==address()){return library_failure("CPU 专属程序不能提交给 GPU");}
        return library_error(open(backend,gpu,factories,factory_count,output));
    }
    return library_failure("backend 必须为 CPU(0) 或 GPU(1)");
}

extern "C" i32 create_library(u32 backend,address cpu,address gpu,address factories,usize factory_count,
    address output,address message,usize capacity,LibraryHost host) on cpu
    requires nonzero(host.open) requires nonzero(host.report) {
    return library_result_status(open_library(backend,cpu,gpu,factories,factory_count,output,host.open),message,capacity,host.report);
}

extern "C" void destroy_library(address loaded,LibraryHost host) on cpu requires nonzero(host.drop) {
    if(loaded!=address()){host.drop(loaded);}
}

address library_offset(address data,usize bytes) on cpu {
    return unsafe_address(address_bits(data)+bytes);
}

LibraryBuffer library_buffer(address buffers,usize index) on cpu {
    return unsafe_position<LibraryBuffer>(library_offset(buffers,index*size_of<LibraryBuffer>()));
}

LibraryResult execute_library(address loaded,address buffers,usize count,address values,usize value_count,
    LibraryHost host) on cpu requires nonzero(host.binding) requires nonzero(host.copy) requires nonzero(host.execute) {
    usize index=0u64;
    usize output_count=0u64;
    while(index<count){
        let binding=host.binding(loaded,index);
        let buffer=library_buffer(buffers,index);
        if(binding.bytes!=0 && buffer.count!=0 && buffer.data==address()){
            return named_library_failure(binding.name," 的非空数据指针为空",false);
        }
        if(binding.writes!=0){output_count+=1u64;}
        index+=1u64;
    }
    let outputs=output_count==0u64?address():alloc_bytes(output_count*size_of<usize>());
    usize output=0u64;
    index=0u64;
    while(output<output_count){
        if(host.binding(loaded,index).writes!=0){
            unsafe_position<usize>(library_offset(outputs,output*size_of<usize>()))=index;
            output+=1u64;
        }
        index+=1u64;
    }
    let input=LibrarySpan(buffers,count);
    let selected=LibrarySpan(outputs,output_count);
    let data=LibraryData(loaded,input,selected);
    let invocation=LibraryInvocation(address_of(data),host.binding,host.copy);
    let result=host.execute(invocation,loaded,LibraryInputs(input,LibrarySpan(values,value_count),selected));
    free_bytes(outputs);
    return library_error(result);
}

extern "C" LibraryResult run_library_values(address loaded,address buffers,usize count,address values,
    usize value_count,LibraryHost host) on cpu requires nonzero(host.shape) requires nonzero(host.binding)
    requires nonzero(host.copy) requires nonzero(host.execute) {
    if(count!=host.shape(loaded).buffers){return library_failure("DLL 数据绑定数量与编译接口不一致");}
    return execute_library(loaded,buffers,count,values,value_count,host);
}

LibraryResult run_packed(address loaded,address buffers,address uniforms,LibraryHost host) on cpu
    requires nonzero(host.shape) requires nonzero(host.binding) requires nonzero(host.uniform)
    requires nonzero(host.decode) requires nonzero(host.copy) requires nonzero(host.execute) {
    if(loaded==address()){return library_failure("null handle");}
    let shape=host.shape(loaded);
    usize index=0u64;
    usize argument=0u64;
    usize count=0u64;
    while(index<shape.uniforms){
        let uniform=host.uniform(loaded,index);
        if(uniform.bytes!=0){
            let input=unsafe_position<address>(library_offset(uniforms,argument*size_of<address>()));
            if(input==address()){return named_library_failure(uniform.name,"null uniform: ",true);}
            count+=uniform.components;
            argument+=1u64;
        }
        index+=1u64;
    }
    let values=count==0u64?address():alloc_bytes(count*size_of<LibraryValue>());
    index=0u64;
    argument=0u64;
    usize position=0u64;
    while(index<shape.uniforms){
        let uniform=host.uniform(loaded,index);
        if(uniform.bytes!=0){
            let input=unsafe_position<address>(library_offset(uniforms,argument*size_of<address>()));
            host.decode(uniform.layout,input,library_offset(values,position*size_of<LibraryValue>()));
            position+=uniform.components;
            argument+=1u64;
        }
        index+=1u64;
    }
    let result=execute_library(loaded,buffers,shape.buffers,values,count,host);
    free_bytes(values);
    return result;
}

extern "C" i32 run_library_packed(address loaded,address buffers,address uniforms,address message,usize capacity,
    LibraryHost host) on cpu requires nonzero(host.shape) requires nonzero(host.binding)
    requires nonzero(host.uniform) requires nonzero(host.decode) requires nonzero(host.copy)
    requires nonzero(host.execute) requires nonzero(host.report) {
    return library_result_status(run_packed(loaded,buffers,uniforms,host),message,capacity,host.report);
}

extern "C" void read_library_page(LibraryInvocation invocation,usize index,usize start,address target,usize bytes) on cpu
    requires nonzero(invocation.binding) requires nonzero(invocation.copy) {
    let storage=unsafe_position<LibraryData>(invocation.state);
    let binding=invocation.binding(storage.loaded,index);
    if(binding.reads!=0 && binding.stride!=0){
        let from=library_offset(library_buffer(storage.buffers.data,index).data,start);
        invocation.copy(binding.layout,bytes/u64(binding.stride),u64(binding.stride),from,target);
    }
}

extern "C" address prepare_library_inputs(LibraryInvocation invocation,address context,
    cfn<LibraryStorage,address,usize,u32> allocate) on cpu
    requires nonzero(invocation.binding) requires nonzero(invocation.copy) requires nonzero(allocate) {
    let storage=unsafe_position<LibraryData>(invocation.state);
    usize index=0u64;
    while(index<storage.buffers.count){
        let input=library_buffer(storage.buffers.data,index);
        let allocated=allocate(context,index,input.count);
        if(allocated.error!=address()){return allocated.error;}
        let binding=invocation.binding(storage.loaded,index);
        if(binding.reads!=0){
            invocation.copy(binding.layout,u64(input.count),u64(binding.stride),input.data,allocated.words);
        }
        index+=1u64;
    }
    return address();
}

extern "C" void publish_library_outputs(LibraryInvocation invocation,address context,u32 compact,
    cfn<address,address,usize> data) on cpu
    requires nonzero(invocation.binding) requires nonzero(invocation.copy) requires nonzero(data) {
    let storage=unsafe_position<LibraryData>(invocation.state);
    usize at=0u64;
    while(at<storage.outputs.count){
        let index=unsafe_position<usize>(library_offset(storage.outputs.data,at*size_of<usize>()));
        let binding=invocation.binding(storage.loaded,index);
        let output=library_buffer(storage.buffers.data,index);
        let input=data(context,compact!=0?at:index);
        invocation.copy(binding.layout,u64(output.count),u64(binding.stride),input,output.data);
        at+=1u64;
    }
}

struct LibraryMessage { address data; usize remaining; };
extern "C" void append_library_text(address context,address source,usize length) on cpu {
    let message=unsafe_position<LibraryMessage>(context);
    usize count=min(length,message.remaining);
    while(count!=0u64 && count<length && (unsafe_position<u8>(library_offset(source,count))&u8(0xc0))==u8(0x80)){
        count-=1u64;
    }
    if(count!=0u64){copy_bytes(message.data,source,count);}
    let end=library_offset(message.data,count);
    unsafe_position<u8>(end)=u8(0);
    unsafe_position<LibraryMessage>(context)=LibraryMessage(end,count==length?message.remaining-count:0u64);
}

extern "C" i32 library_status(LibraryText value,address output,usize capacity,i32 code) on cpu {
    if(capacity!=0u64){
        LibraryMessage message=LibraryMessage(output,capacity-1u64);
        append_library_text(address_of(message),value.data,value.length);
    }
    return code;
}

i32 library_result_status(LibraryResult result,address output,usize capacity,
    cfn<i32,address,address,usize> report) on cpu requires nonzero(report) {
    if(result.host!=address()){return report(result.host,output,capacity);}
    if(result.native==address()){return library_status(LibraryText(address(),0u64),output,capacity,i32(0));}
    usize length=0u64;
    let bytes=native_error_text(result.native,address_of(length));
    let status=library_status(LibraryText(bytes,length),output,capacity,i32(-1));
    drop_native_error(result.native);
    return status;
}
