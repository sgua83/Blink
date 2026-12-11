module bootstrap.abi_observation;
import bootstrap.source_observation;
import bootstrap.operation_observation;

void ascii<const N:u32>(ArtifactSink sink,read array<u8,N> bytes) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(bytes[0]),u64(N));
}

void wire_word(ArtifactSink sink,u64 value) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(value),8u64);
}

void wire_tag(ArtifactSink sink,u32 value) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(value),4u64);
}

void wire_flag(ArtifactSink sink,bool has_value) on cpu requires nonzero(sink.append) {
    let value=u8(has_value ? 1 : 0);
    sink.append(sink.context,address_of(value),1u64);
}

void wire_text(ArtifactSink sink,EncodedBytes value) on cpu requires nonzero(sink.append) {
    wire_word(sink,value.length);
    sink.append(sink.context,value.data,value.length);
}

void wire_fields(ArtifactSink sink,read array<AbiField,9> format,read array<u64,9> values,u32 start) on cpu
    requires nonzero(sink.append) {
    let data=address_of(values[0]);
    for(i in 0..9){
        let field=format[i];
        if(field==AbiField::End){return;}
        let value=unsafe_position<u64>(unsafe_address(address_bits(data)+(u64(start)+u64(i))*8u64));
        if(field==AbiField::Double){wire_word(sink,value);}
        else if(field==AbiField::Flag){wire_flag(sink,value!=0u64);}
        else{wire_tag(sink,u32(value));}
    }
}

void capture_parameter(AbiParameter parameter,AbiInput input,ArtifactSink sink) on cpu
    requires nonzero(input.ir.project) requires nonzero(input.ir.visit) requires nonzero(input.ir.raw) requires nonzero(sink.append) {
    wire_flag(sink,parameter.kind!=0);
    if(parameter.kind==0){return;}
    wire_tag(sink,parameter.kind-1);
    if(parameter.kind==1){return;}
    wire_word(sink,parameter.index);
    wire_text(sink,parameter.name);
    wire_text(sink,parameter.instance);
    wire_flag(sink,parameter.generated!=0);
    wire_flag(sink,parameter.site!=address());
    if(parameter.site!=address()){write_source_fact(SourceFactKind::Site,parameter.site,input.ir,sink);}
}

extern "C" void capture_function_abi(AbiInput input,ArtifactSink sink) on cpu
    requires nonzero(input.event) requires nonzero(input.ir.project) requires nonzero(input.ir.visit)
    requires nonzero(input.ir.raw) requires nonzero(input.span) requires nonzero(sink.append) {
    wire_flag(sink,input.definition!=address());
    if(input.definition!=address()){write_source_fact(SourceFactKind::Definition,input.definition,input.ir,sink);}
    wire_flag(sink,input.has_instance!=0);
    if(input.has_instance!=0){wire_text(sink,input.instance);}
    wire_word(sink,input.count);
    let op_host=OperationHost(input.ir,input.span);
    u64 index=0u64;
    while(index<input.count){
        let row=input.event(input.context,index);
        wire_word(sink,row.start);
        wire_word(sink,row.end);
        wire_tag(sink,row.kind);
        wire_fields(sink,abi_range_layout(row.kind),row.values,0);
        if(row.kind==1||row.kind==2){capture_parameter(row.parameter,input,sink);}
        if(row.kind==15){
            wire_tag(sink,row.part);
            wire_fields(sink,abi_parallel_layout(row.part),row.values,0);
            if(row.part==22){wire_tag(sink,row.collective);wire_fields(sink,abi_collective_layout(row.collective),row.values,5);}
            write_operation_origin(row.origin,op_host,sink);
        }
        index+=1u64;
    }
}

extern "C" bool abi_selected(u64 start,u64 end,AbiSelection selection) on cpu {
    if(selection.enabled==0){return true;}
    let first=start>selection.start ? start : selection.start;
    let last=end<selection.end ? end : selection.end;
    return first<last;
}

extern "C" void abi_parameter_start(AbiParameter parameter,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(parameter.generated!=0){ascii(sink,"{\"kind\":\"generated_parameter\",\"index\":");}
    else{ascii(sink,"{\"kind\":\"source_parameter\",\"index\":");}
    decimal(sink,parameter.index);
    ascii(sink,",\"name\":");
    json_string(sink,parameter.name);
    ascii(sink,",\"instance\":");
    json_string(sink,parameter.instance);
    ascii(sink,",\"site\":");
}

