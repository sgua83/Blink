module bootstrap.coff_observation;
import bootstrap.build_digest;
import bootstrap.bindings;
import bootstrap.coff_format;
import bootstrap.coff_write;
import bootstrap.source_observation_read;
import bootstrap.operation_observation_read;
import bootstrap.host_file;
import blink.windows.coff;
import blink.windows.memory;
import blink.windows.native_rows;

const u64 COFF_OBSERVATION_FORMAT=0x0000000a46434c42u64;

address at(address bytes,u64 offset) on cpu {
    return unsafe_address(address_bits(bytes)+offset);
}

enum CoffPdataAddressKind:u32 { NoRelocation=0; RelocationType=1; SectionRelative=2; Resolved=3; };
enum CoffPdataRangeKind:u32 { Unresolved=0; CrossSection=1; Resolved=2; };
struct CoffPdataAddress {
    EncodedBytes name; u64 section; u64 offset; u64 relocation; u32 addend; CoffPdataAddressKind kind;
};
struct CoffObservationSymbol { EncodedBytes name; i64 section; u64 value; };
struct CoffLayoutRanges { u64 main_end; CoffMaterialStatus status; };
struct CoffQuerySelection { u64 number; u64 symbol; u64 value; CoffReportStatus status; };
struct CoffSavedSection {
    u64 section;
    address identity;
    EncodedBytes tails;
    SavedTailReferences references;
    SavedSourceView sources;
    u64 abi_largest_end;
    u64 op_largest_end;
    u32 abi_reversed;
    u32 op_reversed;
    CoffLayoutKind kind;
    u32 scalar;
};
struct CoffSavedTable { address rows; u64 count; };
struct CoffQueryInput { CoffObservationInput physical; CoffQuerySource source; EncodedBytes records; CoffSavedTable saved; };

address alloc_table(u64 count,u64 bytes) on cpu {
    if(count==0u64){return address();}
    if(bytes!=0u64&&count>0xffffffffffffffffu64/bytes){return address();}
    return HeapAlloc(GetProcessHeap(),8,count*bytes);
}

void release_table(address allocation) on cpu {
    if(allocation!=address()){HeapFree(GetProcessHeap(),0,allocation);}
}

struct CoffByteBuffer { address data; u64 length; u64 capacity; };

extern "C" void append_coff_bytes(address state,address data,u64 length) on cpu {
    if(length==0u64){return;}
    CoffByteBuffer buf=unsafe_position<CoffByteBuffer>(state);
    u64 needed=buf.length+length;
    if(needed<buf.length){abort_memory();}
    if(needed>buf.capacity){
        u64 next=buf.capacity==0u64 ? 4096u64 : buf.capacity;
        while(next<needed){
            if(next>0x7fffffffffffffffu64){abort_memory();}
            next*=2u64;
        }
        address grown=buf.data==address()
            ? HeapAlloc(GetProcessHeap(),4,next)
            : HeapReAlloc(GetProcessHeap(),4,buf.data,next);
        if(grown==address()){abort_memory();}
        buf.data=grown;
        buf.capacity=next;
    }
    u64 i=0u64;
    while(i<length){
        unsafe_position<u8>(at(buf.data,buf.length+i))=unsafe_position<u8>(at(data,i));
        i+=1u64;
    }
    buf.length=needed;
    unsafe_position<CoffByteBuffer>(state)=buf;
}

HostBytes finalize_coff_bytes(CoffByteBuffer buf,bool keep) on cpu {
    if(!keep){
        if(buf.data!=address()){HeapFree(GetProcessHeap(),0,buf.data);}
        return HostBytes(address(),0u64,HostReadError(0,0));
    }
    if(buf.data==address()){
        address empty_alloc=HeapAlloc(GetProcessHeap(),4,1u64);
        if(empty_alloc==address()){abort_memory();}
        return HostBytes(empty_alloc,0u64,HostReadError(0,0));
    }
    return HostBytes(buf.data,buf.length,HostReadError(0,0));
}

struct CoffObservationInput {
    ReadBytes artifact;
    ReadBytes headers;
    ReadSymbols symbols;
    address plan;
    address indices;
    address names;
    address zeros;
    EncodedBytes spans;
    u64 count;
    u64 pdata_count;
};
struct CoffObservationSection {
    EncodedBytes name;
    EncodedBytes bytes;
    EncodedBytes spans;
    u64 index;
    u64 length;
    u64 flags;
    u64 relocation_offset;
    u64 relocation_rows;
    u64 relocation_count;
    u64 zero_fill;
};
struct CoffObservationRelocation { u64 offset; u64 symbol; u64 kind; };
struct CoffObservationSpan { u64 section; u64 start; u64 end; u64 pdata_section; u64 record_offset; };
struct CoffPdataRecord { u64 section; u64 offset; array<CoffPdataAddress,3> addresses; CoffPdataRangeKind kind; };
struct CoffPdataRows { EncodedBytes records; EncodedBytes spans; };

EncodedBytes encoded(ReadBytes bytes) on cpu { return EncodedBytes(bytes.bytes,bytes.length); }

SavedSourceError empty_source_error(SavedSourceStatus status) on cpu {
    return SavedSourceError(EncodedBytes(address(),0u64),status,
        AbiReadStatus::Ready,SourceFactStatus::Ready,OperationReadStatus::Ready);
}

CoffReportResult outcome(CoffReportStatus status) on cpu {
    return CoffReportResult(empty_source_error(SavedSourceStatus::Ready),status,CoffMaterialStatus::Ready,0,CoffPdataStatus::Ready);
}
CoffReportResult utf8_error(EncodedBytes bad_text) on cpu {
    return CoffReportResult(SavedSourceError(bad_text,SavedSourceStatus::Ready,
        AbiReadStatus::Ready,SourceFactStatus::Ready,OperationReadStatus::Ready),
        CoffReportStatus::Utf8,CoffMaterialStatus::Ready,0,CoffPdataStatus::Ready);
}
CoffReportResult format_error(u32 error) on cpu {
    return CoffReportResult(empty_source_error(SavedSourceStatus::Ready),CoffReportStatus::Physical,CoffMaterialStatus::Ready,error,CoffPdataStatus::Ready);
}
CoffReportResult layout_error(CoffMaterialStatus error) on cpu {
    return CoffReportResult(empty_source_error(SavedSourceStatus::Ready),CoffReportStatus::Layout,error,0,CoffPdataStatus::Ready);
}
CoffReportResult source_layout_error(SavedSourceError error) on cpu {
    return CoffReportResult(error,CoffReportStatus::Layout,CoffMaterialStatus::Source,0,CoffPdataStatus::Ready);
}
CoffReportResult pdata_error(CoffPdataStatus error,EncodedBytes bad_text) on cpu {
    return CoffReportResult(SavedSourceError(bad_text,SavedSourceStatus::Ready,
        AbiReadStatus::Ready,SourceFactStatus::Ready,OperationReadStatus::Ready),
        CoffReportStatus::Pdata,CoffMaterialStatus::Ready,0,error);
}

CoffObservationInput empty_physical() on cpu {
    let none=ReadBytes(address(),0u64);
    return CoffObservationInput(none,none,ReadSymbols(none,0u64,0u64,0),address(),address(),address(),address(),
        EncodedBytes(address(),0u64),0u64,0u64);
}

u64 bound_span(EncodedBytes spans,u64 section) on cpu {
    u64 left=0u64;
    u64 right=spans.length;
    while(left<right){
        let middle=left+(right-left)/2u64;
        if(span(spans,middle).section<section){left=middle+1u64;}
        else{right=middle;}
    }
    return left;
}

EncodedBytes physical_spans(EncodedBytes spans,u64 section) on cpu {
    let begin=bound_span(spans,section);
    let end=bound_span(spans,section+1u64);
    return EncodedBytes(at(spans.data,begin*size_of<CoffObservationSpan>()),end-begin);
}

CoffObservationSection physical_section(read CoffObservationInput input,u64 index) on cpu {
    let spans=physical_spans(input.spans,index);
    if(input.plan==address()){
        let row=blink.windows.coff::section(input.artifact,input.headers,index);
        let table=relocations(input.artifact,row.relocations,row.relocation_count,row.flags);
        return CoffObservationSection(encoded(row.name),encoded(row.bytes),spans,index,row.bytes.length,row.flags,
            row.relocations,table.offset,table.count,row.zero_fill);
    }
    let plan=unsafe_position<CoffPlan>(input.plan);
    let row=section_at(plan.input.sections,index);
    let length=row.offset==0u64 ? 0u64 : row.byte_length;
    let body=row.uninitialized!=0u64 ? input.zeros : row.body;
    let bytes=EncodedBytes(body,length);
    return CoffObservationSection(EncodedBytes(row.name,row.name_length),bytes,spans,index,length,row.flags,
        row.relocation_offset,row.relocation_offset,row.relocation_count,row.offset==0u64 ? row.byte_length : 0u64);
}

