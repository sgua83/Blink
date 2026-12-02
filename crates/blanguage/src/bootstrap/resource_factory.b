module bootstrap.resource_factory;
import bootstrap.bindings;
import bootstrap.ir_dataflow;
import bootstrap.object_emit;
import bootstrap.unwind;
import bootstrap.x64_instruction;

extern "C" usize write_factory_suffix(address output) on cpu {
    array<u8,10> suffix="_resources";
    for(index in 0..10){
        unsafe_position<u8>(unsafe_address(address_bits(output)+usize(index)))=suffix[index];
    }
    return 10u64;
}

extern "C" usize write_range_name(BindingBytes prefix,usize index,address output) on cpu {
    array<u8,14> stem="__blink_range_";
    for(i in 0..14){
        unsafe_position<u8>(unsafe_address(address_bits(output)+usize(i)))=stem[i];
    }
    usize at=0u64;
    while(at<prefix.length){
        unsafe_position<u8>(unsafe_address(address_bits(output)+14u64+at))=
            unsafe_position<u8>(unsafe_address(address_bits(prefix.bytes)+at));
        at+=1u64;
    }
    at+=14u64;
    unsafe_position<u8>(unsafe_address(address_bits(output)+at))=u8(95);
    at+=1u64;
    array<u8,20> digits=array<u8,20>(u8(0));
    u32 first=19;
    usize remaining=index;
    for(i in 0..20){
        first=19-i;
        digits[first]=u8(48u64+remaining%10u64);
        remaining/=10u64;
        if(remaining==0u64){break;}
    }
    for(i in first..20){
        unsafe_position<u8>(unsafe_address(address_bits(output)+at))=digits[i];
        at+=1u64;
    }
    return at;
}

extern "C" ModuleFactoryPlan plan_module_factory(usize section, u64 bytes, u64 entries, address code) on cpu {
    let ranges=section+(entries==0u64 ? 0u64 : 1u64);
    let text=ranges+1u64;
    let image=module_factory_code(bytes,entries,code);
    let plan=function_sections(text,0,0,address());
    return ModuleFactoryPlan(section,ranges,text,entries*size_of<u64>(),image.length,
        image.image_field,image.ranges_field,plan.text_flags,u16(1));
}

usize publish_leaf(usize section, FactoryName name, u64 length, address output, WrapperHost host) on cpu
    requires nonzero(host.publish) {
    let none=address();
    let plan=function_sections(section,0,0,none);
    host.publish(output,WrapperOutput(name,length,0u64,0,BindingBytes(none,0u64),none,plan));
    return section+1u64;
}

usize publish_call(usize section, FactoryName name, ResourceCallCode code, u32 frame,
    u32 has_data, u64 data_bytes, address output, WrapperHost host) on cpu
    requires nonzero(host.publish) {
    let text=section+u64(has_data);
    array<u8,12> record;
    array<u8,12> unwind;
    let operation=Operation(u8(code.prolog),u8(0),u16(1),frame);
    let length=unwind_write(address_of(operation),1u64,u8(code.prolog),address_of(unwind[0]));
    let plan=function_sections(text,code.function_end,1,address_of(record[0]));
    host.publish(output,WrapperOutput(name,code.length,data_bytes,has_data,
        BindingBytes(address_of(unwind[0]),length),address_of(record[0]),plan));
    return plan.xdata+1u64;
}

usize create_frame(usize section,address output,WrapperHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) requires nonzero(host.publish) {
    let code=frame_create_code(host.reserve(output,32u64));
    array<u8,24> factories="__blink_module_factories";
    array<u8,20> count="__blink_module_count";
    array<u8,18> target="blink_create_frame";
    array<u8,12> name="blink_create";
    host.patch(output,code.factory_field,u16(4),FactoryName(BindingBytes(address_of(factories[0]),24u64),0,0,0u64));
    host.patch(output,code.count_field,u16(4),FactoryName(BindingBytes(address_of(count[0]),20u64),0,0,0u64));
    host.patch(output,code.target_field,u16(4),FactoryName(BindingBytes(address_of(target[0]),18u64),0,0,0u64));
    return publish_leaf(section,FactoryName(BindingBytes(address_of(name[0]),12u64),0,0,0u64),code.length,output,host);
}

usize allocation_wrappers(u32 count,usize first,address output,WrapperHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) requires nonzero(host.publish) {
    array<u8,10> type_base="_type_base";
    array<u8,14> target="blink_allocate";
    array<u8,10> name="_allocate_";
    let base=FactoryName(BindingBytes(address_of(type_base[0]),10u64),1,0,0u64);
    let runtime=FactoryName(BindingBytes(address_of(target[0]),14u64),0,0,0u64);
    usize section=first;
    for(index in 0..count){
        let code=resource_allocate_code(index,host.reserve(output,32u64));
        host.patch(output,code.base_field,u16(4),base);
        host.patch(output,code.target_field,u16(4),runtime);
        section=publish_leaf(section,FactoryName(BindingBytes(address_of(name[0]),10u64),1,1,usize(index)),
            code.length,output,host);
    }
    return section;
}

