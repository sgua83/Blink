module bootstrap.operation_observation_read;
import bootstrap.source_observation;

address at(address bytes,u64 offset) on cpu {return unsafe_address(address_bits(bytes)+offset);}

void ascii<const N:u32>(ArtifactSink sink,read array<u8,N> bytes) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(bytes[0]),u64(N));
}
void literal<const N:u32>(ArtifactSink sink,read array<u8,N> bytes,bool report) on cpu requires nonzero(sink.append) {
    if(report){ascii(sink,bytes);}
}


struct Cursor { EncodedBytes input; OperationRead result; };
struct Taken { Cursor next; EncodedBytes bytes; };
struct Decoded { Cursor next; u64 value; };

OperationReadStatus status(Cursor cursor) on cpu {return cursor.result.status;}
Cursor failed(Cursor initial,OperationReadStatus reason) on cpu {
    Cursor cursor=initial;
    cursor.result.status=reason;
    return cursor;
}

Taken take(Cursor initial,u64 count) on cpu {
    Cursor cursor=initial;
    let empty=EncodedBytes(address(),0u64);
    if(status(cursor)!=OperationReadStatus::Ready){return Taken(cursor,empty);}
    let start=cursor.result.end;
    if(count>0xffffffffffffffffu64-start){return Taken(failed(cursor,OperationReadStatus::Overflow),empty);}
    if(count>cursor.input.length-start){return Taken(failed(cursor,OperationReadStatus::Truncated),empty);}
    cursor.result.end=start+count;
    return Taken(cursor,EncodedBytes(at(cursor.input.data,start),count));
}

Decoded number(Cursor cursor,u64 width) on cpu {
    let input=take(cursor,width);
    let raw=input.bytes;
    if(raw.length==0u64){return Decoded(input.next,0u64);}
    u64 result=0u64;
    u64 index=0u64;
    while(index<width){
        result|=u64(unsafe_position<u8>(at(raw.data,index)))<<(index*8u64);
        index+=1u64;
    }
    return Decoded(input.next,result);
}

Decoded read_flag(Cursor cursor) on cpu {
    Decoded flag=number(cursor,1u64);
    if(flag.value>1u64){flag.next=failed(flag.next,OperationReadStatus::Boolean);}
    return flag;
}

Decoded tag(Cursor cursor,u64 count,OperationReadStatus error) on cpu {
    Decoded value=number(cursor,4u64);
    if(value.value>=count){value.next=failed(value.next,error);}
    return value;
}

Cursor read_text(Cursor cursor,ArtifactSink sink,bool report) on cpu requires nonzero(sink.append) {
    let size=number(cursor,8u64);
    let text=take(size.next,size.value);
    Cursor next=text.next;
    if(!valid_source_utf8(text.bytes)){
        next.result.bad_text=text.bytes;
        next.result.status=OperationReadStatus::Utf8;
    }
    if(report&&status(next)==OperationReadStatus::Ready){json_string(sink,text.bytes);}
    return next;
}

