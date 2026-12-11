module bootstrap.cpu_observation;
import bootstrap.build_digest;
import bootstrap.source_observation_read;
import bootstrap.operation_observation_read;
import codec.native_code_store;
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

RangeStatus check_tails(u64 length,u64 function_end,EncodedBytes tails) on cpu {
    let result=cpu_observation_tails(length,function_end,tails);
    if(result==ObservationTails::Function){return RangeStatus::Function;}
    if(result==ObservationTails::Region){return RangeStatus::Region;}
    if(result==ObservationTails::Coverage){return RangeStatus::Coverage;}
    return RangeStatus::Ready;
}

extern "C" RangeStatus capture_cpu_ranges(address handles, u64 count, ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    if(count==0u64){return RangeStatus::NoImages;}
    let header=array<u64,2>(CPU_OBSERVATION_FORMAT,count);
    sink.append(sink.context,address_of(header[0]),16u64);
    u64 index=0u64;
    while(index<count){
        address handle=unsafe_position<address>(at(handles,index*size_of<address>()));
        NcSummary s=native_code_summary(handle);
        if(s.has_tails==0){return RangeStatus::MissingTail;}
        let tails=EncodedBytes(s.tails.data,s.tails.length);
        let status=check_tails(s.bytes.length,s.function_end,tails);
        if(status!=RangeStatus::Ready){return status;}
        NcBytes encoded=native_code_encode_bytes(handle);
        array<u8,32> identity;
        let output=address_of(identity[0]);
        sha256(encoded.data,encoded.length,output);
        native_code_free_bytes(encoded.data);
        sink.append(sink.context,output,32u64);
        let tail_count=s.tails.length;
        sink.append(sink.context,address_of(tail_count),8u64);
        u64 ti=0u64;
        while(ti<tail_count){
            let tail=unsafe_position<NativeTailRegion>(at(s.tails.data,ti*size_of<NativeTailRegion>()));
            let end=tail.end;
            let kind=u32(tail.kind);
            sink.append(sink.context,address_of(end),8u64);
            sink.append(sink.context,address_of(kind),4u64);
            ti+=1u64;
        }
        native_code_encode_tail_refs(handle,sink.context,sink.append);
        if(s.has_saved_sources!=0){
            native_code_encode_saved_sources(handle,sink.context,sink.append);
        }else{
            let zeros=array<u8,2>(u8(0),u8(0));
            sink.append(sink.context,address_of(zeros[0]),2u64);
        }
        index+=1u64;
    }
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

u64 read_word<const N:u32 in {4,8}>(address input) on cpu {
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

extern "C" RestoreResult restore_cpu_ranges(EncodedBytes bytes, address handles, u64 images) on cpu {
    if(bytes.length<8u64||read_word<8>(bytes.data)!=CPU_OBSERVATION_FORMAT){return status_result(RangeStatus::Unrecognized);}
    RangeCursor cursor=RangeCursor(bytes,8u64);
    let width=take(cursor,8u64);
    if(width==address()){return status_result(RangeStatus::Truncated);}
    let count=read_word<8>(width);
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
        address handle=unsafe_position<address>(at(handles,index*size_of<address>()));
        NcSummary s=native_code_summary(handle);
        let row=unsafe_position<CpuSavedRow>(at(rows,index*size_of<CpuSavedRow>()));
        NcBytes encoded=native_code_encode_bytes(handle);
        bool matched=same_identity(EncodedBytes(encoded.data,encoded.length),row.identity);
        native_code_free_bytes(encoded.data);
        if(!matched){
            free_saved_rows(rows,count);
            return status_result(RangeStatus::Identity);
        }
        let tstatus=check_tails(s.bytes.length,s.function_end,row.tails);
        if(tstatus!=RangeStatus::Ready){
            free_saved_rows(rows,count);
            return status_result(tstatus);
        }
        let vstatus=verify_saved_function_facts(EncodedBytes(s.bytes.data,s.bytes.length),s.function_end,row.references,
            row.abi_largest_end,row.abi_reversed,row.op_largest_end,row.op_reversed);
        if(vstatus!=SavedSourceStatus::Ready){
            free_saved_rows(rows,count);
            return source_result(empty_source_error(vstatus));
        }
        index+=1u64;
    }
    index=0u64;
    while(index<images){
        address handle=unsafe_position<address>(at(handles,index*size_of<address>()));
        let row=unsafe_position<CpuSavedRow>(at(rows,index*size_of<CpuSavedRow>()));
        native_code_apply_restored(handle,
            NcBytes(row.tails.data,row.tails.length),
            row.references.present,
            NcBytes(row.references.items.data,row.references.items.length),
            NcBytes(row.sources.abi.data,row.sources.abi.length),
            NcBytes(row.sources.operations.data,row.sources.operations.length));
        index+=1u64;
    }
    free_saved_rows(rows,count);
    return status_result(RangeStatus::Ready);
}

void cpu_err_lit<const N:u32>(ArtifactSink sink, read array<u8,N> bytes) on cpu requires nonzero(sink.append) {
    sink.append(sink.context, address_of(bytes[0]), u64(N));
}

extern "C" u32 write_cpu_range_error(RangeStatus status, SavedSourceError source, ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    if (status == RangeStatus::Ready) { return 0; }
    if (status == RangeStatus::SourceError) {
        array<u8,48> mem = "CPU observation working memory allocation failed";
        u32 kind = write_saved_source_error(source, EncodedBytes(address_of(mem[0]), 48u64), sink);
        return kind == 2 ? 3 : 2;
    }
    if (status == RangeStatus::Truncated) { cpu_err_lit(sink, "模块接口被截断"); return 2; }
    if (status == RangeStatus::Extra) { cpu_err_lit(sink, "模块接口有未消费内容"); return 2; }
    if (status == RangeStatus::BadTailKind) { cpu_err_lit(sink, "模块枚举编码错误：RegionKind"); return 2; }
    if (status == RangeStatus::Unrecognized) { cpu_err_lit(sink, "unsupported CPU range observation material"); return 1; }
    if (status == RangeStatus::NoImages) { cpu_err_lit(sink, "no CPU code images for CPU range observation material"); return 1; }
    if (status == RangeStatus::CountMismatch) { cpu_err_lit(sink, "CPU observation code count does not match"); return 1; }
    if (status == RangeStatus::MissingTail) { cpu_err_lit(sink, "CPU observation ranges were not retained"); return 1; }
    if (status == RangeStatus::Identity) { cpu_err_lit(sink, "CPU observation material does not match execution code"); return 1; }
    if (status == RangeStatus::Function) { cpu_err_lit(sink, "CPU main function is outside its code image"); return 1; }
    if (status == RangeStatus::Region) { cpu_err_lit(sink, "CPU observation range is outside or out of order in its code image"); return 1; }
    if (status == RangeStatus::Coverage) { cpu_err_lit(sink, "CPU observation ranges do not cover the complete code image"); return 1; }
    cpu_err_lit(sink, "CPU observation working memory allocation failed");
    return 1;
}