usize task_wrapper(usize section,address output,WrapperHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) requires nonzero(host.publish) {
    let code=task_start_code(host.reserve(output,32u64));
    array<u8,10> type_base="_type_base";
    array<u8,16> target="blink_task_start";
    array<u8,11> name="_task_start";
    host.patch(output,code.base_field,u16(4),FactoryName(BindingBytes(address_of(type_base[0]),10u64),1,0,0u64));
    host.patch(output,code.target_field,u16(4),FactoryName(BindingBytes(address_of(target[0]),16u64),0,0,0u64));
    return publish_leaf(section,FactoryName(BindingBytes(address_of(name[0]),11u64),1,0,0u64),code.length,output,host);
}

void export_literal<const N:u32>(address output,WrapperHost host,array<u8,N> name) on cpu
    requires nonzero(host.export_name) {
    host.export_name(output,BindingBytes(address_of(name[0]),usize(N)));
}

void export_wrappers(WrapperInput input,address output,WrapperHost host) on cpu
    requires nonzero(host.export_name) requires nonzero(host.export_definition) {
    if(input.root!=0){
        export_literal(output,host,"blink_destroy");
        export_literal(output,host,"blink_release");
        export_literal(output,host,"blink_upload");
        export_literal(output,host,"blink_download");
        export_literal(output,host,"blink_address");
        export_literal(output,host,"blink_storage_address");
        export_literal(output,host,"blink_allocate");
        export_literal(output,host,"blink_resize");
        export_literal(output,host,"blink_run");
        export_literal(output,host,"blink_complete_field");
        export_literal(output,host,"blink_error_message");
        export_literal(output,host,"blink_error_destroy");
        export_literal(output,host,"blink_error_join");
        export_literal(output,host,"blink_error_consume");
        export_literal(output,host,"blink_error_consumed");
        export_literal(output,host,"blink_task_start");
        export_literal(output,host,"blink_task_submit");
        export_literal(output,host,"blink_task_wait");
        export_literal(output,host,"blink_application_failed");
    }
    let allocate=input.root==0 ? 0u64 : 1u64;
    let task=allocate+usize(input.types);
    let run=task+(input.tasks==0 ? 0u64 : 1u64);
    usize index=allocate;
    while(index<task){
        host.export_definition(output,index);
        index+=1u64;
    }
    index=run;
    let end=run+input.programs+input.completions;
    while(index<end){
        host.export_definition(output,index);
        index+=1u64;
    }
    if(input.root!=0){
        host.export_definition(output,0u64);
        export_literal(output,host,"blink_application_error");
    }
    if(input.tasks!=0){host.export_definition(output,task);}
}

extern "C" WrapperStatus generate_wrappers(WrapperInput input,address output,WrapperHost host) on cpu
    requires nonzero(host.ir.inspect)
    requires nonzero(host.completion.field) requires nonzero(host.completion.limit)
    requires nonzero(host.completion.interval) requires nonzero(host.completion.reserve)
    requires nonzero(host.completion.relocate)
    requires nonzero(host.program_at) requires nonzero(host.fields)
    requires nonzero(host.reserve) requires nonzero(host.patch) requires nonzero(host.publish) 
    requires nonzero(host.export_name) requires nonzero(host.export_definition) {
    usize section=0u64;
    if(input.root!=0){section=create_frame(section,output,host);}
    section=allocation_wrappers(input.types,section,output,host);
    if(input.tasks!=0){section=task_wrapper(section,output,host);}

    array<u8,13> program_base="_program_base";
    array<u8,9> run_target="blink_run";
    array<u8,5> run_name="_run_";
    let base=FactoryName(BindingBytes(address_of(program_base[0]),13u64),1,0,0u64);
    let run=FactoryName(BindingBytes(address_of(run_target[0]),9u64),0,0,0u64);
    usize program_index=0u64;
    while(program_index<input.programs){
        let call=host.program_at(output,program_index);
        let image=emit_program_call(call,ProgramCallHost(host.ir,output,host.reserve));
        if(image.status==ResourceCallStatus::NumberRange){return WrapperStatus::NumberRange;}
        if(image.status==ResourceCallStatus::StackRange){return WrapperStatus::ProgramStack;}
        host.patch(output,image.base_field,u16(4),base);
        host.patch(output,image.call_field,u16(4),run);
        section=publish_call(section,FactoryName(BindingBytes(address_of(run_name[0]),5u64),1,1,program_index),
            image.code,image.frame,0,0u64,output,host);
        program_index+=1u64;
    }

    array<u8,20> complete_target="blink_complete_field";
    array<u8,10> complete_name="_complete_";
    let target=BindingBytes(address_of(complete_target[0]),20u64);
    usize completion=0u64;
    while(completion<input.completions){
        let fields=host.fields(output,completion,section,u16(4),target);
        if(fields.count>4294967295u64){return WrapperStatus::NumberRange;}
        let image=emit_completion(fields.data,u32(fields.count),host.completion);
        if(image.status==ResourceCallStatus::NumberRange){return WrapperStatus::NumberRange;}
        if(image.status==ResourceCallStatus::StackRange){return WrapperStatus::CompletionStack;}
        section=publish_call(section,FactoryName(BindingBytes(address_of(complete_name[0]),10u64),1,1,completion),
            image.code,image.frame,1,image.interval_bytes,output,host);
        completion+=1u64;
    }
    export_wrappers(input,output,host);
    return WrapperStatus::Complete;
}
