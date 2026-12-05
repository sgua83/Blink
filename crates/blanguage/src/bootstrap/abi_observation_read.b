module bootstrap.abi_observation_read;
import bootstrap.source_observation;
import bootstrap.operation_observation;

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
