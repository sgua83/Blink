module codec.resource_plan;

struct PlanReductionFields { usize source; u32 source_word; usize target; u32 target_word; };
struct PlanCompactionFields { usize source; usize flags; u32 flag_word; usize target; usize count; u32 count_word; };

extern "C" void resource_write_program_layout(address output,ResourceProgramLayoutFields fields,ResourceProgramLayoutWriter host) on cpu requires nonzero(host.write_regions) requires nonzero(host.name) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.accelerations) requires nonzero(host.textures) requires nonzero(host.uniforms) requires nonzero(host.uniform_bytes) requires nonzero(host.prefix_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.element_requirements) requires nonzero(host.element_guarantees) requires nonzero(host.length_requirements) requires nonzero(host.requirements) {
 host.write_regions(fields.write_regions,output);
 host.name(fields.name,output);
 host.target(fields.target,output);
 host.buffers(fields.buffers,output);
 host.accelerations(fields.accelerations,output);
 host.textures(fields.textures,output);
 host.uniforms(fields.uniforms,output);
 host.uniform_bytes(fields.uniform_bytes,output);
 host.prefix_requirements(fields.prefix_requirements,output);
 host.prefix_guarantees(fields.prefix_guarantees,output);
 host.element_requirements(fields.element_requirements,output);
 host.element_guarantees(fields.element_guarantees,output);
 host.length_requirements(fields.length_requirements,output);
 host.requirements(fields.requirements,output);
}

extern "C" ReadStatus resource_read_program_layout(address context,ResourceProgramLayoutFields fields,ResourceProgramLayoutReader host) on cpu requires nonzero(host.write_regions) requires nonzero(host.name) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.accelerations) requires nonzero(host.textures) requires nonzero(host.uniforms) requires nonzero(host.uniform_bytes) requires nonzero(host.prefix_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.element_requirements) requires nonzero(host.element_guarantees) requires nonzero(host.length_requirements) requires nonzero(host.requirements) {
 ReadStatus status_0=host.write_regions(context,fields.write_regions);if(status_0!=ReadStatus::Success){return status_0;}
 ReadStatus status_1=host.name(context,fields.name);if(status_1!=ReadStatus::Success){return status_1;}
 ReadStatus status_2=host.target(context,fields.target);if(status_2!=ReadStatus::Success){return status_2;}
 ReadStatus status_3=host.buffers(context,fields.buffers);if(status_3!=ReadStatus::Success){return status_3;}
 ReadStatus status_4=host.accelerations(context,fields.accelerations);if(status_4!=ReadStatus::Success){return status_4;}
 ReadStatus status_5=host.textures(context,fields.textures);if(status_5!=ReadStatus::Success){return status_5;}
 ReadStatus status_6=host.uniforms(context,fields.uniforms);if(status_6!=ReadStatus::Success){return status_6;}
 ReadStatus status_7=host.uniform_bytes(context,fields.uniform_bytes);if(status_7!=ReadStatus::Success){return status_7;}
 ReadStatus status_8=host.prefix_requirements(context,fields.prefix_requirements);if(status_8!=ReadStatus::Success){return status_8;}
 ReadStatus status_9=host.prefix_guarantees(context,fields.prefix_guarantees);if(status_9!=ReadStatus::Success){return status_9;}
 ReadStatus status_10=host.element_requirements(context,fields.element_requirements);if(status_10!=ReadStatus::Success){return status_10;}
 ReadStatus status_11=host.element_guarantees(context,fields.element_guarantees);if(status_11!=ReadStatus::Success){return status_11;}
 ReadStatus status_12=host.length_requirements(context,fields.length_requirements);if(status_12!=ReadStatus::Success){return status_12;}
 ReadStatus status_13=host.requirements(context,fields.requirements);if(status_13!=ReadStatus::Success){return status_13;}
 return ReadStatus::Success;
}

extern "C" void resource_write_selection(read PlanCountField value,address output,cfn<void,address,address,u64> append) on cpu
 requires nonzero(append) {
 wide(value.binding,output,append);
 word(value.word,output,append);
}

extern "C" ReadStatus resource_read_selection(Bytes input,inout u64 position,inout PlanCountField output) on cpu {
 ReadValue binding=fixed_value(input,position,8);
 if(binding.status!=ReadStatus::Success){return binding.status;}
 ReadValue word_val=fixed_value(input,position,4);
 if(word_val.status!=ReadStatus::Success){return word_val.status;}
 output=PlanCountField(binding.value,u32(word_val.value));
 return ReadStatus::Success;
}