Cursor read_source(Cursor initial,SourceFactKind kind,ArtifactSink sink,bool report) on cpu requires nonzero(sink.append) {
    Cursor cursor=initial;
    if(status(cursor)!=OperationReadStatus::Ready){return cursor;}
    let source=read_source_fact(kind,cursor.input,cursor.result.end,sink,report ? 1 : 0);
    cursor.result.end=source.end;
    if(source.status!=SourceFactStatus::Ready){
        cursor.result.bad_text=source.bad_text;
        cursor.result.source_status=source.status;
        cursor.result.status=OperationReadStatus::Source;
    }
    return cursor;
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


Decoded read_column(Cursor initial,OperationNode kind,Cardinality count,ArtifactSink sink,bool report) on cpu
    requires nonzero(sink.append) {
    Cursor cursor=initial;
    if(count==Cardinality::Maybe||count==Cardinality::MaybeMany){
        let present=read_flag(cursor);
        cursor=present.next;
        if(present.value!=1u64){literal(sink,"null",report);return Decoded(cursor,0u64);}
    }
    if(count==Cardinality::Many||count==Cardinality::MaybeMany){
        let length=number(cursor,8u64);
        cursor=length.next;
        u64 index=0u64;
        literal(sink,"[",report);
        while(index<length.value&&status(cursor)==OperationReadStatus::Ready){
            if(index!=0u64){literal(sink,",",report);}
            cursor=read_value(cursor,kind,sink,report).next;
            index+=1u64;
        }
        literal(sink,"]",report);
        return Decoded(cursor,0u64);
    }
    return read_value(cursor,kind,sink,report);
}

void name_scalar(u64 value,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(value==0u64){ascii(sink,"\"F32\"");return;}
    if(value==1u64){ascii(sink,"\"U32\"");return;}
    if(value==2u64){ascii(sink,"\"I32\"");return;}
    if(value==3u64){ascii(sink,"\"Bool\"");return;}
    if(value==4u64){ascii(sink,"\"U64\"");return;}
    if(value==5u64){ascii(sink,"\"I64\"");return;}
    if(value==6u64){ascii(sink,"\"F64\"");return;}
    if(value==7u64){ascii(sink,"\"U8\"");return;}
    if(value==8u64){ascii(sink,"\"I8\"");return;}
    if(value==9u64){ascii(sink,"\"U16\"");return;}
    ascii(sink,"\"I16\"");
}

void name_unary(u64 value,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(value==0u64){ascii(sink,"\"FloatNegate\"");return;}
    if(value==1u64){ascii(sink,"\"SignedNegate\"");return;}
    if(value==2u64){ascii(sink,"\"UnsignedNegate\"");return;}
    if(value==3u64){ascii(sink,"\"LogicalNot\"");return;}
    if(value==4u64){ascii(sink,"\"BitNot\"");return;}
    ascii(sink,"\"Bitcast\"");
}

void name_reuse(u64 value,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(value==0u64){ascii(sink,"\"value\"");return;}
    if(value==1u64){ascii(sink,"\"quotient\"");return;}
    ascii(sink,"\"remainder\"");
}

void name_role(u64 value,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(value==0u64){ascii(sink,"\"source\"");return;}
    if(value==1u64){ascii(sink,"\"left\"");return;}
    ascii(sink,"\"right\"");
}

void name_division(u64 value,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(value==0u64){ascii(sink,"\"quotient\"");return;}
    ascii(sink,"\"remainder\"");
}

void name_partition(u64 value,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(value==0u64){ascii(sink,"\"identity\"");return;}
    if(value==1u64){ascii(sink,"\"project\"");return;}
    ascii(sink,"\"combine\"");
}

void name_uniform(u64 value,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(value==0u64){ascii(sink,"\"Constant\"");return;}
    if(value==1u64){ascii(sink,"\"Uniform\"");return;}
    if(value==2u64){ascii(sink,"\"BufferStride\"");return;}
    if(value==3u64){ascii(sink,"\"Unary\"");return;}
    if(value==4u64){ascii(sink,"\"Binary\"");return;}
    if(value==5u64){ascii(sink,"\"Cast\"");return;}
    if(value==6u64){ascii(sink,"\"Math\"");return;}
    if(value==7u64){ascii(sink,"\"Select\"");return;}
    ascii(sink,"\"ConstantIntegerDivide\"");
}

void name_basis(u64 value,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(value==0u64){ascii(sink,"\"singleton_range\"");return;}
    ascii(sink,"\"zero_condition\"");
}


Decoded read_value(Cursor cursor,OperationNode kind,ArtifactSink sink,bool report) on cpu requires nonzero(sink.append) {
    if(kind==OperationNode::Wide||kind==OperationNode::Word||kind==OperationNode::Bits){
        let value=number(cursor,kind==OperationNode::Word ? 4u64 : 8u64);
        if(report){
            if(kind==OperationNode::Bits){hex_word(sink,value.value);}
            else{decimal(sink,value.value);}
        }
        return value;
    }
    if(kind==OperationNode::Flag){
        let value=read_flag(cursor);
        if(report){
            if(value.value==1u64){ascii(sink,"true");}else{ascii(sink,"false");}
        }
        return Decoded(value.next,value.value==1u64 ? 1u64 : 0u64);
    }
    if(kind==OperationNode::Text){return Decoded(read_text(cursor,sink,report),0u64);}
    if(kind==OperationNode::Definition){return Decoded(read_source(cursor,SourceFactKind::Definition,sink,report),0u64);}
    if(kind==OperationNode::Site){return Decoded(read_source(cursor,SourceFactKind::Site,sink,report),0u64);}
    if(kind==OperationNode::Declaration){return Decoded(read_source(cursor,SourceFactKind::Declaration,sink,report),0u64);}
    if(kind==OperationNode::Span){return Decoded(read_source(cursor,SourceFactKind::Range,sink,report),0u64);}
    if(kind==OperationNode::Scalar){
        let value=tag(cursor,11u64,OperationReadStatus::Scalar);
        if(report&&status(value.next)==OperationReadStatus::Ready){name_scalar(value.value,sink);}
        return value;
    }
    if(kind==OperationNode::Unary){
        let value=tag(cursor,6u64,OperationReadStatus::Unary);
        if(report&&status(value.next)==OperationReadStatus::Ready){name_unary(value.value,sink);}
        return value;
    }
    if(kind==OperationNode::Reuse){
        let value=tag(cursor,3u64,OperationReadStatus::Reuse);
        if(report&&status(value.next)==OperationReadStatus::Ready){name_reuse(value.value,sink);}
        return value;
    }
    if(kind==OperationNode::Role){
        let value=tag(cursor,3u64,OperationReadStatus::Role);
        if(report&&status(value.next)==OperationReadStatus::Ready){name_role(value.value,sink);}
        return value;
    }
    if(kind==OperationNode::Division){
        let value=tag(cursor,2u64,OperationReadStatus::Division);
        if(report&&status(value.next)==OperationReadStatus::Ready){name_division(value.value,sink);}
        return value;
    }
    if(kind==OperationNode::Partition){
        let value=tag(cursor,3u64,OperationReadStatus::Partition);
        if(report&&status(value.next)==OperationReadStatus::Ready){name_partition(value.value,sink);}
        return value;
    }
    if(kind==OperationNode::Uniform){
        let value=tag(cursor,9u64,OperationReadStatus::Uniform);
        if(report&&status(value.next)==OperationReadStatus::Ready){name_uniform(value.value,sink);}
        return value;
    }
    if(kind==OperationNode::Basis){
        let value=tag(cursor,2u64,OperationReadStatus::Basis);
        if(report&&status(value.next)==OperationReadStatus::Ready){name_basis(value.value,sink);}
        return value;
    }
    return Decoded(read_record(cursor,kind,sink,report),0u64);
}

void interval_order(u32 variant,u64 scalar,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    ascii(sink,",\"interval_order\":");
    if(variant==19&&(scalar==0u64||scalar==6u64)){ascii(sink,"\"float_bit_order\"");}
    else if(variant==19&&scalar==3u64){ascii(sink,"null");}
    else{ascii(sink,"\"scalar_numeric\"");}
    ascii(sink,",\"interval_bounds\":\"inclusive\"");
}

void report_input_results(u64 preceding,bool paired,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    ascii(sink,",\"input_results\":[");
    if(paired){ascii(sink,"\"quotient\",\"remainder\"");}
    else{name_reuse(preceding,sink);}
    ascii(sink,"]");
}

bool component_base(OperationNode kind,u32 variant,OperationMember member) on cpu {
    if(kind!=OperationNode::Anchor){return false;}
    if(member==OperationMember::ComponentIndex){return variant==14||variant==16||variant==17;}
    if(member==OperationMember::LeftComponentIndex){return variant==15||variant==18||variant==19;}
    return false;
}


Cursor read_record(Cursor initial,OperationNode kind,ArtifactSink sink,bool report) on cpu requires nonzero(sink.append) {
    Cursor cursor=initial;
    u32 variant=0;
    if(kind==OperationNode::Anchor){
        let type_tag=tag(cursor,30u64,OperationReadStatus::Anchor);
        cursor=type_tag.next;
        variant=u32(type_tag.value);
    }else if(kind==OperationNode::Eliminated){
        let type_tag=tag(cursor,3u64,OperationReadStatus::Eliminated);
        cursor=type_tag.next;
        variant=u32(type_tag.value);
    }
    if(status(cursor)!=OperationReadStatus::Ready){return cursor;}
    if(kind==OperationNode::Anchor&&variant==0){
        return read_source(cursor,SourceFactKind::Site,sink,report);
    }
    if(report){report_record_start(kind,variant,sink);}
    let layout=operation_layout(kind,variant);
    let columns=address_of(layout.fields[0]);
    u32 index=0;
    u64 preceding=0u64;
    u64 span=0u64;
    while(index<layout.count&&status(cursor)==OperationReadStatus::Ready){
        let entry=unsafe_position<OperationColumn>(at(columns,u64(index)*size_of<OperationColumn>()));
        if(entry.member==OperationMember::Span){
            span=cursor.result.end;
            cursor=read_source(cursor,SourceFactKind::Range,sink,false);
        }else if(entry.member==OperationMember::PairedInput){
            let paired=read_flag(cursor);
            cursor=paired.next;
            if(report){report_input_results(preceding,paired.value==1u64,sink);}
        }else{
            if(report){
                if(component_base(kind,variant,entry.member)){ascii(sink,",\"component_index_base\":0");}
                if(kind!=OperationNode::Interval||index!=0){ascii(sink,",");}
                report_member(entry.member,sink);
            }
            let column=read_column(cursor,entry.kind,entry.count,sink,report);
            cursor=column.next;
            preceding=column.value;
            if(report&&kind==OperationNode::Anchor&&(variant==18||variant==19)&&entry.member==OperationMember::Scalar){
                interval_order(variant,preceding,sink);
            }
        }
        index+=1;
    }
    if(report&&kind==OperationNode::Anchor&&variant==28&&status(cursor)==OperationReadStatus::Ready){
        ascii(sink,",");
        read_source_fact(SourceFactKind::Range,cursor.input,span,sink,1);
    }
    literal(sink,"}",report);
    return cursor;
}

void report_member(OperationMember member,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(member==OperationMember::SourceSite){ascii(sink,"\"source_site\":");return;}
    if(member==OperationMember::GeneratedOrigin){ascii(sink,"\"generated_origin\":");return;}
    if(member==OperationMember::Reason){ascii(sink,"\"reason\":");return;}
    if(member==OperationMember::Trigger){ascii(sink,"\"trigger\":");return;}
    if(member==OperationMember::Start){ascii(sink,"\"start\":");return;}
    if(member==OperationMember::End){ascii(sink,"\"end\":");return;}
    if(member==OperationMember::IncludesNestedOperations){ascii(sink,"\"includes_nested_operations\":");return;}
    if(member==OperationMember::Origin){ascii(sink,"\"origin\":");return;}
    if(member==OperationMember::Expression){ascii(sink,"\"expression\":");return;}
    if(member==OperationMember::Value){ascii(sink,"\"value\":");return;}
    if(member==OperationMember::Evaluation){ascii(sink,"\"evaluation\":");return;}
    if(member==OperationMember::Index){ascii(sink,"\"index\":");return;}
    if(member==OperationMember::Returned){ascii(sink,"\"returned\":");return;}
    if(member==OperationMember::Stages){ascii(sink,"\"stages\":");return;}
    if(member==OperationMember::Calls){ascii(sink,"\"calls\":");return;}
    if(member==OperationMember::Expansion){ascii(sink,"\"expansion\":");return;}
    if(member==OperationMember::Result){ascii(sink,"\"result\":");return;}
    if(member==OperationMember::PairedInput){ascii(sink,"\"paired_input\":");return;}
    if(member==OperationMember::ResultIndex){ascii(sink,"\"result_index\":");return;}
    if(member==OperationMember::ResultCount){ascii(sink,"\"result_count\":");return;}
    if(member==OperationMember::Store){ascii(sink,"\"store\":");return;}
    if(member==OperationMember::Read){ascii(sink,"\"read\":");return;}
    if(member==OperationMember::InputIndex){ascii(sink,"\"input_index\":");return;}
    if(member==OperationMember::Reads){ascii(sink,"\"reads\":");return;}
    if(member==OperationMember::Role){ascii(sink,"\"role\":");return;}
    if(member==OperationMember::ComponentIndex){ascii(sink,"\"component_index\":");return;}
    if(member==OperationMember::LowerBits){ascii(sink,"\"lower_bits\":");return;}
    if(member==OperationMember::UpperBits){ascii(sink,"\"upper_bits\":");return;}
    if(member==OperationMember::Site){ascii(sink,"\"site\":");return;}
    if(member==OperationMember::Sample){ascii(sink,"\"sample\":");return;}
    if(member==OperationMember::Definition){ascii(sink,"\"definition\":");return;}
    if(member==OperationMember::Instance){ascii(sink,"\"instance\":");return;}
    if(member==OperationMember::Quotient){ascii(sink,"\"quotient\":");return;}
    if(member==OperationMember::Remainder){ascii(sink,"\"remainder\":");return;}
    if(member==OperationMember::Retained){ascii(sink,"\"retained\":");return;}
    if(member==OperationMember::Reused){ascii(sink,"\"reused\":");return;}
    if(member==OperationMember::Inputs){ascii(sink,"\"inputs\":");return;}
    if(member==OperationMember::Operations){ascii(sink,"\"operations\":");return;}
    if(member==OperationMember::InputResults){ascii(sink,"\"input_results\":");return;}
    if(member==OperationMember::OutputResults){ascii(sink,"\"output_results\":");return;}
    if(member==OperationMember::Partition){ascii(sink,"\"partition\":");return;}
    if(member==OperationMember::Operation){ascii(sink,"\"operation\":");return;}
    if(member==OperationMember::UniformOperandCount){ascii(sink,"\"uniform_operand_count\":");return;}
    if(member==OperationMember::Scalar){ascii(sink,"\"scalar\":");return;}
    if(member==OperationMember::InputBits){ascii(sink,"\"input_bits\":");return;}
    if(member==OperationMember::ResultBits){ascii(sink,"\"result_bits\":");return;}
    if(member==OperationMember::ComponentCount){ascii(sink,"\"component_count\":");return;}
    if(member==OperationMember::ResultScalar){ascii(sink,"\"result_scalar\":");return;}
    if(member==OperationMember::LeftBits){ascii(sink,"\"left_bits\":");return;}
    if(member==OperationMember::RightBits){ascii(sink,"\"right_bits\":");return;}
    if(member==OperationMember::LeftComponentIndex){ascii(sink,"\"left_component_index\":");return;}
    if(member==OperationMember::LeftComponentCount){ascii(sink,"\"left_component_count\":");return;}
    if(member==OperationMember::RightComponentIndex){ascii(sink,"\"right_component_index\":");return;}
    if(member==OperationMember::RightComponentCount){ascii(sink,"\"right_component_count\":");return;}
    if(member==OperationMember::SourceScalar){ascii(sink,"\"source_scalar\":");return;}
    if(member==OperationMember::TargetScalar){ascii(sink,"\"target_scalar\":");return;}
    if(member==OperationMember::Bits){ascii(sink,"\"bits\":");return;}
    if(member==OperationMember::LeftRanges){ascii(sink,"\"left_ranges\":");return;}
    if(member==OperationMember::RightRanges){ascii(sink,"\"right_ranges\":");return;}
    if(member==OperationMember::LeftConstantPresent){ascii(sink,"\"left_constant_present\":");return;}
    if(member==OperationMember::RightConstantPresent){ascii(sink,"\"right_constant_present\":");return;}
    if(member==OperationMember::SameValue){ascii(sink,"\"same_value\":");return;}
    if(member==OperationMember::Basis){ascii(sink,"\"basis\":");return;}
    if(member==OperationMember::FalsePossible){ascii(sink,"\"false_possible\":");return;}
    if(member==OperationMember::TruePossible){ascii(sink,"\"true_possible\":");return;}
    if(member==OperationMember::Constant){ascii(sink,"\"constant\":");return;}
    if(member==OperationMember::Condition){ascii(sink,"\"condition\":");return;}
    if(member==OperationMember::Statement){ascii(sink,"\"statement\":");return;}
    if(member==OperationMember::Counter){ascii(sink,"\"counter\":");return;}
    if(member==OperationMember::First){ascii(sink,"\"first\":");return;}
    if(member==OperationMember::Last){ascii(sink,"\"last\":");return;}
    if(member==OperationMember::Iterations){ascii(sink,"\"iterations\":");return;}
    if(member==OperationMember::Context){ascii(sink,"\"context\":");return;}
    if(member==OperationMember::Reference){ascii(sink,"\"reference\":");return;}
    if(member==OperationMember::Call){ascii(sink,"\"call\":");return;}
    if(member==OperationMember::Declaration){ascii(sink,"\"declaration\":");return;}
    if(member==OperationMember::Span){ascii(sink,"\"span\":");return;}
    if(member==OperationMember::ResultTypes){ascii(sink,"\"result_types\":");return;}
    if(member==OperationMember::IntegerDivisionResults){ascii(sink,"\"integer_division_results\":");return;}
    if(member==OperationMember::IndexType){ascii(sink,"\"index_type\":");return;}
    ascii(sink,"\"byte_offset\":");
}

void report_anchor_start(u32 variant,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(variant==1){ascii(sink,"{\"kind\":\"cpu_texture_sample\"");return;}
    if(variant==2){ascii(sink,"{\"kind\":\"definition_instance\"");return;}
    if(variant==3){ascii(sink,"{\"kind\":\"integer_division_inputs\"");return;}
    if(variant==4){ascii(sink,"{\"kind\":\"expression_reuse\"");return;}
    if(variant==5){ascii(sink,"{\"kind\":\"local_read_forward\",\"result_index_base\":0");return;}
    if(variant==6){ascii(sink,"{\"kind\":\"indexed_store_read_forward\",\"result_index_base\":0");return;}
    if(variant==7){ascii(sink,"{\"kind\":\"indexed_read_reuse\"");return;}
    if(variant==8){ascii(sink,"{\"kind\":\"local_input_forward\",\"input_index_base\":0");return;}
    if(variant==9){ascii(sink,"{\"kind\":\"reduction_input_forward\",\"component_index_base\":0");return;}
    if(variant==10){ascii(sink,"{\"kind\":\"eliminated_operations\"");return;}
    if(variant==11){ascii(sink,"{\"kind\":\"empty_map_removal\"");return;}
    if(variant==12){ascii(sink,"{\"kind\":\"integer_division_result_prune\"");return;}
    if(variant==13){ascii(sink,"{\"kind\":\"reduction_uniform_extract\"");return;}
    if(variant==14){ascii(sink,"{\"kind\":\"unary_constant_fold\"");return;}
    if(variant==15){ascii(sink,"{\"kind\":\"binary_constant_fold\"");return;}
    if(variant==16){ascii(sink,"{\"kind\":\"cast_constant_fold\"");return;}
    if(variant==17){ascii(sink,"{\"kind\":\"bitcast_constant_fold\"");return;}
    if(variant==18){ascii(sink,"{\"kind\":\"minmax_known_value\"");return;}
    if(variant==19){ascii(sink,"{\"kind\":\"comparison_known_value\"");return;}
    if(variant==20){ascii(sink,"{\"kind\":\"module_constant_evaluation\"");return;}
    if(variant==21){ascii(sink,"{\"kind\":\"stage_constant_evaluation\"");return;}
    if(variant==22){ascii(sink,"{\"kind\":\"stage_if_selection\"");return;}
    if(variant==23){ascii(sink,"{\"kind\":\"stage_for_expansion\"");return;}
    if(variant==24){ascii(sink,"{\"kind\":\"domain_entry\"");return;}
    if(variant==25){ascii(sink,"{\"kind\":\"stage_constant_reference\"");return;}
    if(variant==26){ascii(sink,"{\"kind\":\"domain_call_literal\"");return;}
    if(variant==27){ascii(sink,"{\"kind\":\"declaration_reference\"");return;}
    if(variant==28){ascii(sink,"{\"kind\":\"contract_condition\"");return;}
    ascii(sink,"{\"kind\":\"stage_fusion\"");
}
void report_record_start(OperationNode kind,u32 variant,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(kind==OperationNode::Anchor){report_anchor_start(variant,sink);return;}
    if(kind==OperationNode::Eliminated){
        if(variant==0){ascii(sink,"{\"kind\":\"eliminated_value\"");}
        else if(variant==1){ascii(sink,"{\"kind\":\"eliminated_private_write\",\"target\":\"direct\"");}
        else{ascii(sink,"{\"kind\":\"eliminated_private_write\",\"target\":\"indexed\"");}
        return;
    }
    if(kind==OperationNode::Origin){ascii(sink,"{\"kind\":\"operation_origin\"");return;}
    if(kind==OperationNode::Generated){ascii(sink,"{\"kind\":\"generated_origin\"");return;}
    if(kind==OperationNode::ForBound){ascii(sink,"{\"kind\":\"stage_for_bound\"");return;}
    if(kind==OperationNode::ForIteration){ascii(sink,"{\"kind\":\"stage_for_iteration\"");return;}
    if(kind==OperationNode::ReuseInput){ascii(sink,"{\"kind\":\"expression_reuse_input\"");return;}
    if(kind==OperationNode::LocalRead){ascii(sink,"{\"kind\":\"local_read_forward_input\"");return;}
    if(kind==OperationNode::IndexedRead){ascii(sink,"{\"kind\":\"indexed_store_read_forward_input\"");return;}
    if(kind==OperationNode::InputRead){ascii(sink,"{\"kind\":\"input_read_forward\"");return;}
    if(kind==OperationNode::ReductionInput){ascii(sink,"{\"kind\":\"reduction_input_read_forward\"");return;}
    ascii(sink,"{");
}

Cursor start_cursor(EncodedBytes input,u64 start) on cpu {
    return Cursor(input,OperationRead(start,0u64,EncodedBytes(address(),0u64),OperationReadStatus::Ready,0,SourceFactStatus::Ready));
}

extern "C" OperationRead read_operation_origin(EncodedBytes input,u64 start,ArtifactSink sink,u32 output) on cpu
    requires nonzero(sink.append) {
    return read_record(start_cursor(input,start),OperationNode::Origin,sink,output!=0).result;
}

struct ReadRange { Cursor next; bool selected; };
ReadRange read_range(Cursor initial,OperationSelection selection,ArtifactSink sink,bool report,bool separated) on cpu
    requires nonzero(sink.append) {
    Cursor cursor=initial;
    let first=number(cursor,8u64);
    let last=number(first.next,8u64);
    let nested=read_flag(last.next);
    cursor=nested.next;
    if(status(cursor)!=OperationReadStatus::Ready){return ReadRange(cursor,false);}
    let start=first.value;
    let end=last.value;
    if(start>end){cursor.result.reversed=1;}
    if(end>cursor.result.largest_end){cursor.result.largest_end=end;}
    let selected=report&&selects_operation(start,end,selection);
    if(selected){
        if(separated){ascii(sink,",");}
        operation_range_prefix(start,end,nested.value==1u64,sink);
    }
    cursor=read_record(cursor,OperationNode::Origin,sink,selected);
    if(selected){ascii(sink,"}");}
    return ReadRange(cursor,selected);
}

extern "C" OperationRead read_operation_ranges(EncodedBytes input,u64 start,OperationSelection selection,ArtifactSink sink,u32 output) on cpu
    requires nonzero(sink.append) {
    let count=number(start_cursor(input,start),8u64);
    Cursor cursor=count.next;
    let report=output!=0;
    literal(sink,"[",report);
    u64 index=0u64;
    bool separated=false;
    while(index<count.value&&status(cursor)==OperationReadStatus::Ready){
        let item=read_range(cursor,selection,sink,report,separated);
        cursor=item.next;
        separated=item.selected||separated;
        index+=1u64;
    }
    literal(sink,"]",report);
    return cursor.result;
}
