module bootstrap.abi_observation_read;
import bootstrap.source_observation;
import bootstrap.operation_observation;
import blink.windows.memory;

address alloc_table(u64 count,u64 bytes) on cpu {
    if(count==0u64){return address();}
    if(bytes!=0u64&&count>0xffffffffffffffffu64/bytes){return address();}
    return HeapAlloc(GetProcessHeap(),8,count*bytes);
}

void release_table(address allocation) on cpu {
    if(allocation!=address()){HeapFree(GetProcessHeap(),0,allocation);}
}

address at(address data,u64 offset) on cpu {
    return unsafe_address(address_bits(data)+offset);
}

void ascii<const N:u32>(ArtifactSink sink,read array<u8,N> bytes) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(bytes[0]),u64(N));
}

struct Cursor { EncodedBytes input; AbiRead result; };

AbiReadStatus status(address state) on cpu {
    return unsafe_position<Cursor>(state).result.status;
}

void fail(address state,AbiReadStatus reason) on cpu {
    unsafe_position<Cursor>(state).result.status=reason;
}

EncodedBytes take(address state,u64 count) on cpu {
    let cursor=unsafe_position<Cursor>(state);
    if(cursor.result.status!=AbiReadStatus::Ready){return EncodedBytes(address(),0u64);}
    let start=cursor.result.end;
    if(count>0xffffffffffffffffu64-start){fail(state,AbiReadStatus::Overflow);return EncodedBytes(address(),0u64);}
    if(count>cursor.input.length-start){fail(state,AbiReadStatus::Truncated);return EncodedBytes(address(),0u64);}
    unsafe_position<Cursor>(state).result.end=start+count;
    return EncodedBytes(at(cursor.input.data,start),count);
}

u64 number(address state,u64 width) on cpu {
    let raw=take(state,width);
    if(raw.length==0u64){return 0u64;}
    u64 result=0u64;
    u64 i=0u64;
    while(i<width){
        result|=u64(unsafe_position<u8>(at(raw.data,i)))<<(i*8u64);
        i+=1u64;
    }
    return result;
}

bool flag(address state) on cpu {
    let value=number(state,1u64);
    if(value>1u64){fail(state,AbiReadStatus::Boolean);}
    return value==1u64;
}

u32 tag(address state,u64 count,AbiReadStatus reason) on cpu {
    let value=number(state,4u64);
    if(value>=count){fail(state,reason);}
    return u32(value);
}

EncodedBytes read_text(address state) on cpu {
    let count=number(state,8u64);
    let input=take(state,count);
    if(!valid_source_utf8(input)){
        unsafe_position<Cursor>(state).result.bad_text=input;
        fail(state,AbiReadStatus::Utf8);
    }
    return input;
}

void read_source(address state,SourceFactKind kind,ArtifactSink sink,bool report) on cpu requires nonzero(sink.append) {
    if(status(state)!=AbiReadStatus::Ready){return;}
    let cursor=unsafe_position<Cursor>(state);
    let value=read_source_fact(kind,cursor.input,cursor.result.end,sink,report ? 1 : 0);
    unsafe_position<Cursor>(state).result.end=value.end;
    if(value.status!=SourceFactStatus::Ready){
        unsafe_position<Cursor>(state).result.bad_text=value.bad_text;
        unsafe_position<Cursor>(state).result.source_status=value.status;
        fail(state,AbiReadStatus::Source);
    }
}

void optional_source(address state,SourceFactKind kind,ArtifactSink sink,bool report) on cpu requires nonzero(sink.append) {
    if(flag(state)){read_source(state,kind,sink,report);}
    else if(report){ascii(sink,"null");}
}

void read_parameter(address state,ArtifactSink sink,bool report) on cpu requires nonzero(sink.append) {
    if(!flag(state)){
        if(report){ascii(sink,"null");}
        return;
    }
    let kind=tag(state,2u64,AbiReadStatus::Parameter);
    if(kind==0){
        if(report){ascii(sink,"{\"kind\":\"implicit_frame\"}");}
        return;
    }
    let index=number(state,8u64);
    let name=read_text(state);
    let instance=read_text(state);
    let generated=flag(state);
    let show=report&&status(state)==AbiReadStatus::Ready;
    if(show){abi_parameter_start(AbiParameter(name,instance,address(),index,2,generated ? 1 : 0),sink);}
    optional_source(state,SourceFactKind::Site,sink,show);
    if(show){ascii(sink,"}");}
}