CoffObservationRelocation physical_relocation(read CoffObservationInput input,CoffObservationSection section,u64 index) on cpu {
    if(input.plan==address()){
        let row=relocation(input.artifact,section.relocation_rows,index);
        return CoffObservationRelocation(row.offset,row.symbol,row.kind);
    }
    let plan=unsafe_position<CoffPlan>(input.plan);
    let physical=section_at(plan.input.sections,section.index);
    let row=relocation_at(plan.binding.read_relocation,physical.relocations,index);
    let forest=BindingForest(plan.binding.nodes,0u64,plan.binding.names_root,plan.binding.imports_root);
    return CoffObservationRelocation(row.offset,bound_symbol(forest,plan.binding.sections,row),u64(row.kind));
}

CoffObservationSymbol physical_symbol(read CoffObservationInput input,u64 index) on cpu {
    if(input.plan==address()){
        let row=blink.windows.coff::symbol(input.artifact,input.symbols,index);
        return CoffObservationSymbol(encoded(row.name),row.section,row.value);
    }
    let plan=unsafe_position<CoffPlan>(input.plan);
    let primary=unsafe_position<u32>(at(input.indices,index*4u64));
    let row=symbol_at(plan.input,u64(primary));
    if(row.generated!=0u64){
        write_generated_name(plan.binding,row.generated,row.source,input.names);
        return CoffObservationSymbol(EncodedBytes(input.names,row.name_length),i64(row.section),row.value);
    }
    return CoffObservationSymbol(EncodedBytes(row.name,row.name_length),i64(row.section),row.value);
}

CoffReportResult validate_file(inout CoffObservationInput input) on cpu {
    let header=blink.windows.coff::headers(input.artifact);
    if(header.error!=0){return format_error(header.error);}
    input.headers=header.bytes;
    input.count=header.bytes.length/40u64;
    input.symbols=blink.windows.coff::symbols(input.artifact);
    if(input.symbols.error!=0){return format_error(input.symbols.error);}
    let words=(input.symbols.count+7u64)/8u64;
    let primary=alloc_table(words,1u64);
    if(words!=0u64&&primary==address()){return outcome(CoffReportStatus::Memory);}
    let result=validate_tables(input,primary);
    release_table(primary);
    return result;
}

CoffReportResult validate_tables(inout CoffObservationInput input,address primary) on cpu {
    u64 index=0u64;
    while(index<input.symbols.count){
        let row=blink.windows.coff::symbol(input.artifact,input.symbols,index);
        if(row.error!=0){return format_error(row.error);}
        let word=at(primary,index/8u64);
        unsafe_position<u8>(word)=unsafe_position<u8>(word)|u8(1u64<<(index%8u64));
        index=row.next;
    }
    index=0u64;
    while(index<input.count){
        let section=blink.windows.coff::section(input.artifact,input.headers,index);
        if(section.error!=0){return format_error(section.error);}
        let rows=relocations(input.artifact,section.relocations,section.relocation_count,section.flags);
        if(rows.error!=0){return format_error(rows.error);}
        u64 i=0u64;
        while(i<rows.count){
            let row=relocation(input.artifact,rows.offset,i);
            if(row.error!=0){return format_error(row.error);}
            if(row.symbol>=input.symbols.count||
                (unsafe_position<u8>(at(primary,row.symbol/8u64))&u8(1u64<<(row.symbol%8u64)))==u8(0)){
                return outcome(CoffReportStatus::Primary);
            }
            i+=1u64;
        }
        if(pdata_name(encoded(section.name))){input.pdata_count+=section.bytes.length/12u64;}
        index+=1u64;
    }
    return outcome(CoffReportStatus::Ready);
}

bool prepare_plan(inout CoffObservationInput input) on cpu {
    let plan=unsafe_position<CoffPlan>(input.plan);
    input.count=plan.input.section_count;
    u64 index=0u64;
    u64 zeros=0u64;
    while(index<input.count){
        let section=section_at(plan.input.sections,index);
        if(section.offset!=0u64){
            let pdata=pdata_name(EncodedBytes(section.name,section.name_length));
            if(pdata){input.pdata_count+=section.byte_length/12u64;}
            if(section.uninitialized!=0u64&&(pdata||(section.flags&32u64)!=0u64)){
                zeros=max(zeros,section.byte_length);
            }
        }
        index+=1u64;
    }
    u64 longest=0u64;
    index=0u64;
    while(index<plan.input.symbol_count){
        let row=symbol_at(plan.input,index);
        if(row.generated!=0u64){longest=max(longest,row.name_length);}
        index+=1u64;
    }
    input.indices=alloc_table(plan.layout.symbol_count,4u64);
    input.names=alloc_table(longest,1u64);
    input.zeros=alloc_table(zeros,1u64);
    if((plan.layout.symbol_count!=0u64&&input.indices==address())||
        (longest!=0u64&&input.names==address())||(zeros!=0u64&&input.zeros==address())){return false;}
    index=0u64;
    u64 physical=0u64;
    while(index<plan.input.symbol_count){
        let row=symbol_at(plan.input,index);
        unsafe_position<u32>(at(input.indices,physical*4u64))=u32(index);
        physical+=1u64+row.auxiliary;
        index+=1u64;
    }
    return true;
}

bool span_before(CoffObservationSpan a,CoffObservationSpan b,bool by_origin) on cpu {
    if(a.section!=b.section){return a.section<b.section;}
    if(!by_origin){
        if(a.start!=b.start){return a.start<b.start;}
        if(a.end!=b.end){return a.end<b.end;}
    }
    if(a.pdata_section!=b.pdata_section){return a.pdata_section<b.pdata_section;}
    return a.record_offset<b.record_offset;
}

void sift_down_span(address data,u64 start,u64 end,bool by_origin) on cpu {
    let stride=size_of<CoffObservationSpan>();
    u64 root=start;
    while(root*2u64+1u64<end){
        u64 child=root*2u64+1u64;
        u64 swap=root;
        if(span_before(unsafe_position<CoffObservationSpan>(at(data,swap*stride)),
            unsafe_position<CoffObservationSpan>(at(data,child*stride)),by_origin)){swap=child;}
        if(child+1u64<end&&span_before(unsafe_position<CoffObservationSpan>(at(data,swap*stride)),
            unsafe_position<CoffObservationSpan>(at(data,(child+1u64)*stride)),by_origin)){swap=child+1u64;}
        if(swap==root){return;}
        let tmp=unsafe_position<CoffObservationSpan>(at(data,root*stride));
        unsafe_position<CoffObservationSpan>(at(data,root*stride))=unsafe_position<CoffObservationSpan>(at(data,swap*stride));
        unsafe_position<CoffObservationSpan>(at(data,swap*stride))=tmp;
        root=swap;
    }
}

void sort_observation_spans(address data,u64 count,bool by_origin) on cpu {
    if(count<=1u64){return;}
    let stride=size_of<CoffObservationSpan>();
    u64 start=count/2u64;
    while(start>0u64){
        start-=1u64;
        sift_down_span(data,start,count,by_origin);
    }
    u64 end=count;
    while(end>1u64){
        end-=1u64;
        let tmp=unsafe_position<CoffObservationSpan>(at(data,end*stride));
        unsafe_position<CoffObservationSpan>(at(data,end*stride))=unsafe_position<CoffObservationSpan>(at(data,0u64));
        unsafe_position<CoffObservationSpan>(at(data,0u64))=tmp;
        sift_down_span(data,0u64,end,by_origin);
    }
}

CoffPdataRows reserve_pdata(u64 count,bool report) on cpu {
    let records=report ? alloc_table(count,size_of<CoffPdataRecord>()) : address();
    return CoffPdataRows(EncodedBytes(records,0u64),EncodedBytes(alloc_table(count,size_of<CoffObservationSpan>()),0u64));
}

void record_pdata(inout CoffPdataRows rows,u64 section,u64 offset,CoffPdataAddress first,CoffPdataAddress last,
    CoffPdataAddress unwind,CoffPdataRangeKind kind) on cpu {
    if(rows.records.data!=address()){
        let record=CoffPdataRecord(section,offset,array<CoffPdataAddress,3>(first,last,unwind),kind);
        unsafe_position<CoffPdataRecord>(at(rows.records.data,rows.records.length*size_of<CoffPdataRecord>()))=record;
        rows.records.length+=1u64;
    }
    if(kind==CoffPdataRangeKind::Resolved){
        let range=CoffObservationSpan(first.section,first.offset,last.offset,section,offset);
        unsafe_position<CoffObservationSpan>(at(rows.spans.data,rows.spans.length*size_of<CoffObservationSpan>()))=range;
        rows.spans.length+=1u64;
    }
}