void report_parameter(AbiParameter parameter,AbiInput input,ArtifactSink sink) on cpu
    requires nonzero(input.ir.project) requires nonzero(input.ir.visit) requires nonzero(input.ir.raw)
    requires nonzero(input.ir.ir.inspect) requires nonzero(input.ir.instruction)
    requires nonzero(sink.append) {
    if(parameter.kind==0){ascii(sink,"null");return;}
    if(parameter.kind==1){ascii(sink,"{\"kind\":\"implicit_frame\"}");return;}
    abi_parameter_start(parameter,sink);
    if(parameter.site==address()){ascii(sink,"null");}
    else{write_report(IrValue(parameter.site,0u64,0u64,ValueKind::Record,49),IrSink(sink.context,sink.append),input.ir);}
    ascii(sink,"}");
}

extern "C" void report_function_abi(AbiInput input,AbiSelection selection,ArtifactSink sink) on cpu
    requires nonzero(input.event)
    requires nonzero(input.ir.project) requires nonzero(input.ir.visit) requires nonzero(input.ir.raw)
    requires nonzero(input.ir.ir.inspect) requires nonzero(input.ir.instruction)
    requires nonzero(sink.append) {
    ascii(sink,"{\"kind\":\"function_abi\",\"definition\":");
    if(input.definition==address()){ascii(sink,"null");}
    else{write_report(IrValue(input.definition,0u64,0u64,ValueKind::Record,45),IrSink(sink.context,sink.append),input.ir);}
    ascii(sink,",\"instance\":");
    if(input.has_instance==0){ascii(sink,"null");}
    else{json_string(sink,input.instance);}
    ascii(sink,",\"ranges\":[");
    bool separated=false;
    u64 index=0u64;
    while(index<input.count){
        let row=input.event(input.context,index);
        if(abi_selected(row.start,row.end,selection)){
            if(separated){ascii(sink,",");}
            separated=true;
            abi_event_start(row,sink);
            if(row.kind==1||row.kind==2){report_parameter(row.parameter,input,sink);}
            if(row.kind==15){
                abi_part_start(row,sink);
                write_report(IrValue(row.origin,0u64,0u64,ValueKind::Record,52),IrSink(sink.context,sink.append),input.ir);
                abi_part_fields(row,sink);
            }
            ascii(sink,"}");
        }
        index+=1u64;
    }
    ascii(sink,"]}");
}

void hex_word(ArtifactSink sink,u64 bits) on cpu requires nonzero(sink.append) {
    ascii(sink,"\"0x");
    u64 i=16u64;
    while(i!=0u64){
        i-=1u64;
        let nibble=(bits>>(4u64*i))&15u64;
        let unit=u8(nibble<10u64 ? 48u64+nibble : 87u64+nibble);
        sink.append(sink.context,address_of(unit),1u64);
    }
    ascii(sink,"\"");
}