void read_fields(address state,read array<AbiField,9> format,address values,u64 start) on cpu {
    for(i in 0..9){
        let kind=format[i];
        if(kind==AbiField::End){return;}
        u64 value=0u64;
        if(kind==AbiField::Double){value=number(state,8u64);}
        else if(kind==AbiField::Flag){value=flag(state) ? 1u64 : 0u64;}
        else if(kind==AbiField::Scalar){value=u64(tag(state,11u64,AbiReadStatus::Scalar));}
        else if(kind==AbiField::TileOperation){value=u64(tag(state,12u64,AbiReadStatus::TileOperation));}
        else{value=number(state,4u64);}
        unsafe_position<u64>(at(values,(start+u64(i))*8u64))=value;
    }
}

void read_parallel(address state,address row,ArtifactSink sink,bool report) on cpu
    requires nonzero(sink.append) {
    let part=tag(state,23u64,AbiReadStatus::Part);
    unsafe_position<AbiEvent>(row).part=part;
    let values=address_of(unsafe_position<AbiEvent>(row).values[0]);
    read_fields(state,abi_parallel_layout(part),values,0u64);
    if(part==22){
        let collective=tag(state,5u64,AbiReadStatus::Collective);
        unsafe_position<AbiEvent>(row).collective=collective;
        read_fields(state,abi_collective_layout(collective),values,5u64);
    }
    if(status(state)!=AbiReadStatus::Ready){return;}
    let event=unsafe_position<AbiEvent>(row);
    if(report){abi_part_start(event,sink);}
    let cursor=unsafe_position<Cursor>(state);
    let origin=read_operation_origin(cursor.input,cursor.result.end,sink,report ? 1 : 0);
    unsafe_position<Cursor>(state).result.end=origin.end;
    if(origin.status!=OperationReadStatus::Ready){
        unsafe_position<Cursor>(state).result.bad_text=origin.bad_text;
        unsafe_position<Cursor>(state).result.source_status=origin.source_status;
        unsafe_position<Cursor>(state).result.origin_status=origin.status;
        fail(state,AbiReadStatus::Origin);
        return;
    }
    if(report){abi_part_fields(event,sink);}
}

bool read_event(address state,AbiSelection selection,ArtifactSink sink,bool report,bool separated) on cpu
    requires nonzero(sink.append) {
    let start=number(state,8u64);
    let end=number(state,8u64);
    let kind=tag(state,16u64,AbiReadStatus::Kind);
    if(start>end){unsafe_position<Cursor>(state).result.reversed=1;}
    let largest=unsafe_position<Cursor>(state).result.largest_end;
    if(end>largest){unsafe_position<Cursor>(state).result.largest_end=end;}
    let zero=EncodedBytes(address(),0u64);
    AbiEvent row=AbiEvent(start,end,array<u64,9>(0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64,0u64),
        AbiParameter(zero,zero,address(),0u64,0,0),address(),kind,0,0);
    let owner=address_of(row);
    read_fields(state,abi_range_layout(kind),address_of(row.values[0]),0u64);
    if(status(state)!=AbiReadStatus::Ready){return false;}
    let selected=report&&abi_selected(start,end,selection);
    if(selected){
        if(separated){ascii(sink,",");}
        abi_event_start(unsafe_position<AbiEvent>(owner),sink);
    }
    if(kind==1||kind==2){read_parameter(state,sink,selected);}
    if(kind==15){read_parallel(state,owner,sink,selected);}
    if(selected){ascii(sink,"}");}
    return selected;
}

