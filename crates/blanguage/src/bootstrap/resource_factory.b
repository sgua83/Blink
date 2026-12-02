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

extern "C" WrapperStatus generate_wrappers(WrapperInput input,address output,WrapperHost host) on cpu
    requires nonzero(host.ir.inspect)
    requires nonzero(host.completion.field) requires nonzero(host.completion.limit)
    requires nonzero(host.completion.interval) requires nonzero(host.completion.reserve)
    requires nonzero(host.completion.relocate)
    requires nonzero(host.program_at) requires nonzero(host.fields)
    requires nonzero(host.reserve) requires nonzero(host.patch) requires nonzero(host.publish) {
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
    return WrapperStatus::Complete;
}
