module codec.resource_image;

struct CpuResultField { u32 tag; usize words; };
struct CpuDatasetPair { usize source; usize target; };

address cpu_stage_member(address base,usize offset) on cpu {
    return unsafe_address(address_bits(base)+offset);
}

extern "C" void resource_write_external_name(address output,ResourceExternalNameFields fields,ResourceExternalNameWriter host) on cpu requires nonzero(host.library) requires nonzero(host.symbol) {
 host.library(fields.library,output);
 host.symbol(fields.symbol,output);
}

extern "C" ReadStatus resource_read_external_name(address context,ResourceExternalNameFields fields,ResourceExternalNameReader host) on cpu requires nonzero(host.library) requires nonzero(host.symbol) {
 ReadStatus s0=host.library(context,fields.library);if(s0!=ReadStatus::Success){return s0;}
 ReadStatus s1=host.symbol(context,fields.symbol);if(s1!=ReadStatus::Success){return s1;}
 return ReadStatus::Success;
}

extern "C" void resource_write_sort_code(address output,ResourceSortCodeFields fields,ResourceSortCodeWriter host) on cpu requires nonzero(host.source) requires nonzero(host.target) requires nonzero(host.initialize) requires nonzero(host.histogram) requires nonzero(host.scatter) requires nonzero(host.gather) {
 host.source(fields.source,output);
 host.target(fields.target,output);
 host.initialize(fields.initialize,output);
 host.histogram(fields.histogram,output);
 host.scatter(fields.scatter,output);
 host.gather(fields.gather,output);
}

extern "C" ReadStatus resource_read_sort_code(address context,ResourceSortCodeFields fields,ResourceSortCodeReader host) on cpu requires nonzero(host.source) requires nonzero(host.target) requires nonzero(host.initialize) requires nonzero(host.histogram) requires nonzero(host.scatter) requires nonzero(host.gather) {
 ReadStatus s0=host.source(context,fields.source);if(s0!=ReadStatus::Success){return s0;}
 ReadStatus s1=host.target(context,fields.target);if(s1!=ReadStatus::Success){return s1;}
 ReadStatus s2=host.initialize(context,fields.initialize);if(s2!=ReadStatus::Success){return s2;}
 ReadStatus s3=host.histogram(context,fields.histogram);if(s3!=ReadStatus::Success){return s3;}
 ReadStatus s4=host.scatter(context,fields.scatter);if(s4!=ReadStatus::Success){return s4;}
 ReadStatus s5=host.gather(context,fields.gather);if(s5!=ReadStatus::Success){return s5;}
 return ReadStatus::Success;
}

extern "C" void resource_write_shader_code(address output,ResourceShaderCodeFields fields,ResourceShaderCodeWriter host) on cpu requires nonzero(host.words) requires nonzero(host.ranks) {
 host.words(fields.words,output);
 host.ranks(fields.ranks,output);
}

extern "C" ReadStatus resource_read_shader_code(address context,ResourceShaderCodeFields fields,ResourceShaderCodeReader host) on cpu requires nonzero(host.words) requires nonzero(host.ranks) {
 ReadStatus s0=host.words(context,fields.words);if(s0!=ReadStatus::Success){return s0;}
 ReadStatus s1=host.ranks(context,fields.ranks);if(s1!=ReadStatus::Success){return s1;}
 return ReadStatus::Success;
}

extern "C" void resource_write_gpu_stage_code(address output,ResourceGpuStageCodeFields fields,ResourceGpuStageCodeWriter host) on cpu requires nonzero(host.main) requires nonzero(host.tail) requires nonzero(host.scan_add) requires nonzero(host.finish) requires nonzero(host.dispatch) requires nonzero(host.selector) requires nonzero(host.additional) {
 host.main(fields.main,output);
 host.tail(fields.tail,output);
 host.scan_add(fields.scan_add,output);
 host.finish(fields.finish,output);
 host.dispatch(fields.dispatch,output);
 host.selector(fields.selector,output);
 host.additional(fields.additional,output);
}

extern "C" ReadStatus resource_read_gpu_stage_code(address context,ResourceGpuStageCodeFields fields,ResourceGpuStageCodeReader host) on cpu requires nonzero(host.main) requires nonzero(host.tail) requires nonzero(host.scan_add) requires nonzero(host.finish) requires nonzero(host.dispatch) requires nonzero(host.selector) requires nonzero(host.additional) {
 ReadStatus s0=host.main(context,fields.main);if(s0!=ReadStatus::Success){return s0;}
 ReadStatus s1=host.tail(context,fields.tail);if(s1!=ReadStatus::Success){return s1;}
 ReadStatus s2=host.scan_add(context,fields.scan_add);if(s2!=ReadStatus::Success){return s2;}
 ReadStatus s3=host.finish(context,fields.finish);if(s3!=ReadStatus::Success){return s3;}
 ReadStatus s4=host.dispatch(context,fields.dispatch);if(s4!=ReadStatus::Success){return s4;}
 ReadStatus s5=host.selector(context,fields.selector);if(s5!=ReadStatus::Success){return s5;}
 ReadStatus s6=host.additional(context,fields.additional);if(s6!=ReadStatus::Success){return s6;}
 return ReadStatus::Success;
}