extern "C" AbiRead read_function_abi(EncodedBytes input,u64 start,AbiSelection selection,
    ArtifactSink sink,u32 output) on cpu
    requires nonzero(sink.append) {
    Cursor cursor=Cursor(input,AbiRead(start,0u64,EncodedBytes(address(),0u64),AbiReadStatus::Ready,0,SourceFactStatus::Ready,OperationReadStatus::Ready));
    let state=address_of(cursor);
    let report=output!=0;
    if(report){ascii(sink,"{\"kind\":\"function_abi\",\"definition\":");}
    optional_source(state,SourceFactKind::Definition,sink,report);
    if(report){ascii(sink,",\"instance\":");}
    if(flag(state)){
        let instance=read_text(state);
        if(report&&status(state)==AbiReadStatus::Ready){json_string(sink,instance);}
    }else if(report){ascii(sink,"null");}
    if(report){ascii(sink,",\"ranges\":[");}
    let count=number(state,8u64);
    u64 index=0u64;
    bool separated=false;
    while(index<count&&status(state)==AbiReadStatus::Ready){
        separated=read_event(state,selection,sink,report,separated)||separated;
        index+=1u64;
    }
    if(report){ascii(sink,"]}");}
    return unsafe_position<Cursor>(state).result;
}

extern "C" void write_saved_source(EncodedBytes bytes,u64 start,u64 end,u32 enabled,u32 kind,ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    if(bytes.length==0u64){ascii(sink,"null");return;}
    if(kind==0){read_function_abi(bytes,0u64,AbiSelection(start,end,enabled),sink,1);}
    else{read_operation_ranges(bytes,0u64,OperationSelection(start,end,enabled),sink,1);}
}

u64 le_word(address base,u64 offset,u64 width) on cpu {
    u64 value=0u64;
    u64 i=0u64;
    while(i<width){
        value|=u64(unsafe_position<u8>(at(base,offset+i)))<<(i*8u64);
        i+=1u64;
    }
    return value;
}

extern "C" void ignore_saved_output(address context,address bytes,u64 length) on cpu {}

SavedSourceError empty_saved_error(SavedSourceStatus reason) on cpu {
    return SavedSourceError(EncodedBytes(address(),0u64),reason,
        AbiReadStatus::Ready,SourceFactStatus::Ready,OperationReadStatus::Ready);
}

extern "C" SavedSourceDecode read_saved_sources(EncodedBytes input,u64 start) on cpu {
    let empty=EncodedBytes(address(),0u64);
    SavedSourceDecode result=SavedSourceDecode(start,SavedSourceView(empty,empty),0u64,0u64,0,0,
        empty_saved_error(SavedSourceStatus::Ready));
    if(start>=input.length){
        result.error.status=SavedSourceStatus::Truncated;
        return result;
    }
    let has_abi=unsafe_position<u8>(at(input.data,start));
    u64 pos=start+1u64;
    let ignore=ArtifactSink(address(),c_function(ignore_saved_output));
    if(has_abi==u8(1)){
        let abi=read_function_abi(input,pos,AbiSelection(0u64,0u64,0),ignore,0);
        if(abi.status!=AbiReadStatus::Ready){
            result.end=abi.end;
            result.error=SavedSourceError(abi.bad_text,SavedSourceStatus::Abi,
                abi.status,abi.source_status,abi.origin_status);
            return result;
        }
        result.sources.abi=EncodedBytes(at(input.data,pos),abi.end-pos);
        result.abi_largest_end=abi.largest_end;
        result.abi_reversed=abi.reversed;
        pos=abi.end;
    }else if(has_abi!=u8(0)){
        result.end=pos;
        result.error.status=SavedSourceStatus::Boolean;
        return result;
    }
    if(pos>=input.length){
        result.end=pos;
        result.error.status=SavedSourceStatus::Truncated;
        return result;
    }
    let has_ops=unsafe_position<u8>(at(input.data,pos));
    pos+=1u64;
    if(has_ops==u8(1)){
        let ops=read_operation_ranges(input,pos,OperationSelection(0u64,0u64,0),ignore,0);
        if(ops.status!=OperationReadStatus::Ready){
            result.end=ops.end;
            result.error=SavedSourceError(ops.bad_text,SavedSourceStatus::Operations,
                AbiReadStatus::Ready,ops.source_status,ops.status);
            return result;
        }
        result.sources.operations=EncodedBytes(at(input.data,pos),ops.end-pos);
        result.op_largest_end=ops.largest_end;
        result.op_reversed=ops.reversed;
        pos=ops.end;
    }else if(has_ops!=u8(0)){
        result.end=pos;
        result.error.status=SavedSourceStatus::Boolean;
        return result;
    }
    result.end=pos;
    return result;
}