extern "C" void resource_write_execution_stage(address output,ResourceExecutionStageFields fields,ResourceExecutionStageWriter host) on cpu requires nonzero(host.domain) requires nonzero(host.prefix) requires nonzero(host.selection) requires nonzero(host.operation) requires nonzero(host.reads) requires nonzero(host.writes) requires nonzero(host.write_regions) requires nonzero(host.prefix_guarantees) requires nonzero(host.element_guarantees) requires nonzero(host.inputs) requires nonzero(host.tile_scope) requires nonzero(host.width) requires nonzero(host.shared_bytes) {
 host.domain(fields.domain,output);
 host.prefix(fields.prefix,output);
 host.selection(fields.selection,output);
 host.operation(fields.operation,output);
 host.reads(fields.reads,output);
 host.writes(fields.writes,output);
 host.write_regions(fields.write_regions,output);
 host.prefix_guarantees(fields.prefix_guarantees,output);
 host.element_guarantees(fields.element_guarantees,output);
 host.inputs(fields.inputs,output);
 host.tile_scope(fields.tile_scope,output);
 host.width(fields.width,output);
 host.shared_bytes(fields.shared_bytes,output);
}

extern "C" ReadStatus resource_read_execution_stage(address context,ResourceExecutionStageFields fields,ResourceExecutionStageReader host) on cpu requires nonzero(host.domain) requires nonzero(host.prefix) requires nonzero(host.selection) requires nonzero(host.operation) requires nonzero(host.reads) requires nonzero(host.writes) requires nonzero(host.write_regions) requires nonzero(host.prefix_guarantees) requires nonzero(host.element_guarantees) requires nonzero(host.inputs) requires nonzero(host.tile_scope) requires nonzero(host.width) requires nonzero(host.shared_bytes) {
 ReadStatus status_0=host.domain(context,fields.domain);if(status_0!=ReadStatus::Success){return status_0;}
 ReadStatus status_1=host.prefix(context,fields.prefix);if(status_1!=ReadStatus::Success){return status_1;}
 ReadStatus status_2=host.selection(context,fields.selection);if(status_2!=ReadStatus::Success){return status_2;}
 ReadStatus status_3=host.operation(context,fields.operation);if(status_3!=ReadStatus::Success){return status_3;}
 ReadStatus status_4=host.reads(context,fields.reads);if(status_4!=ReadStatus::Success){return status_4;}
 ReadStatus status_5=host.writes(context,fields.writes);if(status_5!=ReadStatus::Success){return status_5;}
 ReadStatus status_6=host.write_regions(context,fields.write_regions);if(status_6!=ReadStatus::Success){return status_6;}
 ReadStatus status_7=host.prefix_guarantees(context,fields.prefix_guarantees);if(status_7!=ReadStatus::Success){return status_7;}
 ReadStatus status_8=host.element_guarantees(context,fields.element_guarantees);if(status_8!=ReadStatus::Success){return status_8;}
 ReadStatus status_9=host.inputs(context,fields.inputs);if(status_9!=ReadStatus::Success){return status_9;}
 ReadStatus status_10=host.tile_scope(context,fields.tile_scope);if(status_10!=ReadStatus::Success){return status_10;}
 ReadStatus status_11=host.width(context,fields.width);if(status_11!=ReadStatus::Success){return status_11;}
 ReadStatus status_12=host.shared_bytes(context,fields.shared_bytes);if(status_12!=ReadStatus::Success){return status_12;}
 return ReadStatus::Success;
}

extern "C" void resource_write_execution_plan(address output,ResourceExecutionPlanFields fields,ResourceExecutionPlanWriter host) on cpu requires nonzero(host.interface) requires nonzero(host.stages) requires nonzero(host.indirect_buffer) requires nonzero(host.auxiliary_buffers) requires nonzero(host.native_frame) {
 host.interface(fields.interface,output);
 host.stages(fields.stages,output);
 host.indirect_buffer(fields.indirect_buffer,output);
 host.auxiliary_buffers(fields.auxiliary_buffers,output);
 host.native_frame(fields.native_frame,output);
}