extern "C" void resource_write_module(address output,ResourceModuleFields fields,ResourceModuleWriter host) on cpu requires nonzero(host.types) requires nonzero(host.images) {
 host.types(fields.types,output);
 host.images(fields.images,output);
}

extern "C" ReadStatus resource_read_module(address context,ResourceModuleFields fields,ResourceModuleReader host) on cpu requires nonzero(host.types) requires nonzero(host.images) {
 ReadStatus s0=host.types(context,fields.types);if(s0!=ReadStatus::Success){return s0;}
 ReadStatus s1=host.images(context,fields.images);if(s1!=ReadStatus::Success){return s1;}
 return ReadStatus::Success;
}

extern "C" void resource_write_tagged(
    u32 tag,
    address value,
    address output,
    cfn<void,address,address> payload,
    cfn<void,address,address,u64> append
) on cpu requires nonzero(payload) requires nonzero(append) {
    word(tag,output,append);
    payload(value,output);
}

extern "C" ReadStatus resource_read_image(
    Bytes input,
    inout u64 position,
    u32 linked,
    address context,
    address output,
    cfn<ReadStatus,address,address> cpu,
    cfn<ReadStatus,address,address> gpu
) on cpu requires nonzero(cpu) requires nonzero(gpu) {
    ReadValue tag=fixed_value(input,position,4);
    if(tag.status!=ReadStatus::Success){return tag.status;}
    u64 cpu_tag=linked!=0 ? 2u64 : 0u64;
    if(tag.value==cpu_tag){return cpu(context,output);}
    if(tag.value==1u64){return gpu(context,output);}
    return linked!=0 ? ReadStatus::ResourceLinkedImage : ReadStatus::ResourceImage;
}

extern "C" void resource_write_continuation_code(
    address value,
    address output,
    CpuStageLayout layout,
    cfn<void,address,address> write_code,
    cfn<void,address,address,u64> append
) on cpu requires nonzero(write_code) requires nonzero(append) {
    u32 tag=unsafe_position<u32>(value);
    word(tag,output,append);
    address payload=cpu_stage_member(value,layout.continuation_payload);
    write_code(payload,output);
    if(tag==4){
        write_code(cpu_stage_member(payload,layout.code_bytes),output);
        CpuDatasetPair pair=unsafe_position<CpuDatasetPair>(cpu_stage_member(payload,layout.scan_source));
        wide(pair.source,output,append);
        wide(pair.target,output,append);
    }
}

extern "C" ReadStatus resource_read_continuation_code(
    Bytes input,
    inout u64 position,
    address context,
    address output,
    CpuStageLayout layout,
    cfn<ReadStatus,address,address> read_code,
    cfn<void,address> release_code
) on cpu requires nonzero(read_code) requires nonzero(release_code) {
    ReadValue tag=fixed_value(input,position,4);
    if(tag.status!=ReadStatus::Success){return tag.status;}
    if(tag.value>4u64){return ReadStatus::ResourceContinuationCode;}
    address payload=cpu_stage_member(output,layout.continuation_payload);
    ReadStatus status=read_code(context,payload);
    if(status!=ReadStatus::Success){return status;}
    if(tag.value==4u64){
        address apply=cpu_stage_member(payload,layout.code_bytes);
        status=read_code(context,apply);
        if(status!=ReadStatus::Success){
            release_code(payload);
            return status;
        }
        ReadValue source=fixed_value(input,position,8);
        if(source.status!=ReadStatus::Success){
            release_code(apply);
            release_code(payload);
            return source.status;
        }
        ReadValue target=fixed_value(input,position,8);
        if(target.status!=ReadStatus::Success){
            release_code(apply);
            release_code(payload);
            return target.status;
        }
        unsafe_position<CpuDatasetPair>(cpu_stage_member(payload,layout.scan_source))=
            CpuDatasetPair(source.value,target.value);
    }
    unsafe_position<u32>(output)=u32(tag.value);
    return ReadStatus::Success;
}

