module bootstrap.cpu_observation;
import bootstrap.build_digest;
import bootstrap.source_observation_read;
import bootstrap.operation_observation_read;
import blink.windows.memory;

const u64 CPU_OBSERVATION_FORMAT = 0x0000000752434c42u64;

address alloc_table(u64 count,u64 bytes) on cpu {
    if(count==0u64){return address();}
    if(bytes!=0u64&&count>0xffffffffffffffffu64/bytes){return address();}
    return HeapAlloc(GetProcessHeap(),8,count*bytes);
}

void release_table(address allocation) on cpu {
    if(allocation!=address()){HeapFree(GetProcessHeap(),0,allocation);}
}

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

struct CpuSavedRow {
    address identity;
    EncodedBytes tails;
    SavedTailReferences references;
    SavedSourceView sources;
    u64 abi_largest_end;
    u64 op_largest_end;
    u32 abi_reversed;
    u32 op_reversed;
};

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

SavedSourceError empty_source_error(SavedSourceStatus reason) on cpu {
    return SavedSourceError(EncodedBytes(address(),0u64),reason,
        AbiReadStatus::Ready,SourceFactStatus::Ready,OperationReadStatus::Ready);
}

RestoreResult status_result(RangeStatus status) on cpu {
    return RestoreResult(empty_source_error(SavedSourceStatus::Ready),status);
}

RestoreResult source_result(SavedSourceError error) on cpu {
    return RestoreResult(error,RangeStatus::SourceError);
}

void free_saved_rows(address rows,u64 count) on cpu {
    u64 i=0u64;
    while(i<count){
        let row=unsafe_position<CpuSavedRow>(at(rows,i*size_of<CpuSavedRow>()));
        release_table(row.tails.data);
        free_saved_references(row.references);
        i+=1u64;
    }
    release_table(rows);
}

RestoreResult read_row(inout RangeCursor cursor,address slot) on cpu {
    let id=take(cursor,32u64);
    if(id==address()){return status_result(RangeStatus::Truncated);}
    let tails=read_saved_tails(cursor.bytes,cursor.used);
    if(tails.status!=SavedSourceStatus::Ready){
        if(tails.status==SavedSourceStatus::TailKind){return status_result(RangeStatus::BadTailKind);}
        if(tails.status==SavedSourceStatus::Memory){return status_result(RangeStatus::Memory);}
        return status_result(RangeStatus::Truncated);
    }
    cursor.used=tails.end;
    let refs=read_saved_references(cursor.bytes,cursor.used);
    if(refs.status!=SavedSourceStatus::Ready){
        release_table(tails.tails.data);
        if(refs.status==SavedSourceStatus::Memory){return status_result(RangeStatus::Memory);}
        return source_result(empty_source_error(refs.status));
    }
    cursor.used=refs.end;
    let sources=read_saved_sources(cursor.bytes,cursor.used);
    if(sources.error.status!=SavedSourceStatus::Ready){
        release_table(tails.tails.data);
        free_saved_references(refs.references);
        return source_result(sources.error);
    }
    cursor.used=sources.end;
    unsafe_position<CpuSavedRow>(slot)=CpuSavedRow(id,tails.tails,refs.references,sources.sources,
        sources.abi_largest_end,sources.op_largest_end,sources.abi_reversed,sources.op_reversed);
    return status_result(RangeStatus::Ready);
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

extern "C" RestoreResult restore_cpu_ranges(EncodedBytes bytes,u64 images,RangeReader reader) on cpu
    requires nonzero(reader.code) requires nonzero(reader.apply) {
    if(bytes.length<8u64||word<8>(bytes.data)!=CPU_OBSERVATION_FORMAT){return status_result(RangeStatus::Unrecognized);}
    RangeCursor cursor=RangeCursor(bytes,8u64);
    let width=take(cursor,8u64);
    if(width==address()){return status_result(RangeStatus::Truncated);}
    let count=word<8>(width);
    let max_rows=(bytes.length-cursor.used)/43u64;
    let cap=count<max_rows ? count : max_rows;
    address rows=cap==0u64 ? address() : alloc_table(cap,size_of<CpuSavedRow>());
    if(cap!=0u64&&rows==address()){return status_result(RangeStatus::Memory);}
    u64 index=0u64;
    while(index<count){
        let empty=EncodedBytes(address(),0u64);
        CpuSavedRow scratch=CpuSavedRow(address(),empty,SavedTailReferences(empty,0),
            SavedSourceView(empty,empty),0u64,0u64,0,0);
        let in_table=index<cap;
        let slot=in_table ? at(rows,index*size_of<CpuSavedRow>()) : address_of(scratch);
        let step=read_row(cursor,slot);
        if(step.status!=RangeStatus::Ready){
            free_saved_rows(rows,index);
            return step;
        }
        if(!in_table){
            release_table(scratch.tails.data);
            free_saved_references(scratch.references);
            free_saved_rows(rows,index);
            return status_result(RangeStatus::Truncated);
        }
        index+=1u64;
    }
    if(cursor.used!=bytes.length){
        free_saved_rows(rows,count);
        return status_result(RangeStatus::Extra);
    }
    if(images==0u64){
        free_saved_rows(rows,count);
        return status_result(RangeStatus::NoImages);
    }
    if(images!=count){
        free_saved_rows(rows,count);
        return status_result(RangeStatus::CountMismatch);
    }
    index=0u64;
    while(index<images){
        let code=reader.code(reader.context,index);
        let row=unsafe_position<CpuSavedRow>(at(rows,index*size_of<CpuSavedRow>()));
        if(!same_identity(code.encoded,row.identity)){
            free_saved_rows(rows,count);
            return status_result(RangeStatus::Identity);
        }
        let tstatus=check_tails(code,row.tails);
        if(tstatus!=RangeStatus::Ready){
            free_saved_rows(rows,count);
            return status_result(tstatus);
        }
        let vstatus=verify_saved_function_facts(code.raw,code.function_end,row.references,
            row.abi_largest_end,row.abi_reversed,row.op_largest_end,row.op_reversed);
        if(vstatus!=SavedSourceStatus::Ready){
            free_saved_rows(rows,count);
            return source_result(empty_source_error(vstatus));
        }
        index+=1u64;
    }
    index=0u64;
    while(index<images){
        let row=unsafe_position<CpuSavedRow>(at(rows,index*size_of<CpuSavedRow>()));
        reader.apply(reader.context,index,RestoredRange(row.tails,row.references,row.sources));
        index+=1u64;
    }
    free_saved_rows(rows,count);
    return status_result(RangeStatus::Ready);
}