extern "C" ReadStatus resource_read_execution_plan(address context,ResourceExecutionPlanFields fields,ResourceExecutionPlanReader host) on cpu requires nonzero(host.interface) requires nonzero(host.stages) requires nonzero(host.indirect_buffer) requires nonzero(host.auxiliary_buffers) requires nonzero(host.native_frame) {
 ReadStatus status_0=host.interface(context,fields.interface);if(status_0!=ReadStatus::Success){return status_0;}
 ReadStatus status_1=host.stages(context,fields.stages);if(status_1!=ReadStatus::Success){return status_1;}
 ReadStatus status_2=host.indirect_buffer(context,fields.indirect_buffer);if(status_2!=ReadStatus::Success){return status_2;}
 ReadStatus status_3=host.auxiliary_buffers(context,fields.auxiliary_buffers);if(status_3!=ReadStatus::Success){return status_3;}
 ReadStatus status_4=host.native_frame(context,fields.native_frame);if(status_4!=ReadStatus::Success){return status_4;}
 return ReadStatus::Success;
}

address plan_slot(address value,usize offset) on cpu {
    return unsafe_address(address_bits(value)+offset);
}

extern "C" void resource_write_plan_tag(address output,u32 tag,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    word(tag,output,append);
}

ReadStatus read_plan_tag(Bytes input,inout u64 position,address output,u64 maximum,ReadStatus unknown) on cpu {
    ReadValue tag=fixed_value(input,position,4);
    if(tag.status!=ReadStatus::Success){return tag.status;}
    if(tag.value>maximum){return unknown;}
    unsafe_position<u32>(output)=u32(tag.value);
    return ReadStatus::Success;
}

extern "C" ReadStatus resource_read_sort_order(Bytes input,inout u64 position,address output) on cpu {
    return read_plan_tag(input,position,output,1u64,ReadStatus::ResourceSortOrder);
}

void write_reduction_fields(address payload,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    PlanReductionFields fields=unsafe_position<PlanReductionFields>(payload);
    wide(fields.source,output,append);
    word(fields.source_word,output,append);
    wide(fields.target,output,append);
    word(fields.target_word,output,append);
}

ReadStatus read_reduction_fields(Bytes input,inout u64 position,address payload) on cpu {
    ReadValue source=fixed_value(input,position,8);
    if(source.status!=ReadStatus::Success){return source.status;}
    ReadValue source_word=fixed_value(input,position,4);
    if(source_word.status!=ReadStatus::Success){return source_word.status;}
    ReadValue target=fixed_value(input,position,8);
    if(target.status!=ReadStatus::Success){return target.status;}
    ReadValue target_word=fixed_value(input,position,4);
    if(target_word.status!=ReadStatus::Success){return target_word.status;}
    unsafe_position<PlanReductionFields>(payload)=PlanReductionFields(
        source.value,u32(source_word.value),target.value,u32(target_word.value));
    return ReadStatus::Success;
}

void write_segmented_tail(address payload,usize head_offset,usize count_offset,address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    word(unsafe_position<u32>(plan_slot(payload,head_offset)),output,append);
    PlanCountField count=unsafe_position<PlanCountField>(plan_slot(payload,count_offset));
    wide(count.binding,output,append);
    word(count.word,output,append);
}

ReadStatus read_segmented_tail(Bytes input,inout u64 position,address payload,usize head_offset,usize count_offset) on cpu {
    ReadValue head=fixed_value(input,position,4);
    if(head.status!=ReadStatus::Success){return head.status;}
    PlanCountField count=PlanCountField(0u64,0);
    ReadStatus status=resource_read_selection(input,position,count);
    if(status!=ReadStatus::Success){return status;}
    unsafe_position<u32>(plan_slot(payload,head_offset))=u32(head.value);
    unsafe_position<PlanCountField>(plan_slot(payload,count_offset))=count;
    return ReadStatus::Success;
}