extern "C" SavedTailsDecode read_saved_tails(EncodedBytes input,u64 start) on cpu {
    let empty=EncodedBytes(address(),0u64);
    if(start>input.length||input.length-start<8u64){
        return SavedTailsDecode(start,empty,SavedSourceStatus::Truncated);
    }
    let count=le_word(input.data,start,8u64);
    u64 pos=start+8u64;
    let max_rows=(input.length-pos)/12u64;
    let cap=count<max_rows ? count : max_rows;
    address rows=cap==0u64 ? address() : alloc_table(cap,size_of<NativeTailRegion>());
    if(cap!=0u64&&rows==address()){
        return SavedTailsDecode(pos,empty,SavedSourceStatus::Memory);
    }
    u64 i=0u64;
    while(i<count){
        if(input.length-pos<12u64){
            release_table(rows);
            return SavedTailsDecode(pos,empty,SavedSourceStatus::Truncated);
        }
        let end=le_word(input.data,pos,8u64);
        let selected=le_word(input.data,pos+8u64,4u64);
        pos+=12u64;
        NativeTailKind kind;
        if(selected==0u64){kind=NativeTailKind::StackProbe;}
        else if(selected==1u64){kind=NativeTailKind::Alignment;}
        else if(selected==2u64){kind=NativeTailKind::Literal;}
        else{
            release_table(rows);
            return SavedTailsDecode(pos,empty,SavedSourceStatus::TailKind);
        }
        unsafe_position<NativeTailRegion>(at(rows,i*size_of<NativeTailRegion>()))=NativeTailRegion(end,kind);
        i+=1u64;
    }
    return SavedTailsDecode(pos,EncodedBytes(rows,count),SavedSourceStatus::Ready);
}

extern "C" void free_saved_references(SavedTailReferences references) on cpu {
    u64 i=0u64;
    while(i<references.items.length){
        let row=unsafe_position<NativeTailReference>(at(references.items.data,i*size_of<NativeTailReference>()));
        release_table(row.fields.data);
        i+=1u64;
    }
    release_table(references.items.data);
}

extern "C" SavedReferencesDecode read_saved_references(EncodedBytes input,u64 start) on cpu {
    let empty=SavedTailReferences(EncodedBytes(address(),0u64),0);
    if(start>=input.length){
        return SavedReferencesDecode(start,empty,SavedSourceStatus::Truncated);
    }
    let present=unsafe_position<u8>(at(input.data,start));
    u64 pos=start+1u64;
    if(present==u8(0)){
        return SavedReferencesDecode(pos,empty,SavedSourceStatus::Ready);
    }
    if(present!=u8(1)){
        return SavedReferencesDecode(pos,empty,SavedSourceStatus::Boolean);
    }
    if(input.length-pos<8u64){
        return SavedReferencesDecode(pos,empty,SavedSourceStatus::Truncated);
    }
    let count=le_word(input.data,pos,8u64);
    pos+=8u64;
    let max_rows=(input.length-pos)/16u64;
    let cap=count<max_rows ? count : max_rows;
    address items=cap==0u64 ? address() : alloc_table(cap,size_of<NativeTailReference>());
    if(cap!=0u64&&items==address()){
        return SavedReferencesDecode(pos,empty,SavedSourceStatus::Memory);
    }
    u64 i=0u64;
    while(i<count){
        if(input.length-pos<16u64){
            free_saved_references(SavedTailReferences(EncodedBytes(items,i),1));
            return SavedReferencesDecode(pos,empty,SavedSourceStatus::Truncated);
        }
        let target=le_word(input.data,pos,8u64);
        let field_count=le_word(input.data,pos+8u64,8u64);
        pos+=16u64;
        if(field_count>(input.length-pos)/8u64){
            free_saved_references(SavedTailReferences(EncodedBytes(items,i),1));
            return SavedReferencesDecode(pos,empty,SavedSourceStatus::Truncated);
        }
        address fields=field_count==0u64 ? address() : alloc_table(field_count,8u64);
        if(field_count!=0u64&&fields==address()){
            free_saved_references(SavedTailReferences(EncodedBytes(items,i),1));
            return SavedReferencesDecode(pos,empty,SavedSourceStatus::Memory);
        }
        u64 j=0u64;
        while(j<field_count){
            unsafe_position<u64>(at(fields,j*8u64))=le_word(input.data,pos,8u64);
            pos+=8u64;
            j+=1u64;
        }
        unsafe_position<NativeTailReference>(at(items,i*size_of<NativeTailReference>()))=
            NativeTailReference(target,EncodedBytes(fields,field_count));
        i+=1u64;
    }
    return SavedReferencesDecode(pos,SavedTailReferences(EncodedBytes(items,count),1),SavedSourceStatus::Ready);
}