extern "C" void resource_write_cpu_stage_code(
    address value,
    address output,
    CpuStageLayout layout,
    StageCodeWriter host,
    cfn<void,address,address,u64> append
) on cpu requires nonzero(host.main) requires nonzero(host.continuation) requires nonzero(host.sort) requires nonzero(append) {
    u32 tag=unsafe_position<u32>(value);
    address payload=cpu_stage_member(value,layout.payload);
    if(tag==0){
        word(0,output,append);
        host.main(payload,output);
        host.continuation(cpu_stage_member(payload,layout.element_continuation),output);
        address result=cpu_stage_member(payload,layout.element_result);
        u32 result_tag=unsafe_position<u32>(result);
        if(result_tag==0){
            word(0,output,append);
        } else {
            CpuResultField field=unsafe_position<CpuResultField>(result);
            word(1,output,append);
            wide(field.words,output,append);
        }
        return;
    }
    word(1,output,append);
    host.sort(payload,output);
}

extern "C" ReadStatus resource_read_cpu_stage_code(
    Bytes input,
    inout u64 position,
    address context,
    address output,
    CpuStageLayout layout,
    StageCodeReader host
) on cpu requires nonzero(host.main) requires nonzero(host.continuation) requires nonzero(host.sort)
    requires nonzero(host.release_main) requires nonzero(host.release_continuation) {
    ReadValue tag=fixed_value(input,position,4);
    if(tag.status!=ReadStatus::Success){return tag.status;}
    address payload=cpu_stage_member(output,layout.payload);
    if(tag.value==0u64){
        ReadStatus status=host.main(context,payload);
        if(status!=ReadStatus::Success){return status;}
        address continuation=cpu_stage_member(payload,layout.element_continuation);
        status=host.continuation(context,continuation);
        if(status!=ReadStatus::Success){
            host.release_main(payload);
            return status;
        }
        ReadValue result_tag=fixed_value(input,position,4);
        if(result_tag.status!=ReadStatus::Success){
            host.release_continuation(continuation);
            host.release_main(payload);
            return result_tag.status;
        }
        u64 words=0u64;
        if(result_tag.value==1u64){
            ReadValue value=fixed_value(input,position,8);
            if(value.status!=ReadStatus::Success){
                host.release_continuation(continuation);
                host.release_main(payload);
                return value.status;
            }
            words=value.value;
        } else if(result_tag.value!=0u64){
            host.release_continuation(continuation);
            host.release_main(payload);
            return ReadStatus::ResourceRangeResult;
        }
        unsafe_position<CpuResultField>(cpu_stage_member(payload,layout.element_result))=
            CpuResultField(u32(result_tag.value),words);
        unsafe_position<u32>(output)=0;
        return ReadStatus::Success;
    }
    if(tag.value==1u64){
        ReadStatus status=host.sort(context,payload);
        if(status!=ReadStatus::Success){return status;}
        unsafe_position<u32>(output)=1;
        return ReadStatus::Success;
    }
    return ReadStatus::ResourceCpuStageCode;
}

extern "C" void resource_write_native_image(address output,ResourceNativeImageFields fields,ResourceNativeImageWriter host) on cpu requires nonzero(host.plan) requires nonzero(host.stages) requires nonzero(host.functions) requires nonzero(host.resources) requires nonzero(host.module_code) {
 host.plan(fields.plan,output);
 host.stages(fields.stages,output);
 host.functions(fields.functions,output);
 host.resources(fields.resources,output);
 host.module_code(fields.module_code,output);
}

extern "C" ReadStatus resource_read_native_image(address context,ResourceNativeImageFields fields,ResourceNativeImageReader host) on cpu requires nonzero(host.plan) requires nonzero(host.stages) requires nonzero(host.functions) requires nonzero(host.resources) requires nonzero(host.module_code) {
 ReadStatus s0=host.plan(context,fields.plan);if(s0!=ReadStatus::Success){return s0;}
 ReadStatus s1=host.stages(context,fields.stages);if(s1!=ReadStatus::Success){return s1;}
 ReadStatus s2=host.functions(context,fields.functions);if(s2!=ReadStatus::Success){return s2;}
 ReadStatus s3=host.resources(context,fields.resources);if(s3!=ReadStatus::Success){return s3;}
 ReadStatus s4=host.module_code(context,fields.module_code);if(s4!=ReadStatus::Success){return s4;}
 return ReadStatus::Success;
}

extern "C" void resource_write_gpu_image(address output,ResourceGpuImageFields fields,ResourceGpuImageWriter host) on cpu
    requires nonzero(host.plan) requires nonzero(host.stages) requires nonzero(host.texture_slots) {
    host.plan(fields.plan, output);
    host.stages(fields.stages, output);
    usize index = 0u64;
    while (index < host.texture_stages) {
        host.texture_slots(fields.plan, index, output);
        index += 1u64;
    }
}

