module bootstrap.cpu_observation;
import bootstrap.build_digest;

const u64 CPU_OBSERVATION_FORMAT = 0x0000000752434c42u64;

address at(address bytes,u64 offset) on cpu {
    return unsafe_address(address_bits(bytes)+offset);
}

RangeStatus check_tails(RangeCode code,EncodedBytes tails) on cpu {
    let result=cpu_observation_tails(code.length,code.function_end,tails);
    if(result==ObservationTails::Function){return RangeStatus::Function;}
    if(result==ObservationTails::Region){return RangeStatus::Region;}
    if(result==ObservationTails::Coverage){return RangeStatus::Coverage;}
    return RangeStatus::Ready;
}

extern "C" RangeStatus capture_cpu_ranges(RangeWriter writer) on cpu
    requires nonzero(writer.sink.append) requires nonzero(writer.next)
    requires nonzero(writer.write_source) requires nonzero(writer.patch) {
    let header=array<u64,2>(CPU_OBSERVATION_FORMAT,0u64);
    writer.sink.append(writer.sink.context,address_of(header[0]),16u64);
    u64 count=0u64;
    RangeCode code=writer.next(writer.sink.context);
    while(code.kind!=RangeKind::End){
        if(code.kind==RangeKind::Missing){return RangeStatus::MissingTail;}
        let status=check_tails(code,code.tails);
        if(status!=RangeStatus::Ready){return status;}
        array<u8,32> identity;
        let output=address_of(identity[0]);
        sha256(code.encoded.data,code.encoded.length,output);
        writer.sink.append(writer.sink.context,output,32u64);
        let tail_count=code.tails.length;
        writer.sink.append(writer.sink.context,address_of(tail_count),8u64);
        u64 index=0u64;
        while(index<tail_count){
            let tail=unsafe_position<NativeTailRegion>(at(code.tails.data,index*size_of<NativeTailRegion>()));
            let end=tail.end;
            let kind=u32(tail.kind);
            writer.sink.append(writer.sink.context,address_of(end),8u64);
            writer.sink.append(writer.sink.context,address_of(kind),4u64);
            index+=1u64;
        }
        writer.write_source(writer.sink.context);
        count+=1u64;
        code=writer.next(writer.sink.context);
    }
    if(count==0u64){return RangeStatus::NoImages;}
    writer.patch(writer.sink.context,8u64,address_of(count),8u64);
    return RangeStatus::Ready;
}

struct RangeCursor { EncodedBytes bytes; u64 used; };

address take(inout RangeCursor cursor,u64 width) on cpu {
    if(width>cursor.bytes.length-cursor.used){return address();}
    let start=at(cursor.bytes.data,cursor.used);
    cursor.used+=width;
    return start;
}

u64 word<const N:u32 in {4,8}>(address input) on cpu {
    u64 value=0u64;
    for(i in 0..N){
        value|=u64(unsafe_position<u8>(at(input,u64(i))))<<(u64(i)*8u64);
    }
    return value;
}

RangeStatus read_row(inout RangeCursor cursor,RangeReader reader) on cpu
    requires nonzero(reader.start_row) requires nonzero(reader.append_tail) requires nonzero(reader.read_source) {
    let id=take(cursor,32u64);
    let width=take(cursor,8u64);
    if(id==address()||width==address()){return RangeStatus::Truncated;}
    reader.start_row(reader.context,id);
    let count=word<8>(width);
    u64 index=0u64;
    while(index<count){
        let end=take(cursor,8u64);
        let kind=take(cursor,4u64);
        if(end==address()||kind==address()){return RangeStatus::Truncated;}
        let selected=word<4>(kind);
        NativeTailKind tail;
        if(selected==0u64){tail=NativeTailKind::StackProbe;}
        else if(selected==1u64){tail=NativeTailKind::Alignment;}
        else if(selected==2u64){tail=NativeTailKind::Literal;}
        else{return RangeStatus::BadTailKind;}
        reader.append_tail(reader.context,word<8>(end),tail);
        index+=1u64;
    }
    if(!reader.read_source(reader.context,cursor.bytes,address_of(cursor.used))){return RangeStatus::TypedError;}
    return RangeStatus::Ready;
}

bool same_identity(EncodedBytes code,address identity) on cpu {
    array<u8,32> digest;
    let output=address_of(digest[0]);
    sha256(code.data,code.length,output);
    for(i in 0..32){
        if(unsafe_position<u8>(at(output,u64(i)))!=unsafe_position<u8>(at(identity,u64(i)))){return false;}
    }
    return true;
}

extern "C" RangeStatus restore_cpu_ranges(EncodedBytes bytes,u64 images,RangeReader reader) on cpu
    requires nonzero(reader.start_row) requires nonzero(reader.append_tail) requires nonzero(reader.read_source)
    requires nonzero(reader.code) requires nonzero(reader.saved)
    requires nonzero(reader.validate_source) requires nonzero(reader.apply) {
    if(bytes.length<8u64||word<8>(bytes.data)!=CPU_OBSERVATION_FORMAT){return RangeStatus::Unrecognized;}
    RangeCursor cursor=RangeCursor(bytes,8u64);
    let width=take(cursor,8u64);
    if(width==address()){return RangeStatus::Truncated;}
    let count=word<8>(width);
    u64 index=0u64;
    while(index<count){
        let status=read_row(cursor,reader);
        if(status!=RangeStatus::Ready){return status;}
        index+=1u64;
    }
    if(cursor.used!=bytes.length){return RangeStatus::Extra;}
    if(images==0u64){return RangeStatus::NoImages;}
    if(images!=count){return RangeStatus::CountMismatch;}
    index=0u64;
    while(index<images){
        let code=reader.code(reader.context,index);
        let saved=reader.saved(reader.context,index);
        if(!same_identity(code.encoded,saved.identity)){return RangeStatus::Identity;}
        let status=check_tails(code,saved.tails);
        if(status!=RangeStatus::Ready){return status;}
        if(!reader.validate_source(reader.context,index,code.function_end)){return RangeStatus::TypedError;}
        index+=1u64;
    }
    index=0u64;
    while(index<images){
        reader.apply(reader.context,index);
        index+=1u64;
    }
    return RangeStatus::Ready;
}