extern "C" array<AbiField,9> abi_range_layout(u32 kind) on cpu {
    if(kind==0){return array<AbiField,9>(AbiField::Double,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(kind==1||kind==2){return array<AbiField,9>(AbiField::Double,AbiField::Double,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(kind==5||kind==6||kind==9||kind==10){return array<AbiField,9>(AbiField::Word,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    return array<AbiField,9>(AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);
}

extern "C" array<AbiField,9> abi_parallel_layout(u32 part) on cpu {
    if(part==0||part==5||part==11||part==13){return array<AbiField,9>(AbiField::Word,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(part==2||part==7){return array<AbiField,9>(AbiField::Double,AbiField::Word,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(part==12){return array<AbiField,9>(AbiField::Double,AbiField::Word,AbiField::Word,AbiField::Word,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(part==14||part==15||part==18){return array<AbiField,9>(AbiField::Double,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(part==16){return array<AbiField,9>(AbiField::Double,AbiField::Flag,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(part==17){return array<AbiField,9>(AbiField::Double,AbiField::Flag,AbiField::Flag,AbiField::Double,AbiField::Word,AbiField::Scalar,AbiField::End,AbiField::End,AbiField::End);}
    if(part==19){return array<AbiField,9>(AbiField::Double,AbiField::Word,AbiField::Double,AbiField::Scalar,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(part==20){return array<AbiField,9>(AbiField::Double,AbiField::Word,AbiField::Double,AbiField::Scalar,AbiField::Word,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(part==21){return array<AbiField,9>(AbiField::Double,AbiField::Word,AbiField::Double,AbiField::Scalar,AbiField::Word,AbiField::Word,AbiField::Word,AbiField::End,AbiField::End);}
    if(part==22){return array<AbiField,9>(AbiField::Double,AbiField::Word,AbiField::Double,AbiField::Scalar,AbiField::TileOperation,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    return array<AbiField,9>(AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);
}

extern "C" array<AbiField,9> abi_collective_layout(u32 part) on cpu {
    if(part==0){return array<AbiField,9>(AbiField::Word,AbiField::Word,AbiField::Word,AbiField::Word,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(part==1){return array<AbiField,9>(AbiField::Double,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    if(part==3||part==4){return array<AbiField,9>(AbiField::Word,AbiField::Double,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);}
    return array<AbiField,9>(AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End,AbiField::End);
}

void range_name(ArtifactSink sink,u64 kind) on cpu requires nonzero(sink.append) {
    if(kind==0u64){ascii(sink,"\"hidden_result_home\"");return;}
    if(kind==1u64){ascii(sink,"\"parameter_home\"");return;}
    if(kind==2u64){ascii(sink,"\"parameter_input\"");return;}
    if(kind==3u64){ascii(sink,"\"scratch_save\"");return;}
    if(kind==4u64){ascii(sink,"\"scratch_restore\"");return;}
    if(kind==5u64){ascii(sink,"\"frame_allocate\"");return;}
    if(kind==6u64){ascii(sink,"\"frame_release\"");return;}
    if(kind==7u64){ascii(sink,"\"nonvolatile_save\"");return;}
    if(kind==8u64){ascii(sink,"\"nonvolatile_restore\"");return;}
    if(kind==9u64){ascii(sink,"\"result_address_save\"");return;}
    if(kind==10u64){ascii(sink,"\"indirect_result\"");return;}
    if(kind==11u64){ascii(sink,"\"float_result\"");return;}
    if(kind==12u64){ascii(sink,"\"integer_result\"");return;}
    if(kind==13u64){ascii(sink,"\"fallible_success_status\"");return;}
    if(kind==14u64){ascii(sink,"\"function_return\"");return;}
    ascii(sink,"\"parallel_range\"");
}

void parallel_name(ArtifactSink sink,u64 part) on cpu requires nonzero(sink.append) {
    if(part==0u64){ascii(sink,"\"enter\"");return;}
    if(part==1u64){ascii(sink,"\"scalar_bounds\"");return;}
    if(part==2u64){ascii(sink,"\"scalar_selection\"");return;}
    if(part==3u64){ascii(sink,"\"scalar_advance\"");return;}
    if(part==4u64){ascii(sink,"\"scalar_back_edge\"");return;}
    if(part==5u64){ascii(sink,"\"exit\"");return;}
    if(part==6u64){ascii(sink,"\"packet_bounds\"");return;}
    if(part==7u64){ascii(sink,"\"packet_collect\"");return;}
    if(part==8u64){ascii(sink,"\"packet_advance\"");return;}
    if(part==9u64){ascii(sink,"\"packet_back_edge\"");return;}
    if(part==10u64){ascii(sink,"\"packet_tail\"");return;}
    if(part==11u64){ascii(sink,"\"tile_input_boundary\"");return;}
    if(part==12u64){ascii(sink,"\"tile_input_copy\"");return;}
    if(part==13u64){ascii(sink,"\"tile_base\"");return;}
    if(part==14u64){ascii(sink,"\"tile_phase_enter\"");return;}
    if(part==15u64){ascii(sink,"\"tile_phase_advance\"");return;}
    if(part==16u64){ascii(sink,"\"tile_private_save_pointer\"");return;}
    if(part==17u64){ascii(sink,"\"tile_private_save\"");return;}
    if(part==18u64){ascii(sink,"\"tile_publish_pointer\"");return;}
    if(part==19u64){ascii(sink,"\"tile_publish_load\"");return;}
    if(part==20u64){ascii(sink,"\"tile_publish_shift\"");return;}
    if(part==21u64){ascii(sink,"\"tile_publish_store\"");return;}
    ascii(sink,"\"tile_collective\"");
}

void collective_name(ArtifactSink sink,u64 part) on cpu requires nonzero(sink.append) {
    if(part==0u64){ascii(sink,"\"tile_collective_setup\"");return;}
    if(part==1u64){ascii(sink,"\"tile_collective_identity\"");return;}
    if(part==2u64){ascii(sink,"\"tile_collective_scan_output\"");return;}
    if(part==3u64){ascii(sink,"\"tile_collective_accumulate\"");return;}
    ascii(sink,"\"tile_collective_fill\"");
}

void scalar_name(ArtifactSink sink,u64 scalar) on cpu requires nonzero(sink.append) {
    if(scalar==0u64){ascii(sink,"\"f32\"");return;}
    if(scalar==1u64){ascii(sink,"\"u32\"");return;}
    if(scalar==2u64){ascii(sink,"\"i32\"");return;}
    if(scalar==3u64){ascii(sink,"\"bool\"");return;}
    if(scalar==4u64){ascii(sink,"\"u64\"");return;}
    if(scalar==5u64){ascii(sink,"\"i64\"");return;}
    if(scalar==6u64){ascii(sink,"\"f64\"");return;}
    if(scalar==7u64){ascii(sink,"\"u8\"");return;}
    if(scalar==8u64){ascii(sink,"\"i8\"");return;}
    if(scalar==9u64){ascii(sink,"\"u16\"");return;}
    ascii(sink,"\"i16\"");
}

void tile_operation(ArtifactSink sink,u64 operation) on cpu requires nonzero(sink.append) {
    if(operation==0u64){ascii(sink,"\"ReduceSum\"");return;}
    if(operation==1u64){ascii(sink,"\"ScanExclusiveSum\"");return;}
    if(operation==2u64){ascii(sink,"\"ReduceMin\"");return;}
    if(operation==3u64){ascii(sink,"\"ReduceMax\"");return;}
    if(operation==4u64){ascii(sink,"\"ScanExclusiveMin\"");return;}
    if(operation==5u64){ascii(sink,"\"ScanExclusiveMax\"");return;}
    if(operation==6u64){ascii(sink,"\"ReduceBitAnd\"");return;}
    if(operation==7u64){ascii(sink,"\"ReduceBitOr\"");return;}
    if(operation==8u64){ascii(sink,"\"ReduceBitXor\"");return;}
    if(operation==9u64){ascii(sink,"\"ScanExclusiveBitAnd\"");return;}
    if(operation==10u64){ascii(sink,"\"ScanExclusiveBitOr\"");return;}
    ascii(sink,"\"ScanExclusiveBitXor\"");
}

extern "C" void abi_event_start(AbiEvent row,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    ascii(sink,"{\"kind\":");
    range_name(sink,u64(row.kind));
    ascii(sink,",\"start_byte\":");
    decimal(sink,row.start);
    ascii(sink,",\"end_byte\":");
    decimal(sink,row.end);
    ascii(sink,",\"byte_length\":");
    decimal(sink,row.end-row.start);
    if(row.kind<=2){
        ascii(sink,",\"abi_slot\":");
        decimal(sink,row.values[0]);
        if(row.kind!=0){
            ascii(sink,",\"parameter_index\":");
            decimal(sink,row.values[1]);
            ascii(sink,",\"origin\":");
        }
    }else if(row.kind==5||row.kind==6){
        ascii(sink,",\"frame_bytes\":");
        decimal(sink,row.values[0]);
    }else if(row.kind==9||row.kind==10){
        ascii(sink,",\"stack_offset_bytes\":");
        decimal(sink,row.values[0]);
    }
}

extern "C" void abi_part_start(AbiEvent row,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    ascii(sink,",\"part\":");
    if(row.part==22){collective_name(sink,u64(row.collective));}
    else if(row.part==16&&row.values[1]!=0u64){ascii(sink,"\"tile_private_restore_pointer\"");}
    else if(row.part==17&&row.values[1]!=0u64){ascii(sink,"\"tile_private_restore\"");}
    else{parallel_name(sink,u64(row.part));}
    ascii(sink,",\"stage_origin\":");
}

extern "C" void abi_part_fields(AbiEvent row,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(row.part==0){
        ascii(sink,",\"local_frame_bytes\":");
        decimal(sink,row.values[0]);
    }
    if(row.part==2){
        ascii(sink,",\"binding_index\":");
        decimal(sink,row.values[0]);
        ascii(sink,",\"field_offset_bytes\":");
        decimal(sink,row.values[1]);
    }
    if(row.part==5){
        ascii(sink,",\"local_frame_bytes\":");
        decimal(sink,row.values[0]);
    }
    if(row.part==7){
        ascii(sink,",\"binding_index\":");
        decimal(sink,row.values[0]);
        ascii(sink,",\"field_offset_bytes\":");
        decimal(sink,row.values[1]);
    }
    if(row.part==11){
        ascii(sink,",\"width\":");
        decimal(sink,row.values[0]);
    }
    if(row.part==12){
        ascii(sink,",\"binding_index\":");
        decimal(sink,row.values[0]);
        ascii(sink,",\"source_offset_bytes\":");
        decimal(sink,row.values[1]);
        ascii(sink,",\"storage_offset_bytes\":");
        decimal(sink,row.values[2]);
        ascii(sink,",\"unit_bytes\":");
        decimal(sink,row.values[3]);
    }
    if(row.part==13){
        ascii(sink,",\"storage_offset_bytes\":");
        decimal(sink,row.values[0]);
    }
    if(row.part==14){
        ascii(sink,",\"phase_index\":");
        decimal(sink,row.values[0]);
    }
    if(row.part==15){
        ascii(sink,",\"phase_index\":");
        decimal(sink,row.values[0]);
    }
    if(row.part==16){
        ascii(sink,",\"phase_index\":");
        decimal(sink,row.values[0]);
    }
    if(row.part==17){
        ascii(sink,",\"phase_index\":");
        decimal(sink,row.values[0]);
        ascii(sink,",\"slot_kind\":");
        if(row.values[2]!=0u64){ascii(sink,"\"local\"");}
        else{ascii(sink,"\"register\"");}
        ascii(sink,",\"slot_index\":");
        decimal(sink,row.values[3]);
        ascii(sink,",\"storage_offset_bytes\":");
        decimal(sink,row.values[4]);
        ascii(sink,",\"scalar\":");
        scalar_name(sink,row.values[5]);
    }
    if(row.part==18){
        ascii(sink,",\"tile_index\":");
        decimal(sink,row.values[0]);
    }
    if(row.part==19){
        ascii(sink,",\"tile_index\":");
        decimal(sink,row.values[0]);
        ascii(sink,",\"value_offset_bytes\":");
        decimal(sink,row.values[1]);
        ascii(sink,",\"value_register_index\":");
        decimal(sink,row.values[2]);
        ascii(sink,",\"scalar\":");
        scalar_name(sink,row.values[3]);
    }
    if(row.part==20){
        ascii(sink,",\"tile_index\":");
        decimal(sink,row.values[0]);
        ascii(sink,",\"value_offset_bytes\":");
        decimal(sink,row.values[1]);
        ascii(sink,",\"value_register_index\":");
        decimal(sink,row.values[2]);
        ascii(sink,",\"scalar\":");
        scalar_name(sink,row.values[3]);
        ascii(sink,",\"part_index\":");
        decimal(sink,row.values[4]);
    }
    if(row.part==21){
        ascii(sink,",\"tile_index\":");
        decimal(sink,row.values[0]);
        ascii(sink,",\"value_offset_bytes\":");
        decimal(sink,row.values[1]);
        ascii(sink,",\"value_register_index\":");
        decimal(sink,row.values[2]);
        ascii(sink,",\"scalar\":");
        scalar_name(sink,row.values[3]);
        ascii(sink,",\"part_index\":");
        decimal(sink,row.values[4]);
        ascii(sink,",\"storage_offset_bytes\":");
        decimal(sink,row.values[5]);
        ascii(sink,",\"unit_bytes\":");
        decimal(sink,row.values[6]);
    }
    if(row.part==22){
        ascii(sink,",\"tile_index\":");
        decimal(sink,row.values[0]);
        ascii(sink,",\"value_offset_bytes\":");
        decimal(sink,row.values[1]);
        ascii(sink,",\"result_register_index\":");
        decimal(sink,row.values[2]);
        ascii(sink,",\"scalar\":");
        scalar_name(sink,row.values[3]);
        ascii(sink,",\"tile_operation\":");
        tile_operation(sink,row.values[4]);
    }
    if(row.part==22){
        if(row.collective==0){
            ascii(sink,",\"input_offset_bytes\":");
            decimal(sink,row.values[5]);
            ascii(sink,",\"output_offset_bytes\":");
            decimal(sink,row.values[6]);
            ascii(sink,",\"length_offset_bytes\":");
            decimal(sink,row.values[7]);
            ascii(sink,",\"plane_stride_bytes\":");
            decimal(sink,row.values[8]);
        }
        if(row.collective==1){
            ascii(sink,",\"identity_bits\":");
            hex_word(sink,row.values[5]);
        }
        if(row.collective==3){
            ascii(sink,",\"input_high_delta_bytes\":");
            decimal(sink,row.values[5]);
            ascii(sink,",\"loop_start_byte\":");
            decimal(sink,row.values[6]);
        }
        if(row.collective==4){
            ascii(sink,",\"length_offset_bytes\":");
            decimal(sink,row.values[5]);
            ascii(sink,",\"loop_start_byte\":");
            decimal(sink,row.values[6]);
        }
    }
}