CoffObservationSpan span(EncodedBytes spans,u64 offset) on cpu {
    return unsafe_position<CoffObservationSpan>(at(spans.data,offset*size_of<CoffObservationSpan>()));
}

void field_u64(inout DigestState state,u64 value) on cpu {
    digest_field(state,DigestField(address_of(value),8u64));
}

void identify(CoffObservationSection section,read CoffObservationInput input,address output) on cpu {
    DigestState digest=sha256_start();
    digest_field(digest,DigestField(section.bytes.data,section.bytes.length));
    field_u64(digest,section.flags);
    field_u64(digest,section.relocation_count);
    u64 index=0u64;
    while(index<section.relocation_count){
        let row=physical_relocation(input,section,index);
        let symbol=physical_symbol(input,row.symbol);
        field_u64(digest,row.offset);
        field_u64(digest,row.kind);
        digest_field(digest,DigestField(symbol.name.data,symbol.name.length));
        let number=symbol.section;
        digest_field(digest,DigestField(address_of(number),8u64));
        field_u64(digest,symbol.value);
        index+=1u64;
    }
    field_u64(digest,section.spans.length);
    index=0u64;
    while(index<section.spans.length){
        let row=span(section.spans,index);
        field_u64(digest,row.start);
        field_u64(digest,row.end);
        index+=1u64;
    }
    sha256_finish(digest,output);
}

CoffLayoutRanges coff_layout_ranges(CoffObservationLayout layout,u64 length,EncodedBytes spans) on cpu {
    if(layout.kind==CoffLayoutKind::Missing){return CoffLayoutRanges(0u64,CoffMaterialStatus::MissingLayout);}
    if(layout.kind!=CoffLayoutKind::Function){return CoffLayoutRanges(length,CoffMaterialStatus::Ready);}
    u64 index=0u64;
    u64 main=0u64;
    bool found=false;
    while(index<spans.length){
        let row=span(spans,index);
        if(row.start==0u64){
            if(found&&row.end!=main){return CoffLayoutRanges(0u64,CoffMaterialStatus::AmbiguousMain);}
            main=row.end;
            found=true;
        }
        index+=1u64;
    }
    if(!found){return CoffLayoutRanges(0u64,CoffMaterialStatus::MissingMain);}
    u64 end=main;
    index=0u64;
    while(index<layout.tails.length){
        let tail=unsafe_position<NativeTailRegion>(at(layout.tails.data,index*size_of<NativeTailRegion>()));
        if(tail.end<end||tail.end>length){return CoffLayoutRanges(main,CoffMaterialStatus::Tail);}
        end=tail.end;
        index+=1u64;
    }
    if(end!=length){return CoffLayoutRanges(main,CoffMaterialStatus::Coverage);}
    return CoffLayoutRanges(main,CoffMaterialStatus::Ready);
}

void encode_capture_layout(CoffObservationLayout layout,EncodedBytes references,address sources,u32 scalar,
    CoffObservationWriter writer,cfn<EncodedBytes,address,u64,address> reference,ArtifactSink output) on cpu
    requires nonzero(reference) requires nonzero(writer.encode_sources) requires nonzero(output.append) {
    let kind=u32(layout.kind);
    output.append(output.context,address_of(kind),4u64);
    if(layout.kind==CoffLayoutKind::Print){
        output.append(output.context,address_of(scalar),4u64);
    }
    if(layout.kind==CoffLayoutKind::Function){
        let tails=layout.tails;
        let count=tails.length;
        output.append(output.context,address_of(count),8u64);
        u64 index=0u64;
        while(index<count){
            let tail=unsafe_position<NativeTailRegion>(at(tails.data,index*size_of<NativeTailRegion>()));
            let end=tail.end;
            let tail_kind=u32(tail.kind);
            output.append(output.context,address_of(end),8u64);
            output.append(output.context,address_of(tail_kind),4u64);
            index+=1u64;
        }
        let has_references=references.data!=address();
        let present=has_references ? u8(1) : u8(0);
        output.append(output.context,address_of(present),1u64);
        if(has_references){
            let reference_count=references.length;
            output.append(output.context,address_of(reference_count),8u64);
            index=0u64;
            while(index<reference_count){
                u64 target=0u64;
                let row=reference(references.data,index,address_of(target));
                let fields=row.length;
                output.append(output.context,address_of(target),8u64);
                output.append(output.context,address_of(fields),8u64);
                if(fields!=0u64){output.append(output.context,row.data,fields*8u64);}
                index+=1u64;
            }
        }
        writer.encode_sources(writer.context,sources,output);
    }
}

CoffMaterialStatus write_material(read CoffObservationInput input,CoffObservationWriter writer,
    cfn<EncodedBytes,address,u64,address> reference,ArtifactSink output) on cpu
    requires nonzero(writer.layout)
    requires nonzero(reference) requires nonzero(writer.encode_sources) requires nonzero(output.append) {
    u64 count=0u64;
    u64 index=0u64;
    while(index<input.count){
        let section=physical_section(input,index);
        if((section.flags&32u64)!=0u64){count+=1u64;}
        index+=1u64;
    }
    let header=array<u64,2>(COFF_OBSERVATION_FORMAT,count);
    output.append(output.context,address_of(header[0]),16u64);
    index=0u64;
    while(index<input.count){
        let section=physical_section(input,index);
        if((section.flags&32u64)!=0u64){
            EncodedBytes references=EncodedBytes(address(),0u64);
            address sources=address();
            u32 scalar=0;
            let layout=writer.layout(writer.context,index,address_of(references),address_of(sources),address_of(scalar));
            let ranges=coff_layout_ranges(layout,section.length,section.spans);
            if(ranges.status!=CoffMaterialStatus::Ready){return ranges.status;}
            let number=index+1u64;
            output.append(output.context,address_of(number),8u64);
            array<u8,32> identity;
            let raw=address_of(identity[0]);
            identify(section,input,raw);
            output.append(output.context,raw,32u64);
            encode_capture_layout(layout,references,sources,scalar,writer,reference,output);
        }
        index+=1u64;
    }
    return CoffMaterialStatus::Ready;
}

struct MaterialCursor { EncodedBytes bytes; u64 used; };

address take(inout MaterialCursor cursor,u64 width) on cpu {
    if(width>cursor.bytes.length-cursor.used){return address();}
    let start=at(cursor.bytes.data,cursor.used);
    cursor.used+=width;
    return start;
}

u64 word(address input) on cpu {
    u64 value=0u64;
    for(i in 0..8){
        value|=u64(unsafe_position<u8>(at(input,u64(i))))<<(u64(i)*8u64);
    }
    return value;
}

u32 word4(address input) on cpu {
    u32 value=0;
    for(i in 0..4){
        value|=u32(unsafe_position<u8>(at(input,u64(i))))<<(i*8);
    }
    return value;
}

bool matches_identity(CoffObservationSection section,read CoffObservationInput input,address expected) on cpu {
    array<u8,32> identity;
    let raw=address_of(identity[0]);
    identify(section,input,raw);
    for(i in 0..32){
        if(unsafe_position<u8>(at(raw,u64(i)))!=unsafe_position<u8>(at(expected,u64(i)))){return false;}
    }
    return true;
}

CoffSavedSection missing_saved_section() on cpu {
    let empty=EncodedBytes(address(),0u64);
    return CoffSavedSection(0u64,address(),empty,SavedTailReferences(empty,0),SavedSourceView(empty,empty),
        0u64,0u64,0,0,CoffLayoutKind::Missing,0);
}

void free_saved_table(CoffSavedTable table) on cpu {
    u64 i=0u64;
    while(i<table.count){
        let row=unsafe_position<CoffSavedSection>(at(table.rows,i*size_of<CoffSavedSection>()));
        release_table(row.tails.data);
        free_saved_references(row.references);
        i+=1u64;
    }
    release_table(table.rows);
}