extern "C" NativeTailReference saved_tail_reference_at(address items,usize index) on cpu {
    return unsafe_position<NativeTailReference>(at(items,index*size_of<NativeTailReference>()));
}

extern "C" SavedSourceStatus verify_saved_function_facts(EncodedBytes code,u64 main_end,
    SavedTailReferences references,u64 abi_largest_end,u32 abi_reversed,
    u64 op_largest_end,u32 op_reversed) on cpu {
    if(abi_reversed!=0||abi_largest_end>main_end){return SavedSourceStatus::AbiBounds;}
    if(op_reversed!=0||op_largest_end>main_end){return SavedSourceStatus::OperationBounds;}
    if(references.present!=0){
        let checked=cpu_observation_references(code,references.items.data,references.items.length,
            c_function(saved_tail_reference_at));
        if(checked==ObservationReference::Target){return SavedSourceStatus::ReferenceTarget;}
        if(checked==ObservationReference::Field){return SavedSourceStatus::ReferenceField;}
        if(checked==ObservationReference::Displacement){return SavedSourceStatus::ReferenceDisplacement;}
    }
    return SavedSourceStatus::Ready;
}

void emit_err_lit<const N:u32>(ArtifactSink sink,read array<u8,N> bytes) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(bytes[0]),u64(N));
}

u32 write_source_fact_error(SourceFactStatus status,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if (status == SourceFactStatus::Ready) { return 0; }
    if (status == SourceFactStatus::Utf8) { return 2; }
    if (status == SourceFactStatus::Truncated) { emit_err_lit(sink,"模块接口被截断"); return 1; }
    if (status == SourceFactStatus::Overflow) { emit_err_lit(sink,"模块接口长度溢出"); return 1; }
    if (status == SourceFactStatus::Boolean) { emit_err_lit(sink,"模块布尔值编码错误"); return 1; }
    if (status == SourceFactStatus::Path) { emit_err_lit(sink,"模块枚举编码错误：PathEncoding"); return 1; }
    if (status == SourceFactStatus::Syntax) { emit_err_lit(sink,"模块枚举编码错误：ir::SourceSyntax"); return 1; }
    if (status == SourceFactStatus::Transition) { emit_err_lit(sink,"模块枚举编码错误：ir::DomainTransition"); return 1; }
    emit_err_lit(sink,"模块枚举编码错误：ir::DeclarationRepresentation");
    return 1;
}

u32 write_operation_read_error(OperationReadStatus status,SourceFactStatus source_status,ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    if (status == OperationReadStatus::Ready) { return 0; }
    if (status == OperationReadStatus::Utf8) { return 2; }
    if (status == OperationReadStatus::Source) { return write_source_fact_error(source_status,sink); }
    if (status == OperationReadStatus::Truncated) { emit_err_lit(sink,"模块接口被截断"); return 1; }
    if (status == OperationReadStatus::Overflow) { emit_err_lit(sink,"模块接口长度溢出"); return 1; }
    if (status == OperationReadStatus::Boolean) { emit_err_lit(sink,"模块布尔值编码错误"); return 1; }
    if (status == OperationReadStatus::Anchor) { emit_err_lit(sink,"模块枚举编码错误：GenerationAnchor"); return 1; }
    if (status == OperationReadStatus::Eliminated) { emit_err_lit(sink,"模块枚举编码错误：EliminatedOperation"); return 1; }
    if (status == OperationReadStatus::Scalar) { emit_err_lit(sink,"模块枚举编码错误：ir::Scalar"); return 1; }
    if (status == OperationReadStatus::Unary) { emit_err_lit(sink,"模块枚举编码错误：ir::UnaryOp"); return 1; }
    if (status == OperationReadStatus::Reuse) { emit_err_lit(sink,"模块枚举编码错误：ir::ReuseResult"); return 1; }
    if (status == OperationReadStatus::Role) { emit_err_lit(sink,"模块枚举编码错误：ir::ReductionInputRole"); return 1; }
    if (status == OperationReadStatus::Division) { emit_err_lit(sink,"模块枚举编码错误：ir::IntegerDivisionOp"); return 1; }
    if (status == OperationReadStatus::Partition) { emit_err_lit(sink,"模块枚举编码错误：ir::ReductionPartition"); return 1; }
    if (status == OperationReadStatus::Uniform) { emit_err_lit(sink,"模块枚举编码错误：ir::ReductionUniformOperation"); return 1; }
    emit_err_lit(sink,"模块枚举编码错误：ir::IntegerKnownValueBasis");
    return 1;
}