extern "C" void resource_write_operation(address source,read PlanOperationOffsets offsets,address output,
    ResourceOperationWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(append)
    requires nonzero(host.ty) requires nonzero(host.sort_keys) requires nonzero(host.optional_word) {
    ExecutionOperationTag tag=unsafe_position<ExecutionOperationTag>(source);
    word(u32(tag),output,append);
    address payload=plan_slot(source,offsets.payload);
    if(tag==ExecutionOperationTag::Reduce){
        write_reduction_fields(payload,output,append);
        host.ty(plan_slot(payload,offsets.reduce_ty),output);
        word(unsafe_position<u32>(plan_slot(payload,offsets.reduce_op)),output,append);
    }else if(tag==ExecutionOperationTag::CustomReduce){
        write_reduction_fields(payload,output,append);
        host.ty(plan_slot(payload,offsets.layout_ty),output);
    }else if(tag==ExecutionOperationTag::CustomScan){
        write_reduction_fields(payload,output,append);
        host.ty(plan_slot(payload,offsets.layout_ty),output);
        host.optional_word(plan_slot(payload,offsets.custom_scan_head),output);
    }else if(tag==ExecutionOperationTag::CustomSegmentedReduce){
        write_reduction_fields(payload,output,append);
        host.ty(plan_slot(payload,offsets.layout_ty),output);
        write_segmented_tail(payload,offsets.custom_segmented_head,offsets.custom_segmented_count,output,append);
    }else if(tag==ExecutionOperationTag::SegmentedReduce){
        write_reduction_fields(payload,output,append);
        host.ty(plan_slot(payload,offsets.reduce_ty),output);
        word(unsafe_position<u32>(plan_slot(payload,offsets.reduce_op)),output,append);
        write_segmented_tail(payload,offsets.segmented_head,offsets.segmented_count,output,append);
    }else if(tag==ExecutionOperationTag::ScanExclusive){
        write_reduction_fields(payload,output,append);
        host.ty(plan_slot(payload,offsets.scan_ty),output);
        word(unsafe_position<u32>(plan_slot(payload,offsets.scan_op)),output,append);
        host.optional_word(plan_slot(payload,offsets.scan_head),output);
    }else if(tag==ExecutionOperationTag::Compact){
        PlanCompactionFields compaction=unsafe_position<PlanCompactionFields>(payload);
        wide(compaction.source,output,append);
        wide(compaction.flags,output,append);
        word(compaction.flag_word,output,append);
        wide(compaction.target,output,append);
        wide(compaction.count,output,append);
        word(compaction.count_word,output,append);
    }else if(tag==ExecutionOperationTag::StableSort){
        wide(unsafe_position<usize>(payload),output,append);
        host.sort_keys(plan_slot(payload,offsets.sort_keys),output);
        wide(unsafe_position<usize>(plan_slot(payload,offsets.sort_target)),output,append);
    }
}

ReadStatus read_compaction_fields(Bytes input,inout u64 position,address payload) on cpu {
    ReadValue source=fixed_value(input,position,8);
    if(source.status!=ReadStatus::Success){return source.status;}
    ReadValue flags=fixed_value(input,position,8);
    if(flags.status!=ReadStatus::Success){return flags.status;}
    ReadValue flag_word=fixed_value(input,position,4);
    if(flag_word.status!=ReadStatus::Success){return flag_word.status;}
    ReadValue target=fixed_value(input,position,8);
    if(target.status!=ReadStatus::Success){return target.status;}
    ReadValue count=fixed_value(input,position,8);
    if(count.status!=ReadStatus::Success){return count.status;}
    ReadValue count_word=fixed_value(input,position,4);
    if(count_word.status!=ReadStatus::Success){return count_word.status;}
    unsafe_position<PlanCompactionFields>(payload)=PlanCompactionFields(
        source.value,flags.value,u32(flag_word.value),target.value,count.value,u32(count_word.value));
    return ReadStatus::Success;
}

extern "C" ReadStatus resource_read_operation(Bytes input,inout u64 position,address context,address output,
    read PlanOperationOffsets offsets,ResourceOperationReader host) on cpu
    requires nonzero(host.ty) requires nonzero(host.sort_keys) requires nonzero(host.optional_word)
    requires nonzero(host.drop_ty) requires nonzero(host.drop_sort_keys) {
    ReadValue raw=fixed_value(input,position,4);
    if(raw.status!=ReadStatus::Success){return raw.status;}
    if(raw.value>u64(u32(ExecutionOperationTag::StableSort))){return ReadStatus::ResourceOperation;}
    ExecutionOperationTag tag=ExecutionOperationTag(u32(raw.value));
    address payload=plan_slot(output,offsets.payload);
    ReadStatus status=ReadStatus::Success;
    if(tag==ExecutionOperationTag::Reduce){
        status=read_reduction_fields(input,position,payload);
        if(status==ReadStatus::Success){
            address ty_slot=plan_slot(payload,offsets.reduce_ty);
            status=host.ty(context,ty_slot);
            if(status==ReadStatus::Success){
                status=read_plan_tag(input,position,plan_slot(payload,offsets.reduce_op),5u64,ReadStatus::ResourceCollectiveOperator);
                if(status!=ReadStatus::Success){host.drop_ty(ty_slot);}
            }
        }
    }else if(tag==ExecutionOperationTag::CustomReduce){
        status=read_reduction_fields(input,position,payload);
        if(status==ReadStatus::Success){status=host.ty(context,plan_slot(payload,offsets.layout_ty));}
    }else if(tag==ExecutionOperationTag::CustomScan){
        status=read_reduction_fields(input,position,payload);
        if(status==ReadStatus::Success){
            address ty_slot=plan_slot(payload,offsets.layout_ty);
            status=host.ty(context,ty_slot);
            if(status==ReadStatus::Success){
                status=host.optional_word(context,plan_slot(payload,offsets.custom_scan_head));
                if(status!=ReadStatus::Success){host.drop_ty(ty_slot);}
            }
        }
    }else if(tag==ExecutionOperationTag::CustomSegmentedReduce){
        status=read_reduction_fields(input,position,payload);
        if(status==ReadStatus::Success){
            address ty_slot=plan_slot(payload,offsets.layout_ty);
            status=host.ty(context,ty_slot);
            if(status==ReadStatus::Success){
                status=read_segmented_tail(input,position,payload,offsets.custom_segmented_head,offsets.custom_segmented_count);
                if(status!=ReadStatus::Success){host.drop_ty(ty_slot);}
            }
        }
    }else if(tag==ExecutionOperationTag::SegmentedReduce){
        status=read_reduction_fields(input,position,payload);
        if(status==ReadStatus::Success){
            address ty_slot=plan_slot(payload,offsets.reduce_ty);
            status=host.ty(context,ty_slot);
            if(status==ReadStatus::Success){
                status=read_plan_tag(input,position,plan_slot(payload,offsets.reduce_op),5u64,ReadStatus::ResourceCollectiveOperator);
                if(status==ReadStatus::Success){
                    status=read_segmented_tail(input,position,payload,offsets.segmented_head,offsets.segmented_count);
                }
                if(status!=ReadStatus::Success){host.drop_ty(ty_slot);}
            }
        }
    }else if(tag==ExecutionOperationTag::ScanExclusive){
        status=read_reduction_fields(input,position,payload);
        if(status==ReadStatus::Success){
            address ty_slot=plan_slot(payload,offsets.scan_ty);
            status=host.ty(context,ty_slot);
            if(status==ReadStatus::Success){
                status=read_plan_tag(input,position,plan_slot(payload,offsets.scan_op),5u64,ReadStatus::ResourceCollectiveOperator);
                if(status==ReadStatus::Success){
                    status=host.optional_word(context,plan_slot(payload,offsets.scan_head));
                }
                if(status!=ReadStatus::Success){host.drop_ty(ty_slot);}
            }
        }
    }else if(tag==ExecutionOperationTag::Compact){
        status=read_compaction_fields(input,position,payload);
    }else if(tag==ExecutionOperationTag::StableSort){
        ReadValue source_id=fixed_value(input,position,8);
        status=source_id.status;
        if(status==ReadStatus::Success){
            unsafe_position<usize>(payload)=source_id.value;
            address keys_slot=plan_slot(payload,offsets.sort_keys);
            status=host.sort_keys(context,keys_slot);
            if(status==ReadStatus::Success){
                ReadValue target_id=fixed_value(input,position,8);
                status=target_id.status;
                if(status==ReadStatus::Success){unsafe_position<usize>(plan_slot(payload,offsets.sort_target))=target_id.value;}
                else{host.drop_sort_keys(keys_slot);}
            }
        }
    }
    if(status==ReadStatus::Success){unsafe_position<ExecutionOperationTag>(output)=tag;}
    return status;
}

extern "C" void project_execution_operation(address output,address source,read PlanSourceOffsets source_offsets,
    read PlanOperationOffsets target_offsets,ExecutionOperationCopies host) on cpu
    requires nonzero(host.ty) requires nonzero(host.sort_keys) requires nonzero(host.optional_word) {
    ExecutionOperationTag tag=unsafe_position<ExecutionOperationTag>(source);
    address input=plan_slot(source,source_offsets.payload);
    address result=plan_slot(output,target_offsets.payload);
    unsafe_position<ExecutionOperationTag>(output)=tag;
    if(tag==ExecutionOperationTag::Reduce){
        unsafe_position<PlanReductionFields>(result)=unsafe_position<PlanReductionFields>(input);
        host.ty(plan_slot(input,target_offsets.reduce_ty),plan_slot(result,target_offsets.reduce_ty));
        unsafe_position<u32>(plan_slot(result,target_offsets.reduce_op))=
            unsafe_position<u32>(plan_slot(input,target_offsets.reduce_op));
    }else if(tag==ExecutionOperationTag::CustomReduce){
        unsafe_position<PlanReductionFields>(result)=unsafe_position<PlanReductionFields>(input);
        host.ty(plan_slot(input,source_offsets.custom_ty),plan_slot(result,target_offsets.layout_ty));
    }else if(tag==ExecutionOperationTag::CustomScan){
        unsafe_position<PlanReductionFields>(result)=unsafe_position<PlanReductionFields>(input);
        host.ty(plan_slot(input,source_offsets.custom_ty),plan_slot(result,target_offsets.layout_ty));
        host.optional_word(plan_slot(input,source_offsets.custom_scan_head),plan_slot(result,target_offsets.custom_scan_head));
    }else if(tag==ExecutionOperationTag::CustomSegmentedReduce){
        unsafe_position<PlanReductionFields>(result)=unsafe_position<PlanReductionFields>(input);
        host.ty(plan_slot(input,source_offsets.custom_ty),plan_slot(result,target_offsets.layout_ty));
        unsafe_position<u32>(plan_slot(result,target_offsets.custom_segmented_head))=
            unsafe_position<u32>(plan_slot(input,source_offsets.custom_segmented_head));
        unsafe_position<PlanCountField>(plan_slot(result,target_offsets.custom_segmented_count))=
            unsafe_position<PlanCountField>(plan_slot(input,source_offsets.custom_segmented_count));
    }else if(tag==ExecutionOperationTag::SegmentedReduce){
        unsafe_position<PlanReductionFields>(result)=unsafe_position<PlanReductionFields>(input);
        host.ty(plan_slot(input,target_offsets.reduce_ty),plan_slot(result,target_offsets.reduce_ty));
        unsafe_position<u32>(plan_slot(result,target_offsets.reduce_op))=
            unsafe_position<u32>(plan_slot(input,target_offsets.reduce_op));
        unsafe_position<u32>(plan_slot(result,target_offsets.segmented_head))=
            unsafe_position<u32>(plan_slot(input,target_offsets.segmented_head));
        unsafe_position<PlanCountField>(plan_slot(result,target_offsets.segmented_count))=
            unsafe_position<PlanCountField>(plan_slot(input,target_offsets.segmented_count));
    }else if(tag==ExecutionOperationTag::ScanExclusive){
        unsafe_position<PlanReductionFields>(result)=unsafe_position<PlanReductionFields>(input);
        host.ty(plan_slot(input,target_offsets.scan_ty),plan_slot(result,target_offsets.scan_ty));
        unsafe_position<u32>(plan_slot(result,target_offsets.scan_op))=
            unsafe_position<u32>(plan_slot(input,target_offsets.scan_op));
        host.optional_word(plan_slot(input,target_offsets.scan_head),plan_slot(result,target_offsets.scan_head));
    }else if(tag==ExecutionOperationTag::Compact){
        unsafe_position<PlanCompactionFields>(result)=unsafe_position<PlanCompactionFields>(input);
    }else if(tag==ExecutionOperationTag::StableSort){
        unsafe_position<usize>(result)=unsafe_position<usize>(input);
        host.sort_keys(plan_slot(input,target_offsets.sort_keys),plan_slot(result,target_offsets.sort_keys));
        unsafe_position<usize>(plan_slot(result,target_offsets.sort_target))=
            unsafe_position<usize>(plan_slot(input,target_offsets.sort_target));
    }
}

extern "C" usize collective_summary_words(u32 value_bytes,u32 extra) on cpu {
    return (u64(value_bytes)+3u64)/4u64+u64(extra);
}
extern "C" u32 custom_scan_root(u32 count,u32 known) on cpu {
    return u32(known==0||count>64);
}