CoffReportResult decode_saved_section(inout MaterialCursor cursor,u64 section,address identity,address slot) on cpu {
    let tag_bytes=take(cursor,4u64);
    if(tag_bytes==address()){return source_layout_error(empty_source_error(SavedSourceStatus::Truncated));}
    let tag=word4(tag_bytes);
    CoffSavedSection row=missing_saved_section();
    row.section=section;
    row.identity=identity;
    if(tag==0){
        row.kind=CoffLayoutKind::Function;
        let tails=read_saved_tails(cursor.bytes,cursor.used);
        if(tails.status!=SavedSourceStatus::Ready){return source_layout_error(empty_source_error(tails.status));}
        cursor.used=tails.end;
        let refs=read_saved_references(cursor.bytes,cursor.used);
        if(refs.status!=SavedSourceStatus::Ready){
            release_table(tails.tails.data);
            return source_layout_error(empty_source_error(refs.status));
        }
        cursor.used=refs.end;
        let sources=read_saved_sources(cursor.bytes,cursor.used);
        if(sources.error.status!=SavedSourceStatus::Ready){
            release_table(tails.tails.data);
            free_saved_references(refs.references);
            return source_layout_error(sources.error);
        }
        cursor.used=sources.end;
        row.tails=tails.tails;
        row.references=refs.references;
        row.sources=sources.sources;
        row.abi_largest_end=sources.abi_largest_end;
        row.op_largest_end=sources.op_largest_end;
        row.abi_reversed=sources.abi_reversed;
        row.op_reversed=sources.op_reversed;
    }else if(tag==1){
        row.kind=CoffLayoutKind::Startup;
    }else if(tag==2){
        let scalar_bytes=take(cursor,4u64);
        if(scalar_bytes==address()){return source_layout_error(empty_source_error(SavedSourceStatus::Truncated));}
        let scalar=word4(scalar_bytes);
        if(scalar>=11){return source_layout_error(empty_source_error(SavedSourceStatus::Scalar));}
        row.kind=CoffLayoutKind::Print;
        row.scalar=scalar;
    }else if(tag==3){
        row.kind=CoffLayoutKind::ImportThunk;
    }else if(tag==4){
        row.kind=CoffLayoutKind::ResourceFactory;
    }else{
        return source_layout_error(empty_source_error(SavedSourceStatus::LayoutKind));
    }
    unsafe_position<CoffSavedSection>(slot)=row;
    return outcome(CoffReportStatus::Ready);
}

CoffReportResult read_material(EncodedBytes bytes,read CoffObservationInput input,inout CoffSavedTable table) on cpu {
    if(bytes.length<8u64||word(bytes.data)!=COFF_OBSERVATION_FORMAT){return layout_error(CoffMaterialStatus::Unsupported);}
    MaterialCursor cursor=MaterialCursor(bytes,8u64);
    let count_address=take(cursor,8u64);
    if(count_address==address()){return layout_error(CoffMaterialStatus::Truncated);}
    let count=word(count_address);
    let max_rows=(bytes.length-cursor.used)/44u64;
    let cap=count<max_rows ? count : max_rows;
    address rows=cap==0u64 ? address() : alloc_table(cap,size_of<CoffSavedSection>());
    if(cap!=0u64&&rows==address()){return outcome(CoffReportStatus::Memory);}
    table=CoffSavedTable(rows,0u64);
    u64 index=0u64;
    while(index<count){
        let section=take(cursor,8u64);
        let identity=take(cursor,32u64);
        if(section==address()||identity==address()){return layout_error(CoffMaterialStatus::Truncated);}
        CoffSavedSection scratch=missing_saved_section();
        let in_table=index<cap;
        let slot=in_table ? at(rows,index*size_of<CoffSavedSection>()) : address_of(scratch);
        let step=decode_saved_section(cursor,word(section),identity,slot);
        if(step.status!=CoffReportStatus::Ready){return step;}
        if(!in_table){
            release_table(scratch.tails.data);
            free_saved_references(scratch.references);
            return layout_error(CoffMaterialStatus::Truncated);
        }
        table.count=index+1u64;
        index+=1u64;
    }
    if(cursor.used!=bytes.length){return layout_error(CoffMaterialStatus::Extra);}
    u64 physical_count=0u64;
    index=0u64;
    while(index<input.count){
        let section=physical_section(input,index);
        if((section.flags&32u64)!=0u64){physical_count+=1u64;}
        index+=1u64;
    }
    if(physical_count!=count){return layout_error(CoffMaterialStatus::Count);}
    index=0u64;
    u64 saved=0u64;
    while(index<input.count){
        let section=physical_section(input,index);
        if((section.flags&32u64)!=0u64){
            let row=unsafe_position<CoffSavedSection>(at(table.rows,saved*size_of<CoffSavedSection>()));
            if(row.section!=index+1u64||!matches_identity(section,input,row.identity)){return layout_error(CoffMaterialStatus::Identity);}
            let ranges=coff_layout_ranges(CoffObservationLayout(row.tails,row.kind),section.bytes.length,section.spans);
            if(ranges.status!=CoffMaterialStatus::Ready){return layout_error(ranges.status);}
            if(row.kind==CoffLayoutKind::Function){
                let checked=verify_saved_function_facts(section.bytes,ranges.main_end,row.references,
                    row.abi_largest_end,row.abi_reversed,row.op_largest_end,row.op_reversed);
                if(checked!=SavedSourceStatus::Ready){return source_layout_error(empty_source_error(checked));}
            }
            saved+=1u64;
        }
        index+=1u64;
    }
    return outcome(CoffReportStatus::Ready);
}

CoffSavedSection find_saved_section(CoffSavedTable table,u64 index) on cpu {
    let target=index+1u64;
    u64 low=0u64;
    u64 high=table.count;
    while(low<high){
        let middle=low+(high-low)/2u64;
        let row=unsafe_position<CoffSavedSection>(at(table.rows,middle*size_of<CoffSavedSection>()));
        if(row.section==target){return row;}
        if(row.section<target){low=middle+1u64;}
        else{high=middle;}
    }
    return missing_saved_section();
}

bool pdata_name(EncodedBytes name) on cpu {
    if(name.length!=6u64){return false;}
    return unsafe_position<u8>(at(name.data,0u64))==46 &&
        unsafe_position<u8>(at(name.data,1u64))==112 &&
        unsafe_position<u8>(at(name.data,2u64))==100 &&
        unsafe_position<u8>(at(name.data,3u64))==97 &&
        unsafe_position<u8>(at(name.data,4u64))==116 &&
        unsafe_position<u8>(at(name.data,5u64))==97;
}

u32 addend(address bytes) on cpu {
    return u32(unsafe_position<u8>(bytes))|
        (u32(unsafe_position<u8>(at(bytes,1u64)))<<8)|
        (u32(unsafe_position<u8>(at(bytes,2u64)))<<16)|
        (u32(unsafe_position<u8>(at(bytes,3u64)))<<24);
}

struct PdataResolution { CoffPdataAddress row; EncodedBytes bad_text; CoffPdataStatus status; };

PdataResolution resolve_pdata(read CoffObservationInput input,CoffObservationSection original,u64 offset,bool check_names) on cpu {
    let empty=EncodedBytes(address(),0u64);
    let value=addend(at(original.bytes.data,offset));
    u64 current=0u64;
    let none=0xffffffffffffffffu64;
    u64 found=none;
    CoffPdataAddress row=CoffPdataAddress(empty,0u64,0u64,none,value,CoffPdataAddressKind::NoRelocation);
    CoffObservationRelocation selected=CoffObservationRelocation(0u64,0u64,0u64);
    while(current<original.relocation_count){
        let relocation=physical_relocation(input,original,current);
        if(relocation.offset==offset){
            if(found!=none){return PdataResolution(row,empty,CoffPdataStatus::Multiple);}
            found=current;
            selected=relocation;
        }
        current+=1u64;
    }
    if(found==none){return PdataResolution(row,empty,CoffPdataStatus::Ready);}
    let symbol=physical_symbol(input,selected.symbol);
    row.name=symbol.name;
    row.relocation=found;
    if(selected.kind!=3u64){row.kind=CoffPdataAddressKind::RelocationType;}
    else if(symbol.section<=0){row.kind=CoffPdataAddressKind::SectionRelative;}
    else{
        let section=u64(symbol.section)-1u64;
        if(section>=input.count){return PdataResolution(row,empty,CoffPdataStatus::Target);}
        let target=physical_section(input,section);
        let position=((symbol.value&0xffffffffu64)+u64(value))&0xffffffffu64;
        if(position>target.length){return PdataResolution(row,empty,CoffPdataStatus::Outside);}
        row.section=section;
        row.offset=position;
        row.kind=CoffPdataAddressKind::Resolved;
    }
    if(check_names&&!valid_source_utf8(symbol.name)){return PdataResolution(row,symbol.name,CoffPdataStatus::Name);}
    return PdataResolution(row,empty,CoffPdataStatus::Ready);
}