extern "C" ReadStatus resource_read_gpu_image(address context,ResourceGpuImageFields fields,ResourceGpuImageReader host) on cpu
    requires nonzero(host.plan) requires nonzero(host.stages)
    requires nonzero(host.texture_stages) requires nonzero(host.texture_slots) {
    ReadStatus status = host.plan(context, fields.plan);
    if (status != ReadStatus::Success) { return status; }
    status = host.stages(context, fields.stages);
    if (status != ReadStatus::Success) { return status; }
    usize count = host.texture_stages(fields.plan);
    usize index = 0u64;
    while (index < count) {
        status = host.texture_slots(context, fields.plan, index);
        if (status != ReadStatus::Success) { return status; }
        index += 1u64;
    }
    return ReadStatus::Success;
}

extern "C" void write_cpu_stage(CpuStageFields fields,CpuStageWrite out) on cpu
    requires nonzero(out.move_code) requires nonzero(out.move_initializers) requires nonzero(out.put_continuation) {
    CpuStageLayout layout=out.layout;
    address payload=cpu_stage_member(out.output,layout.payload);
    CpuCodeSlots code=fields.code.entries;
    if (fields.kind==CpuStageKind::Sort) {
        unsafe_position<u32>(out.output)=1;
        unsafe_position<CpuDatasetPair>(payload)=CpuDatasetPair(fields.source,fields.target);
        out.move_initializers(fields.code.initialize,cpu_stage_member(payload,layout.sort_initialize));
        address entries=cpu_stage_member(payload,layout.sort_entries);
        out.move_code(code.first,entries);
        out.move_code(code.second,cpu_stage_member(entries,layout.code_bytes));
        out.move_code(code.third,cpu_stage_member(entries,layout.code_bytes*2u64));
        return;
    }

    unsafe_position<u32>(out.output)=0;
    out.move_code(code.first,payload);
    unsafe_position<CpuResultField>(cpu_stage_member(payload,layout.element_result))=
        CpuResultField(fields.result,fields.words);
    address option_slot=cpu_stage_member(payload,layout.element_continuation);
    if (u32(fields.kind)<u32(CpuStageKind::ReductionTail)) {
        out.put_continuation(option_slot,address());
        return;
    }
    unsafe_position<u32>(out.continuation)=u32(fields.kind)-u32(CpuStageKind::ReductionTail);
    address continuation=cpu_stage_member(out.continuation,layout.continuation_payload);
    out.move_code(code.second,continuation);
    if (fields.kind==CpuStageKind::Scan) {
        out.move_code(code.third,cpu_stage_member(continuation,layout.code_bytes));
        unsafe_position<CpuDatasetPair>(cpu_stage_member(continuation,layout.scan_source))=
            CpuDatasetPair(fields.source,fields.target);
    }
    out.put_continuation(option_slot,out.continuation);
}

extern "C" CpuStageFields cpu_stage_code(address stage,CpuStageLayout layout,cfn<address,address> view_continuation) on cpu
    requires nonzero(view_continuation) {
    address payload=cpu_stage_member(stage,layout.payload);
    if (unsafe_position<u32>(stage)==1) {
        address first=cpu_stage_member(payload,layout.sort_entries);
        address second=cpu_stage_member(first,layout.code_bytes);
        address third=cpu_stage_member(second,layout.code_bytes);
        CpuDatasetPair pair=unsafe_position<CpuDatasetPair>(payload);
        return CpuStageFields(CpuStageKind::Sort,0,0u64,pair.source,pair.target,
            CpuCodeParts(CpuCodeSlots(first,second,third),cpu_stage_member(payload,layout.sort_initialize)));
    }

    address result_slot=cpu_stage_member(payload,layout.element_result);
    u32 result=unsafe_position<u32>(result_slot);
    usize words=result==0 ? 0u64 : unsafe_position<usize>(cpu_stage_member(result_slot,8u64));
    address continuation=view_continuation(cpu_stage_member(payload,layout.element_continuation));
    if (continuation==address()) {
        return CpuStageFields(CpuStageKind::Element,result,words,0u64,0u64,
            CpuCodeParts(CpuCodeSlots(payload,address(),address()),address()));
    }

    CpuStageKind kind=CpuStageKind(unsafe_position<u32>(continuation)+u32(CpuStageKind::ReductionTail));
    address second=cpu_stage_member(continuation,layout.continuation_payload);
    if (kind==CpuStageKind::Scan) {
        address third=cpu_stage_member(second,layout.code_bytes);
        CpuDatasetPair pair=unsafe_position<CpuDatasetPair>(cpu_stage_member(second,layout.scan_source));
        return CpuStageFields(kind,result,words,pair.source,pair.target,
            CpuCodeParts(CpuCodeSlots(payload,second,third),address()));
    }
    return CpuStageFields(kind,result,words,0u64,0u64,CpuCodeParts(CpuCodeSlots(payload,second,address()),address()));
}