u32 write_abi_read_error(AbiReadStatus status,SourceFactStatus source_status,OperationReadStatus origin_status,ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    if (status == AbiReadStatus::Ready) { return 0; }
    if (status == AbiReadStatus::Utf8) { return 2; }
    if (status == AbiReadStatus::Source) { return write_source_fact_error(source_status,sink); }
    if (status == AbiReadStatus::Origin) { return write_operation_read_error(origin_status,source_status,sink); }
    if (status == AbiReadStatus::Truncated) { emit_err_lit(sink,"模块接口被截断"); return 1; }
    if (status == AbiReadStatus::Overflow) { emit_err_lit(sink,"模块接口长度溢出"); return 1; }
    if (status == AbiReadStatus::Boolean) { emit_err_lit(sink,"模块布尔值编码错误"); return 1; }
    if (status == AbiReadStatus::Kind) { emit_err_lit(sink,"模块枚举编码错误：AbiRangeKind<O,P>"); return 1; }
    if (status == AbiReadStatus::Parameter) { emit_err_lit(sink,"模块枚举编码错误：Parameter"); return 1; }
    if (status == AbiReadStatus::Part) { emit_err_lit(sink,"模块枚举编码错误：crate::native::ParallelRangePart"); return 1; }
    if (status == AbiReadStatus::Collective) { emit_err_lit(sink,"模块枚举编码错误：crate::native::TileCollectivePart"); return 1; }
    if (status == AbiReadStatus::TileOperation) { emit_err_lit(sink,"模块枚举编码错误：ir::TileOp"); return 1; }
    emit_err_lit(sink,"模块枚举编码错误：ir::Scalar");
    return 1;
}

extern "C" u32 write_saved_source_error(SavedSourceError error,EncodedBytes memory_message,ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    SavedSourceStatus status = error.status;
    if (status == SavedSourceStatus::Ready) { return 0; }
    if (status == SavedSourceStatus::Abi) {
        return write_abi_read_error(error.abi_status,error.source_status,error.origin_status,sink);
    }
    if (status == SavedSourceStatus::Operations) {
        return write_operation_read_error(error.origin_status,error.source_status,sink);
    }
    if (status == SavedSourceStatus::Memory) {
        sink.append(sink.context,memory_message.data,memory_message.length);
        return 1;
    }
    if (status == SavedSourceStatus::Truncated) { emit_err_lit(sink,"模块接口被截断"); return 1; }
    if (status == SavedSourceStatus::Overflow) { emit_err_lit(sink,"模块接口长度溢出"); return 1; }
    if (status == SavedSourceStatus::Boolean) { emit_err_lit(sink,"模块布尔值编码错误"); return 1; }
    if (status == SavedSourceStatus::TailKind) { emit_err_lit(sink,"模块枚举编码错误：RegionKind"); return 1; }
    if (status == SavedSourceStatus::LayoutKind) { emit_err_lit(sink,"模块枚举编码错误：Layout<S>"); return 1; }
    if (status == SavedSourceStatus::Scalar) { emit_err_lit(sink,"模块枚举编码错误：ir::Scalar"); return 1; }
    if (status == SavedSourceStatus::AbiBounds) { emit_err_lit(sink,"CPU ABI range is outside its original main function"); return 1; }
    if (status == SavedSourceStatus::OperationBounds) { emit_err_lit(sink,"CPU operation range is outside its original main function"); return 1; }
    if (status == SavedSourceStatus::ReferenceTarget) { emit_err_lit(sink,"CPU tail reference target is outside its code image"); return 1; }
    if (status == SavedSourceStatus::ReferenceField) { emit_err_lit(sink,"CPU tail reference field is outside its code image"); return 1; }
    emit_err_lit(sink,"CPU tail reference does not match its original rel32 field");
    return 1;
}