struct PdataCollection { EncodedBytes bad_text; CoffPdataStatus status; };

PdataCollection collect_pdata(read CoffObservationInput input,bool check_names,inout CoffPdataRows rows) on cpu {
    let empty=EncodedBytes(address(),0u64);
    u64 section=0u64;
    while(section<input.count){
        let field=physical_section(input,section);
        if(pdata_name(field.name)){
            if(field.bytes.length%12u64!=0u64){return PdataCollection(empty,CoffPdataStatus::Incomplete);}
            u64 offset=0u64;
            while(offset<field.bytes.length){
                let first=resolve_pdata(input,field,offset,check_names);
                if(first.status!=CoffPdataStatus::Ready){return PdataCollection(first.bad_text,first.status);}
                let last=resolve_pdata(input,field,offset+4u64,check_names);
                if(last.status!=CoffPdataStatus::Ready){return PdataCollection(last.bad_text,last.status);}
                let unwind=resolve_pdata(input,field,offset+8u64,check_names);
                if(unwind.status!=CoffPdataStatus::Ready){return PdataCollection(unwind.bad_text,unwind.status);}
                CoffPdataRangeKind kind=CoffPdataRangeKind::Unresolved;
                if(first.row.kind==CoffPdataAddressKind::Resolved&&last.row.kind==CoffPdataAddressKind::Resolved){
                    if(first.row.section!=last.row.section){kind=CoffPdataRangeKind::CrossSection;}
                    else{
                        if(first.row.offset>last.row.offset){return PdataCollection(empty,CoffPdataStatus::Reversed);}
                        kind=CoffPdataRangeKind::Resolved;
                    }
                }
                record_pdata(rows,section,offset,first.row,last.row,unwind.row,kind);
                offset+=12u64;
            }
        }
        section+=1u64;
    }
    return PdataCollection(empty,CoffPdataStatus::Ready);
}

void query_ascii<const N:u32>(ArtifactSink sink,read array<u8,N> text) on cpu
    requires nonzero(sink.append) {
    sink.append(sink.context,address_of(text[0]),u64(N));
}
CoffReportIssue issue_text<const N:u32>(ArtifactSink sink,read array<u8,N> text) on cpu
    requires nonzero(sink.append) {
    query_ascii(sink,text);
    return CoffReportIssue::Message;
}

CoffReportIssue material_issue(CoffMaterialStatus status,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(status==CoffMaterialStatus::Unsupported){return issue_text(sink,"unsupported COFF code observation material");}
    if(status==CoffMaterialStatus::Truncated){return issue_text(sink,"模块接口被截断");}
    if(status==CoffMaterialStatus::Extra){return issue_text(sink,"模块接口有未消费内容");}
    if(status==CoffMaterialStatus::Count){return issue_text(sink,"COFF observation code section count does not match");}
    if(status==CoffMaterialStatus::Identity){
        return issue_text(sink,"COFF observation material does not match the original code section and relocations");
    }
    if(status==CoffMaterialStatus::MissingLayout){return issue_text(sink,"COFF producer code ranges were not retained");}
    if(status==CoffMaterialStatus::MissingMain){
        return issue_text(sink,"COFF generated function material has no matching original .pdata range");
    }
    if(status==CoffMaterialStatus::AmbiguousMain){return issue_text(sink,"COFF original main range is ambiguous");}
    if(status==CoffMaterialStatus::Tail){return issue_text(sink,"COFF generated tail is outside or out of order in its section");}
    if(status==CoffMaterialStatus::Coverage){return issue_text(sink,"COFF generated ranges do not cover the complete section");}
    return status==CoffMaterialStatus::Source ? CoffReportIssue::Source : CoffReportIssue::Ready;
}

CoffReportIssue pdata_issue(CoffPdataStatus status,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    if(status==CoffPdataStatus::Incomplete){return issue_text(sink,"COFF x64 .pdata contains an incomplete function record");}
    if(status==CoffPdataStatus::Multiple){return issue_text(sink,"COFF .pdata field has multiple relocations");}
    if(status==CoffPdataStatus::Target){return issue_text(sink,"COFF .pdata target section is outside the section table");}
    if(status==CoffPdataStatus::Outside){return issue_text(sink,"COFF .pdata address is outside its target section");}
    if(status==CoffPdataStatus::Reversed){return issue_text(sink,"COFF .pdata function range is reversed");}
    return status==CoffPdataStatus::Name ? CoffReportIssue::Utf8 : CoffReportIssue::Ready;
}

CoffReportIssue report_issue(CoffReportResult result,ArtifactSink sink) on cpu requires nonzero(sink.append) {
    let status=result.status;
    if(status==CoffReportStatus::Outside){return issue_text(sink,"COFF section number is outside the section table");}
    if(status==CoffReportStatus::Missing){return issue_text(sink,"COFF function symbol was not found");}
    if(status==CoffReportStatus::Ambiguous){
        return issue_text(sink,"COFF function symbol is ambiguous; select its physical section");
    }
    if(status==CoffReportStatus::Undefined){return issue_text(sink,"COFF function symbol has no defined section");}
    if(status==CoffReportStatus::Typed){return CoffReportIssue::Instruction;}
    if(status==CoffReportStatus::Layout){return material_issue(result.layout,sink);}
    if(status==CoffReportStatus::Physical){return CoffReportIssue::Physical;}
    if(status==CoffReportStatus::Primary){return issue_text(sink,"COFF relocation does not refer to a primary symbol record");}
    if(status==CoffReportStatus::Memory){return issue_text(sink,"COFF observation working memory allocation failed");}
    if(status==CoffReportStatus::Pdata){return pdata_issue(result.pdata,sink);}
    if(status==CoffReportStatus::Utf8){return CoffReportIssue::Utf8;}
    if(status==CoffReportStatus::ReversedRange){return issue_text(sink,"COFF source query range is reversed");}
    return CoffReportIssue::Ready;
}

CoffReportError report_error(CoffReportResult result,ArtifactSink diagnostic) on cpu requires nonzero(diagnostic.append) {
    return CoffReportError(result.source,result.format,report_issue(result,diagnostic));
}

EncodedBytes query_slice(EncodedBytes input,u64 start,u64 end) on cpu {
    return EncodedBytes(at(input.data,start),end-start);
}
bool query_equal(EncodedBytes first,EncodedBytes second) on cpu {
    if(first.length!=second.length){return false;}
    u64 index=0u64;
    while(index<first.length){
        if(unsafe_position<u8>(at(first.data,index))!=unsafe_position<u8>(at(second.data,index))){return false;}
        index+=1u64;
    }
    return true;
}
CoffQuerySelection select_coff_report(CoffQueryTarget target,read CoffObservationInput input) on cpu {
    CoffQuerySelection selected=CoffQuerySelection(0u64,0u64,0u64,CoffReportStatus::Ready);
    if(target.kind==CoffQueryKind::CodeSections){return selected;}
    if(target.kind==CoffQueryKind::Section){
        selected.number=target.number;
        if(target.number==0u64||target.number>input.count){selected.status=CoffReportStatus::Outside;}
        return selected;
    }
    u64 next=0u64;
    bool found=false;
    i64 section=i64(0);
    while(next<input.symbols.count){
        let row=blink.windows.coff::symbol(input.artifact,input.symbols,next);
        if(row.function!=0u64&&query_equal(encoded(row.name),target.name)){
            if(found){selected.status=CoffReportStatus::Ambiguous;return selected;}
            selected.symbol=next;
            selected.value=row.value;
            section=row.section;
            found=true;
        }
        next=row.next;
    }
    if(!found){selected.status=CoffReportStatus::Missing;}
    else if(section<=i64(0)||u64(section)>input.count){selected.status=CoffReportStatus::Undefined;}
    else{selected.number=u64(section);}
    return selected;
}
void query_selection(ArtifactSink sink,CoffQueryTarget target,CoffQuerySelection selected) on cpu
    requires nonzero(sink.append) {
    if(target.kind==CoffQueryKind::CodeSections){query_ascii(sink,"{\"kind\":\"code_sections\"}");return;}
    if(target.kind==CoffQueryKind::Section){
        query_ascii(sink,"{\"kind\":\"section\",\"section_number\":");
        decimal(sink,selected.number);
    }else{
        query_ascii(sink,"{\"kind\":\"function\",\"name\":");
        json_string(sink,target.name);
        query_ascii(sink,",\"symbol_index\":");decimal(sink,selected.symbol);
        query_ascii(sink,",\"section_number\":");decimal(sink,selected.number);
        query_ascii(sink,",\"value\":");decimal(sink,selected.value);
    }
    query_ascii(sink,"}");
}
void query_number(ArtifactSink sink,i64 value) on cpu requires nonzero(sink.append) {
    if(value<i64(0)){query_ascii(sink,"-");decimal(sink,u64(-value));}
    else{decimal(sink,u64(value));}
}
void query_bool(ArtifactSink sink,bool value) on cpu requires nonzero(sink.append) {
    if(value){query_ascii(sink,"true");}else{query_ascii(sink,"false");}
}
void query_relocation_row(ArtifactSink sink,CoffObservationRelocation row,CoffObservationSymbol symbol) on cpu
    requires nonzero(sink.append) {
    query_ascii(sink,"{\"offset_bytes\":");decimal(sink,row.offset);
    query_ascii(sink,",\"type\":");decimal(sink,row.kind);
    query_ascii(sink,",\"symbol_index\":");decimal(sink,row.symbol);
    query_ascii(sink,",\"symbol_name\":");json_string(sink,symbol.name);
    query_ascii(sink,",\"symbol_section_number\":");query_number(sink,symbol.section);
    query_ascii(sink,",\"symbol_value\":");decimal(sink,symbol.value);
    query_ascii(sink,"}");
}
void query_pdata_address(ArtifactSink sink,CoffObservationSection section,CoffObservationInput physical,CoffPdataAddress row) on cpu
    requires nonzero(sink.append) {
    query_ascii(sink,"{\"addend\":");decimal(sink,u64(row.addend));
    query_ascii(sink,",\"status\":");
    if(row.kind==CoffPdataAddressKind::NoRelocation){query_ascii(sink,"\"no_relocation\"");}
    else if(row.kind==CoffPdataAddressKind::RelocationType){query_ascii(sink,"\"relocation_type_not_supported\"");}
    else if(row.kind==CoffPdataAddressKind::SectionRelative){query_ascii(sink,"\"symbol_not_section_relative\"");}
    else{query_ascii(sink,"\"resolved\"");}
    query_ascii(sink,",\"relocation\":");
    if(row.relocation<section.relocation_count){
        let relocation=physical_relocation(physical,section,row.relocation);
        let symbol=physical_symbol(physical,relocation.symbol);
        query_relocation_row(sink,relocation,CoffObservationSymbol(row.name,symbol.section,symbol.value));
    }else{query_ascii(sink,"null");}
    query_ascii(sink,",\"position\":");
    if(row.kind==CoffPdataAddressKind::Resolved){
        query_ascii(sink,"{\"section_number\":");decimal(sink,row.section+1u64);
        query_ascii(sink,",\"offset_bytes\":");decimal(sink,row.offset);query_ascii(sink,"}");
    }else{query_ascii(sink,"null");}
    query_ascii(sink,"}");
}
void write_coff_pdata_row(read CoffObservationInput physical,ArtifactSink sink,CoffPdataRecord record) on cpu
    requires nonzero(sink.append) {
    let section=record.section;
    let offset=record.offset;
    let kind=record.kind;
    let row=physical_section(physical,section);
    query_ascii(sink,"{\"section_number\":");decimal(sink,section+1u64);
    query_ascii(sink,",\"offset_bytes\":");decimal(sink,offset);
    query_ascii(sink,",\"record_bytes\":");json_hex(sink,query_slice(row.bytes,offset,offset+12u64));
    query_ascii(sink,",\"status\":");
    if(kind==CoffPdataRangeKind::Resolved){query_ascii(sink,"\"resolved\"");}
    else if(kind==CoffPdataRangeKind::CrossSection){query_ascii(sink,"\"cross_section_range\"");}
    else{query_ascii(sink,"\"unresolved\"");}
    query_ascii(sink,",\"begin\":");
    query_pdata_address(sink,row,physical,record.addresses[0]);
    query_ascii(sink,",\"end\":");
    query_pdata_address(sink,row,physical,record.addresses[1]);
    query_ascii(sink,",\"unwind\":");
    query_pdata_address(sink,row,physical,record.addresses[2]);
    query_ascii(sink,"}");
}

CoffReportResult query_symbols(CoffQueryInput input,ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    u64 index=0u64;
    while(index<input.physical.symbols.count){
        let row=blink.windows.coff::symbol(input.physical.artifact,input.physical.symbols,index);
        let name=encoded(row.name);
        if(!valid_source_utf8(name)){return utf8_error(name);}
        let begin=input.physical.symbols.offset+index*18u64;
        let end=input.physical.symbols.offset+row.next*18u64;
        if(index!=0u64){query_ascii(sink,",");}
        query_ascii(sink,"{\"symbol_index\":");decimal(sink,index);
        query_ascii(sink,",\"file_offset_bytes\":");decimal(sink,begin);
        query_ascii(sink,",\"name\":");json_string(sink,name);
        query_ascii(sink,",\"name_bytes\":");json_hex(sink,name);
        query_ascii(sink,",\"section_number\":");query_number(sink,row.section);
        query_ascii(sink,",\"value\":");decimal(sink,row.value);
        query_ascii(sink,",\"storage_class\":");decimal(sink,row.storage);
        query_ascii(sink,",\"function\":");query_bool(sink,row.function!=0u64);
        query_ascii(sink,",\"record_bytes\":");json_hex(sink,query_slice(input.source.artifact,begin,begin+18u64));
        query_ascii(sink,",\"auxiliary_count\":");decimal(sink,row.auxiliary);
        query_ascii(sink,",\"auxiliary_bytes\":");json_hex(sink,query_slice(input.source.artifact,begin+18u64,end));
        query_ascii(sink,"}");
        index=row.next;
    }
    return outcome(CoffReportStatus::Ready);
}
enum CoffQueryRegion:u32 { Runtime=0; Generated=1; StackProbe=2; Alignment=3; Literal=4; Unclassified=5; };
void query_region_kind(ArtifactSink sink,CoffQueryRegion kind) on cpu requires nonzero(sink.append) {
    if(kind==CoffQueryRegion::Runtime){query_ascii(sink,"\"runtime_function\"");}
    else if(kind==CoffQueryRegion::Generated){query_ascii(sink,"\"generated_code\"");}
    else if(kind==CoffQueryRegion::StackProbe){query_ascii(sink,"\"stack_probe\"");}
    else if(kind==CoffQueryRegion::Alignment){query_ascii(sink,"\"alignment\"");}
    else if(kind==CoffQueryRegion::Literal){query_ascii(sink,"\"literal\"");}
    else{query_ascii(sink,"\"unclassified\"");}
}
struct CoffQueryRegionRow { CoffQueryRegion kind; u64 start; u64 end; u64 pdata; u64 record; };
bool query_region(CoffQueryInput input,ArtifactSink sink,u64 section,EncodedBytes bytes,CoffQueryRange range,
    CoffQueryRegionRow row,inout bool emitted) on cpu requires nonzero(sink.append) requires nonzero(input.source.decode) {
    if(range.source!=0&&max(row.start,range.start)>=min(row.end,range.end)){return true;}
    if(emitted){query_ascii(sink,",");}
    emitted=true;
    query_ascii(sink,"{\"kind\":");query_region_kind(sink,row.kind);
    if(range.source!=0){
        query_ascii(sink,",\"start_byte\":");decimal(sink,row.start);
        query_ascii(sink,",\"end_byte\":");decimal(sink,row.end);
        query_ascii(sink,",\"byte_length\":");decimal(sink,row.end-row.start);
    }else{
        let raw=query_slice(bytes,row.start,row.end);
        query_ascii(sink,",\"offset_bytes\":");decimal(sink,row.start);
        query_ascii(sink,",\"length_bytes\":");decimal(sink,raw.length);
        query_ascii(sink,",\"bytes\":");json_hex(sink,raw);
        query_ascii(sink,",\"instructions\":");
        if(row.kind==CoffQueryRegion::Runtime||row.kind==CoffQueryRegion::Generated||row.kind==CoffQueryRegion::StackProbe){
            if(!input.source.decode(input.source.context,section,row.start,raw,sink)){return false;}
        }else{query_ascii(sink,"null");}
        if(row.pdata!=0u64){
            query_ascii(sink,",\"pdata_section_number\":");decimal(sink,row.pdata);
            query_ascii(sink,",\"pdata_record_offset_bytes\":");decimal(sink,row.record);
        }
    }
    query_ascii(sink,"}");
    return true;
}
CoffReportResult query_regions(CoffQueryInput input,ArtifactSink sink,u64 index,CoffObservationSection section,
    CoffSavedSection layout,CoffQueryRange range) on cpu requires nonzero(sink.append) requires nonzero(input.source.decode) {
    if(range.source!=0&&layout.kind==CoffLayoutKind::Missing){
        query_ascii(sink,"null");return outcome(CoffReportStatus::Ready);
    }
    query_ascii(sink,"[");
    bool emitted=false;
    u64 end=0u64;
    u64 i=0u64;
    if(layout.kind!=CoffLayoutKind::Missing){
        let ranges=coff_layout_ranges(CoffObservationLayout(layout.tails,layout.kind),section.bytes.length,section.spans);
        if(ranges.status!=CoffMaterialStatus::Ready){return layout_error(ranges.status);}
        let kind=layout.kind==CoffLayoutKind::Function ? CoffQueryRegion::Runtime : CoffQueryRegion::Generated;
        if(!query_region(input,sink,index,section.bytes,range,CoffQueryRegionRow(kind,0u64,ranges.main_end,0u64,0u64),emitted)){
            return outcome(CoffReportStatus::Typed);
        }
        end=ranges.main_end;
        while(i<layout.tails.length){
            let tail=unsafe_position<NativeTailRegion>(at(layout.tails.data,i*size_of<NativeTailRegion>()));
            CoffQueryRegion type=tail.kind==NativeTailKind::StackProbe ? CoffQueryRegion::StackProbe
                : (tail.kind==NativeTailKind::Alignment ? CoffQueryRegion::Alignment : CoffQueryRegion::Literal);
            if(!query_region(input,sink,index,section.bytes,range,CoffQueryRegionRow(type,end,tail.end,0u64,0u64),emitted)){
                return outcome(CoffReportStatus::Typed);
            }
            end=tail.end;
            i+=1u64;
        }
    }else{
        while(i<section.spans.length){
            let row=span(section.spans,i);
            if(row.start>end){
                query_region(input,sink,index,section.bytes,range,CoffQueryRegionRow(CoffQueryRegion::Unclassified,end,row.start,0u64,0u64),emitted);
            }
            if(!query_region(input,sink,index,section.bytes,range,
                CoffQueryRegionRow(CoffQueryRegion::Runtime,row.start,row.end,row.pdata_section+1u64,row.record_offset),emitted)){
                return outcome(CoffReportStatus::Typed);
            }
            end=max(end,row.end);
            i+=1u64;
        }
        if(end<section.bytes.length){
            query_region(input,sink,index,section.bytes,range,CoffQueryRegionRow(CoffQueryRegion::Unclassified,end,section.bytes.length,0u64,0u64),emitted);
        }
    }
    query_ascii(sink,"]");
    return outcome(CoffReportStatus::Ready);
}
void query_scalar_name(ArtifactSink sink,u32 scalar) on cpu requires nonzero(sink.append) {
    if(scalar==0){query_ascii(sink,"\"f32\"");}
    else if(scalar==1){query_ascii(sink,"\"u32\"");}
    else if(scalar==2){query_ascii(sink,"\"i32\"");}
    else if(scalar==3){query_ascii(sink,"\"bool\"");}
    else if(scalar==4){query_ascii(sink,"\"u64\"");}
    else if(scalar==5){query_ascii(sink,"\"i64\"");}
    else if(scalar==6){query_ascii(sink,"\"f64\"");}
    else if(scalar==7){query_ascii(sink,"\"u8\"");}
    else if(scalar==8){query_ascii(sink,"\"i8\"");}
    else if(scalar==9){query_ascii(sink,"\"u16\"");}
    else{query_ascii(sink,"\"i16\"");}
}
void query_generation(ArtifactSink sink,CoffSavedSection layout) on cpu requires nonzero(sink.append) {
    if(layout.kind==CoffLayoutKind::Startup){query_ascii(sink,"{\"reason\":\"application_startup\"}");}
    else if(layout.kind==CoffLayoutKind::ImportThunk){query_ascii(sink,"{\"reason\":\"import_thunk\"}");}
    else if(layout.kind==CoffLayoutKind::ResourceFactory){query_ascii(sink,"{\"reason\":\"resource_factory\"}");}
    else if(layout.kind==CoffLayoutKind::Print){
        query_ascii(sink,"{\"reason\":\"scalar_output\",\"scalar\":");query_scalar_name(sink,layout.scalar);query_ascii(sink,"}");
    }else{query_ascii(sink,"null");}
}
void query_references(ArtifactSink sink,CoffSavedSection layout) on cpu
    requires nonzero(sink.append) {
    if(layout.references.present==0){query_ascii(sink,"null");return;}
    query_ascii(sink,"[");
    u64 index=0u64;
    while(index<layout.references.items.length){
        if(index!=0u64){query_ascii(sink,",");}
        let row=unsafe_position<NativeTailReference>(at(layout.references.items.data,index*size_of<NativeTailReference>()));
        query_ascii(sink,"{\"target_offset_bytes\":");decimal(sink,row.target);
        query_ascii(sink,",\"rel32_field_offsets_bytes\":[");
        u64 field=0u64;
        while(field<row.fields.length){
            if(field!=0u64){query_ascii(sink,",");}
            decimal(sink,unsafe_position<u64>(at(row.fields.data,field*8u64)));
            field+=1u64;
        }
        query_ascii(sink,"]}");
        index+=1u64;
    }
    query_ascii(sink,"]");
}
CoffReportResult query_section(CoffQueryInput input,ArtifactSink sink,CoffQueryRange range,u64 index,CoffObservationSection row,bool selected)
    on cpu requires nonzero(sink.append) requires nonzero(input.source.decode) {
    if(!valid_source_utf8(row.name)){return utf8_error(row.name);}
    query_ascii(sink,"{\"section_number\":");decimal(sink,index+1u64);
    query_ascii(sink,",\"name\":");json_string(sink,row.name);
    if(range.source==0){
        query_ascii(sink,",\"header_file_offset_bytes\":");decimal(sink,20u64+index*40u64);
        query_ascii(sink,",\"data_file_offset_bytes\":");decimal(sink,address_bits(row.bytes.data)-address_bits(input.source.artifact.data));
        query_ascii(sink,",\"relocation_table_file_offset_bytes\":");decimal(sink,row.relocation_offset);
        query_ascii(sink,",\"header_bytes\":");json_hex(sink,query_slice(encoded(input.physical.headers),index*40u64,(index+1u64)*40u64));
        query_ascii(sink,",\"characteristics\":");decimal(sink,row.flags);
        query_ascii(sink,",\"byte_length\":");decimal(sink,row.bytes.length);
        query_ascii(sink,",\"relocation_count\":");decimal(sink,row.relocation_count);
        query_ascii(sink,",\"selected\":");query_bool(sink,selected);
        if(row.zero_fill!=0u64){query_ascii(sink,",\"zero_fill_bytes\":");decimal(sink,row.zero_fill);}
        if(!selected){query_ascii(sink,"}");return outcome(CoffReportStatus::Ready);}
        query_ascii(sink,",\"bytes\":");json_hex(sink,row.bytes);
    }else{query_ascii(sink,",\"byte_length\":");decimal(sink,row.bytes.length);}
    let layout=find_saved_section(input.saved,index);
    query_ascii(sink,",\"regions\":");
    let regions=query_regions(input,sink,index,row,layout,range);
    if(regions.status!=CoffReportStatus::Ready){return regions;}
    if(range.source==0){
        query_ascii(sink,",\"relocations\":[");
        u64 relocation=0u64;
        while(relocation<row.relocation_count){
            let entry=physical_relocation(input.physical,row,relocation);
            let symbol=physical_symbol(input.physical,entry.symbol);
            if(!valid_source_utf8(symbol.name)){return utf8_error(symbol.name);}
            if(relocation!=0u64){query_ascii(sink,",");}
            query_relocation_row(sink,entry,symbol);
            relocation+=1u64;
        }
        query_ascii(sink,"]");
    }
    query_ascii(sink,",\"generation\":");query_generation(sink,layout);
    query_ascii(sink,",\"function_abi\":");write_saved_source(layout.sources.abi,range.start,range.end,range.source,0,sink);
    query_ascii(sink,",\"operation_ranges\":");write_saved_source(layout.sources.operations,range.start,range.end,range.source,1,sink);
    if(range.source==0){query_ascii(sink,",\"tail_references\":");query_references(sink,layout);}
    query_ascii(sink,"}");
    return outcome(CoffReportStatus::Ready);
}
CoffReportResult render_report(CoffQueryInput input,CoffQueryRange range,CoffQueryTarget target,
    CoffQuerySelection selected,ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(input.source.decode) {
    if(range.source==0){query_ascii(sink,"{\"kind\":\"coff_code\",\"artifact_sha256\":");}
    else{query_ascii(sink,"{\"kind\":\"coff_source_ranges\",\"artifact_sha256\":");}
    array<u8,32> digest;
    sha256(input.source.artifact.data,input.source.artifact.length,address_of(digest[0]));
    json_hex(sink,EncodedBytes(address_of(digest[0]),32u64));
    if(range.source==0){
        query_ascii(sink,",\"bitness\":64,\"address_basis\":\"section_relative\",\"header_bytes\":");
        json_hex(sink,query_slice(input.source.artifact,0u64,20u64));
        query_ascii(sink,",\"symbol_table_file_offset_bytes\":");decimal(sink,input.physical.symbols.offset);
        query_ascii(sink,",\"string_table_file_offset_bytes\":");decimal(sink,address_bits(input.physical.symbols.strings.bytes)-address_bits(input.source.artifact.data));
        query_ascii(sink,",\"string_table_bytes\":");json_hex(sink,encoded(input.physical.symbols.strings));
    }else{
        query_ascii(sink,",\"address_basis\":\"section_relative\",\"range_unit\":\"byte\",\"range_kind\":\"half_open\",\"start_byte\":");
        decimal(sink,range.start);query_ascii(sink,",\"end_byte\":");decimal(sink,range.end);
    }
    query_ascii(sink,",\"selection\":");query_selection(sink,target,selected);
    if(range.source==0){
        query_ascii(sink,",\"symbol_record_count\":");decimal(sink,input.physical.symbols.count);
        query_ascii(sink,",\"symbols\":[");
        let symbols=query_symbols(input,sink);
        if(symbols.status!=CoffReportStatus::Ready){return symbols;}
        query_ascii(sink,"],\"function_tables\":[");
        u64 row=0u64;
        while(row<input.records.length){
            if(row!=0u64){query_ascii(sink,",");}
            let record=unsafe_position<CoffPdataRecord>(at(input.records.data,row*size_of<CoffPdataRecord>()));
            write_coff_pdata_row(input.physical,sink,record);
            row+=1u64;
        }
        query_ascii(sink,"]");
    }
    query_ascii(sink,",\"sections\":[");
    bool first=true;
    u64 index=0u64;
    while(index<input.physical.count){
        let row=physical_section(input.physical,index);
        bool include=selected.number==0u64 ? (row.flags&32u64)!=0u64 : index+1u64==selected.number;
        if(range.source==0||include){
            if(!first){query_ascii(sink,",");}
            let result=query_section(input,sink,range,index,row,include);
            if(result.status!=CoffReportStatus::Ready){return result;}
            first=false;
        }
        index+=1u64;
    }
    query_ascii(sink,"]");
    if(range.source==0&&input.source.material.data!=address()){query_ascii(sink,",\"code_observations\":\"matched\"");}
    query_ascii(sink,"}");
    return outcome(CoffReportStatus::Ready);
}

CoffReportResult write_plan_material(inout CoffObservationInput input,CoffObservationWriter writer,
    cfn<EncodedBytes,address,u64,address> reference,ArtifactSink output) on cpu
    requires nonzero(writer.layout) requires nonzero(reference) requires nonzero(writer.encode_sources) requires nonzero(output.append) {
    let spans=reserve_pdata(input.pdata_count,false);
    if(input.pdata_count!=0u64&&spans.spans.data==address()){return outcome(CoffReportStatus::Memory);}
    CoffPdataRows rows=spans;
    let pdata=collect_pdata(input,false,rows);
    CoffReportResult result=pdata_error(pdata.status,pdata.bad_text);
    if(pdata.status==CoffPdataStatus::Ready){
        sort_observation_spans(rows.spans.data,rows.spans.length,true);
        input.spans=rows.spans;
        let status=write_material(input,writer,reference,output);
        result=status==CoffMaterialStatus::Ready ? outcome(CoffReportStatus::Ready) : layout_error(status);
    }
    release_table(rows.spans.data);
    return result;
}

CoffReportResult capture_observations(address plan,CoffObservationWriter writer,
    cfn<EncodedBytes,address,u64,address> reference,ArtifactSink output) on cpu
    requires nonzero(writer.layout) requires nonzero(reference) requires nonzero(writer.encode_sources) requires nonzero(output.append) {
    CoffObservationInput input=empty_physical();
    if(plan==address()){
        let status=write_material(input,writer,reference,output);
        return status==CoffMaterialStatus::Ready ? outcome(CoffReportStatus::Ready) : layout_error(status);
    }
    input.plan=plan;
    CoffReportResult result=outcome(CoffReportStatus::Memory);
    if(prepare_plan(input)){result=write_plan_material(input,writer,reference,output);}
    release_table(input.zeros);
    release_table(input.names);
    release_table(input.indices);
    return result;
}

CoffReportResult report_with_rows(inout CoffObservationInput physical,CoffQuerySource source,CoffQueryRange range,
    CoffQueryTarget target,CoffQuerySelection selected,inout CoffPdataRows rows,ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(source.decode) {
    if(physical.pdata_count!=0u64&&(rows.spans.data==address()||(range.source==0&&rows.records.data==address()))){
        return outcome(CoffReportStatus::Memory);
    }
    let pdata=collect_pdata(physical,true,rows);
    if(pdata.status!=CoffPdataStatus::Ready){return pdata_error(pdata.status,pdata.bad_text);}
    let matched=source.material.data!=address();
    sort_observation_spans(rows.spans.data,rows.spans.length,matched);
    physical.spans=rows.spans;
    CoffSavedTable saved=CoffSavedTable(address(),0u64);
    CoffReportResult result=outcome(CoffReportStatus::Ready);
    if(matched){result=read_material(source.material,physical,saved);}
    if(result.status==CoffReportStatus::Ready){
        // Preserve the source report's order. The retained .pdata rows contain only physical ranges and borrowed names.
        result=render_report(CoffQueryInput(physical,source,rows.records,saved),range,target,selected,sink);
    }
    free_saved_table(saved);
    return result;
}

CoffReportResult query_report(CoffQuerySource source,CoffQueryRange range,CoffQueryTarget target,
    ArtifactSink sink) on cpu requires nonzero(sink.append) requires nonzero(source.decode) {
    CoffObservationInput physical=empty_physical();
    if(range.source!=0&&range.start>range.end){return outcome(CoffReportStatus::ReversedRange);}
    physical.artifact=ReadBytes(source.artifact.data,source.artifact.length);
    let opened=validate_file(physical);
    if(opened.status!=CoffReportStatus::Ready){return opened;}
    let selected=select_coff_report(target,physical);
    if(selected.status!=CoffReportStatus::Ready){return outcome(selected.status);}
    CoffPdataRows rows=reserve_pdata(physical.pdata_count,range.source==0);
    let result=report_with_rows(physical,source,range,target,selected,rows,sink);
    release_table(rows.records.data);
    release_table(rows.spans.data);
    return result;
}

extern "C" CoffObservationOutput write_coff_observations(address plan,CoffObservationWriter writer,
    cfn<EncodedBytes,address,u64,address> reference) on cpu
    requires nonzero(writer.layout) requires nonzero(reference) requires nonzero(writer.encode_sources) {
    CoffByteBuffer out=CoffByteBuffer(address(),0u64,0u64);
    CoffByteBuffer diag=CoffByteBuffer(address(),0u64,0u64);
    ArtifactSink out_sink=ArtifactSink(address_of(out),c_function(append_coff_bytes));
    ArtifactSink diag_sink=ArtifactSink(address_of(diag),c_function(append_coff_bytes));
    let err=report_error(capture_observations(plan,writer,reference,out_sink),diag_sink);
    return CoffObservationOutput(
        finalize_coff_bytes(out,err.issue==CoffReportIssue::Ready),
        finalize_coff_bytes(diag,err.issue==CoffReportIssue::Message),
        err);
}

extern "C" CoffObservationOutput write_coff_report(CoffQuerySource source,CoffQueryRange range,CoffQueryTarget target) on cpu
    requires nonzero(source.decode) {
    CoffByteBuffer out=CoffByteBuffer(address(),0u64,0u64);
    CoffByteBuffer diag=CoffByteBuffer(address(),0u64,0u64);
    ArtifactSink out_sink=ArtifactSink(address_of(out),c_function(append_coff_bytes));
    ArtifactSink diag_sink=ArtifactSink(address_of(diag),c_function(append_coff_bytes));
    let err=report_error(query_report(source,range,target,out_sink),diag_sink);
    return CoffObservationOutput(
        finalize_coff_bytes(out,err.issue==CoffReportIssue::Ready),
        finalize_coff_bytes(diag,err.issue==CoffReportIssue::Message),
        err);
}
