module bootstrap.coff_observation;
import bootstrap.build_digest;

const u64 COFF_OBSERVATION_FORMAT=0x0000000a46434c42u64;

address at(address bytes,u64 offset) on cpu {
    return unsafe_address(address_bits(bytes)+offset);
}

CoffObservationSpan span(EncodedBytes spans,u64 offset) on cpu {
    return unsafe_position<CoffObservationSpan>(at(spans.data,offset*size_of<CoffObservationSpan>()));
}

void field_u64(inout DigestState state,u64 value) on cpu {
    digest_field(state,DigestField(address_of(value),8u64));
}

void identify(CoffObservationSection section,CoffObservationInput input,address output) on cpu
    requires nonzero(input.symbol) {
    DigestState digest=sha256_start();
    digest_field(digest,DigestField(section.bytes.data,section.bytes.length));
    field_u64(digest,section.flags);
    field_u64(digest,section.relocations.length);
    u64 index=0u64;
    while(index<section.relocations.length){
        let row=unsafe_position<CoffObservationRelocation>(at(section.relocations.data,index*size_of<CoffObservationRelocation>()));
        let symbol=input.symbol(input.context,row.symbol);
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

extern "C" CoffLayoutRanges coff_layout_ranges(CoffObservationLayout layout,u64 length,EncodedBytes spans) on cpu {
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

extern "C" CoffMaterialStatus write_coff_observations(CoffObservationInput input,CoffObservationWriter writer) on cpu
    requires nonzero(input.section) requires nonzero(input.symbol) requires nonzero(writer.layout)
    requires nonzero(writer.encode) requires nonzero(writer.output.append) {
    u64 count=0u64;
    u64 index=0u64;
    while(index<input.count){
        let section=input.section(input.context,index);
        if((section.flags&32u64)!=0u64){count+=1u64;}
        index+=1u64;
    }
    let header=array<u64,2>(COFF_OBSERVATION_FORMAT,count);
    writer.output.append(writer.output.context,address_of(header[0]),16u64);
    index=0u64;
    while(index<input.count){
        let section=input.section(input.context,index);
        if((section.flags&32u64)!=0u64){
            let layout=writer.layout(writer.context,index);
            let ranges=coff_layout_ranges(layout,section.length,section.spans);
            if(ranges.status!=CoffMaterialStatus::Ready){return ranges.status;}
            let number=index+1u64;
            writer.output.append(writer.output.context,address_of(number),8u64);
            array<u8,32> identity;
            let raw=address_of(identity[0]);
            identify(section,input,raw);
            writer.output.append(writer.output.context,raw,32u64);
            writer.encode(writer.context,index);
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

bool matches_identity(CoffObservationSection section,CoffObservationInput input,address expected) on cpu
    requires nonzero(input.symbol) {
    array<u8,32> identity;
    let raw=address_of(identity[0]);
    identify(section,input,raw);
    for(i in 0..32){
        if(unsafe_position<u8>(at(raw,u64(i)))!=unsafe_position<u8>(at(expected,u64(i)))){return false;}
    }
    return true;
}

extern "C" CoffMaterialStatus read_coff_observations(EncodedBytes bytes,CoffObservationInput input,CoffObservationReader reader) on cpu
    requires nonzero(input.section) requires nonzero(input.symbol) requires nonzero(reader.decode)
    requires nonzero(reader.row) requires nonzero(reader.verify) {
    if(bytes.length<8u64||word(bytes.data)!=COFF_OBSERVATION_FORMAT){return CoffMaterialStatus::Unsupported;}
    MaterialCursor cursor=MaterialCursor(bytes,8u64);
    let count_address=take(cursor,8u64);
    if(count_address==address()){return CoffMaterialStatus::Truncated;}
    let count=word(count_address);
    u64 index=0u64;
    while(index<count){
        let section=take(cursor,8u64);
        let identity=take(cursor,32u64);
        if(section==address()||identity==address()){return CoffMaterialStatus::Truncated;}
        if(!reader.decode(reader.context,word(section),identity,cursor.bytes,address_of(cursor.used))){return CoffMaterialStatus::Typed;}
        index+=1u64;
    }
    if(cursor.used!=bytes.length){return CoffMaterialStatus::Extra;}
    u64 physical_count=0u64;
    index=0u64;
    while(index<input.count){
        let section=input.section(input.context,index);
        if((section.flags&32u64)!=0u64){physical_count+=1u64;}
        index+=1u64;
    }
    if(physical_count!=count){return CoffMaterialStatus::Count;}
    index=0u64;
    u64 saved=0u64;
    while(index<input.count){
        let section=input.section(input.context,index);
        if((section.flags&32u64)!=0u64){
            let row=reader.row(reader.context,saved);
            if(row.section!=index+1u64||!matches_identity(section,input,row.identity)){return CoffMaterialStatus::Identity;}
            let ranges=coff_layout_ranges(row.layout,section.bytes.length,section.spans);
            if(ranges.status!=CoffMaterialStatus::Ready){return ranges.status;}
            if(!reader.verify(reader.context,saved,ranges.main_end,section.bytes)){return CoffMaterialStatus::Typed;}
            saved+=1u64;
        }
        index+=1u64;
    }
    return CoffMaterialStatus::Ready;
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

struct PdataResolution { CoffPdataAddress row; CoffPdataStatus status; };

PdataResolution resolve_pdata(CoffObservationInput input,CoffObservationSection original,u64 offset,CoffPdataConsumer consumer) on cpu
    requires nonzero(input.section) requires nonzero(input.symbol) requires nonzero(consumer.name) {
    let value=addend(at(original.bytes.data,offset));
    u64 current=0u64;
    let none=0xffffffffffffffffu64;
    u64 found=none;
    CoffPdataAddress row=CoffPdataAddress(EncodedBytes(address(),0u64),0u64,0u64,none,value,CoffPdataAddressKind::NoRelocation);
    CoffObservationRelocation selected=CoffObservationRelocation(0u64,0u64,0u64,0);
    while(current<original.relocations.length){
        let relocation=unsafe_position<CoffObservationRelocation>(at(original.relocations.data,current*size_of<CoffObservationRelocation>()));
        if(relocation.offset==offset){
            if(found!=none){return PdataResolution(row,CoffPdataStatus::Multiple);}
            found=current;
            selected=relocation;
        }
        current+=1u64;
    }
    if(found==none){return PdataResolution(row,CoffPdataStatus::Ready);}
    let symbol=input.symbol(input.context,selected.symbol);
    row.name=symbol.name;
    row.relocation=found;
    if(selected.kind!=3u64){row.kind=CoffPdataAddressKind::RelocationType;}
    else if(symbol.section<=0){row.kind=CoffPdataAddressKind::SectionRelative;}
    else{
        let section=u64(symbol.section)-1u64;
        if(section>=input.count){return PdataResolution(row,CoffPdataStatus::Target);}
        let target=input.section(input.context,section);
        let position=((symbol.value&0xffffffffu64)+u64(value))&0xffffffffu64;
        if(position>target.length){return PdataResolution(row,CoffPdataStatus::Outside);}
        row.section=section;
        row.offset=position;
        row.kind=CoffPdataAddressKind::Resolved;
    }
    if(!consumer.name(consumer.context,symbol.name)){return PdataResolution(row,CoffPdataStatus::Name);}
    return PdataResolution(row,CoffPdataStatus::Ready);
}

extern "C" CoffPdataStatus coff_pdata(CoffObservationInput input,CoffPdataConsumer consumer) on cpu
    requires nonzero(input.section) requires nonzero(input.symbol)
    requires nonzero(consumer.name) requires nonzero(consumer.record) {
    u64 section=0u64;
    while(section<input.count){
        let field=input.section(input.context,section);
        if(pdata_name(field.name)){
            if(field.bytes.length%12u64!=0u64){return CoffPdataStatus::Incomplete;}
            u64 offset=0u64;
            while(offset<field.bytes.length){
                let first=resolve_pdata(input,field,offset,consumer);
                if(first.status!=CoffPdataStatus::Ready){return first.status;}
                let last=resolve_pdata(input,field,offset+4u64,consumer);
                if(last.status!=CoffPdataStatus::Ready){return last.status;}
                let unwind=resolve_pdata(input,field,offset+8u64,consumer);
                if(unwind.status!=CoffPdataStatus::Ready){return unwind.status;}
                CoffPdataRangeKind kind=CoffPdataRangeKind::Unresolved;
                if(first.row.kind==CoffPdataAddressKind::Resolved&&last.row.kind==CoffPdataAddressKind::Resolved){
                    if(first.row.section!=last.row.section){kind=CoffPdataRangeKind::CrossSection;}
                    else{
                        if(first.row.offset>last.row.offset){return CoffPdataStatus::Reversed;}
                        kind=CoffPdataRangeKind::Resolved;
                    }
                }
                let addresses=array<CoffPdataAddress,3>(first.row,last.row,unwind.row);
                consumer.record(consumer.context,section,offset,address_of(addresses[0]),kind);
                offset+=12u64;
            }
        }
        section+=1u64;
    }
    return CoffPdataStatus::Ready;
}

void query_ascii<const N:u32>(ArtifactSink sink,read array<u8,N> text) on cpu
    requires nonzero(sink.append) {
    sink.append(sink.context,address_of(text[0]),u64(N));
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
extern "C" CoffQuerySelection select_coff_report(CoffQueryTarget target,u64 sections,u64 symbols,address context,
    cfn<CoffQuerySymbol,address,u64> symbol) on cpu requires nonzero(symbol) {
    CoffQuerySelection selected=CoffQuerySelection(0u64,0u64,0u64,CoffReportStatus::Ready);
    if(target.kind==CoffQueryKind::CodeSections){return selected;}
    if(target.kind==CoffQueryKind::Section){
        selected.number=target.number;
        if(target.number==0u64||target.number>sections){selected.status=CoffReportStatus::Outside;}
        return selected;
    }
    u64 next=0u64;
    bool found=false;
    i64 section=i64(0);
    while(next<symbols){
        let row=symbol(context,next);
        if(row.function!=0u64&&query_equal(row.name,target.name)){
            if(found){selected.status=CoffReportStatus::Ambiguous;return selected;}
            selected.symbol=next;
            selected.value=row.value;
            section=row.section;
            found=true;
        }
        next=row.next;
    }
    if(!found){selected.status=CoffReportStatus::Missing;}
    else if(section<=i64(0)||u64(section)>sections){selected.status=CoffReportStatus::Undefined;}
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
CoffObservationRelocation query_relocation(EncodedBytes records,u64 index) on cpu {
    return unsafe_position<CoffObservationRelocation>(at(records.data,index*size_of<CoffObservationRelocation>()));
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
    requires nonzero(sink.append) requires nonzero(physical.symbol) {
    query_ascii(sink,"{\"addend\":");decimal(sink,u64(row.addend));
    query_ascii(sink,",\"status\":");
    if(row.kind==CoffPdataAddressKind::NoRelocation){query_ascii(sink,"\"no_relocation\"");}
    else if(row.kind==CoffPdataAddressKind::RelocationType){query_ascii(sink,"\"relocation_type_not_supported\"");}
    else if(row.kind==CoffPdataAddressKind::SectionRelative){query_ascii(sink,"\"symbol_not_section_relative\"");}
    else{query_ascii(sink,"\"resolved\"");}
    query_ascii(sink,",\"relocation\":");
    if(row.relocation<section.relocations.length){
        let relocation=query_relocation(section.relocations,row.relocation);
        let symbol=physical.symbol(physical.context,relocation.symbol);
        query_relocation_row(sink,relocation,CoffObservationSymbol(row.name,symbol.section,symbol.value));
    }else{query_ascii(sink,"null");}
    query_ascii(sink,",\"position\":");
    if(row.kind==CoffPdataAddressKind::Resolved){
        query_ascii(sink,"{\"section_number\":");decimal(sink,row.section+1u64);
        query_ascii(sink,",\"offset_bytes\":");decimal(sink,row.offset);query_ascii(sink,"}");
    }else{query_ascii(sink,"null");}
    query_ascii(sink,"}");
}
extern "C" void write_coff_pdata_row(CoffObservationInput physical,ArtifactSink sink,u64 section,u64 offset,
    address addresses,CoffPdataRangeKind kind) on cpu
    requires nonzero(sink.append) requires nonzero(physical.section) requires nonzero(physical.symbol) {
    let row=physical.section(physical.context,section);
    query_ascii(sink,"{\"section_number\":");decimal(sink,section+1u64);
    query_ascii(sink,",\"offset_bytes\":");decimal(sink,offset);
    query_ascii(sink,",\"record_bytes\":");json_hex(sink,query_slice(row.bytes,offset,offset+12u64));
    query_ascii(sink,",\"status\":");
    if(kind==CoffPdataRangeKind::Resolved){query_ascii(sink,"\"resolved\"");}
    else if(kind==CoffPdataRangeKind::CrossSection){query_ascii(sink,"\"cross_section_range\"");}
    else{query_ascii(sink,"\"unresolved\"");}
    query_ascii(sink,",\"begin\":");
    query_pdata_address(sink,row,physical,unsafe_position<CoffPdataAddress>(addresses));
    query_ascii(sink,",\"end\":");
    query_pdata_address(sink,row,physical,unsafe_position<CoffPdataAddress>(at(addresses,size_of<CoffPdataAddress>())));
    query_ascii(sink,",\"unwind\":");
    query_pdata_address(sink,row,physical,unsafe_position<CoffPdataAddress>(at(addresses,2u64*size_of<CoffPdataAddress>())));
    query_ascii(sink,"}");
}

bool query_symbols(CoffQueryInput input,ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(input.symbol) requires nonzero(input.name) {
    u64 index=0u64;
    while(index<input.symbol_count){
        let row=input.symbol(input.context,index);
        if(!input.name(input.context,row.name)){return false;}
        let begin=input.symbols_offset+index*18u64;
        let end=input.symbols_offset+row.next*18u64;
        if(index!=0u64){query_ascii(sink,",");}
        query_ascii(sink,"{\"symbol_index\":");decimal(sink,index);
        query_ascii(sink,",\"file_offset_bytes\":");decimal(sink,begin);
        query_ascii(sink,",\"name\":");json_string(sink,row.name);
        query_ascii(sink,",\"name_bytes\":");json_hex(sink,row.name);
        query_ascii(sink,",\"section_number\":");query_number(sink,row.section);
        query_ascii(sink,",\"value\":");decimal(sink,row.value);
        query_ascii(sink,",\"storage_class\":");decimal(sink,row.storage);
        query_ascii(sink,",\"function\":");query_bool(sink,row.function!=0u64);
        query_ascii(sink,",\"record_bytes\":");json_hex(sink,query_slice(input.artifact,begin,begin+18u64));
        query_ascii(sink,",\"auxiliary_count\":");decimal(sink,row.auxiliary);
        query_ascii(sink,",\"auxiliary_bytes\":");json_hex(sink,query_slice(input.artifact,begin+18u64,end));
        query_ascii(sink,"}");
        index=row.next;
    }
    return true;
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
    CoffQueryRegionRow row,inout bool emitted) on cpu requires nonzero(sink.append) requires nonzero(input.decode) {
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
            if(!input.decode(input.context,section,row.start,raw,sink)){return false;}
        }else{query_ascii(sink,"null");}
        if(row.pdata!=0u64){
            query_ascii(sink,",\"pdata_section_number\":");decimal(sink,row.pdata);
            query_ascii(sink,",\"pdata_record_offset_bytes\":");decimal(sink,row.record);
        }
    }
    query_ascii(sink,"}");
    return true;
}
CoffReportResult query_regions(CoffQueryInput input,ArtifactSink sink,u64 index,CoffObservationSection section,CoffQueryLayout layout,
    CoffQueryRange range) on cpu requires nonzero(sink.append) requires nonzero(input.decode) {
    if(range.source!=0&&layout.view.kind==CoffLayoutKind::Missing){
        query_ascii(sink,"null");return CoffReportResult(CoffReportStatus::Ready,CoffMaterialStatus::Ready);
    }
    query_ascii(sink,"[");
    bool emitted=false;
    u64 end=0u64;
    u64 i=0u64;
    if(layout.view.kind!=CoffLayoutKind::Missing){
        let ranges=coff_layout_ranges(layout.view,section.bytes.length,section.spans);
        if(ranges.status!=CoffMaterialStatus::Ready){return CoffReportResult(CoffReportStatus::Layout,ranges.status);}
        let kind=layout.view.kind==CoffLayoutKind::Function ? CoffQueryRegion::Runtime : CoffQueryRegion::Generated;
        if(!query_region(input,sink,index,section.bytes,range,CoffQueryRegionRow(kind,0u64,ranges.main_end,0u64,0u64),emitted)){
            return CoffReportResult(CoffReportStatus::Typed,CoffMaterialStatus::Ready);
        }
        end=ranges.main_end;
        while(i<layout.view.tails.length){
            let tail=unsafe_position<NativeTailRegion>(at(layout.view.tails.data,i*size_of<NativeTailRegion>()));
            CoffQueryRegion type=tail.kind==NativeTailKind::StackProbe ? CoffQueryRegion::StackProbe
                : (tail.kind==NativeTailKind::Alignment ? CoffQueryRegion::Alignment : CoffQueryRegion::Literal);
            if(!query_region(input,sink,index,section.bytes,range,CoffQueryRegionRow(type,end,tail.end,0u64,0u64),emitted)){
                return CoffReportResult(CoffReportStatus::Typed,CoffMaterialStatus::Ready);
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
                return CoffReportResult(CoffReportStatus::Typed,CoffMaterialStatus::Ready);
            }
            end=max(end,row.end);
            i+=1u64;
        }
        if(end<section.bytes.length){
            query_region(input,sink,index,section.bytes,range,CoffQueryRegionRow(CoffQueryRegion::Unclassified,end,section.bytes.length,0u64,0u64),emitted);
        }
    }
    query_ascii(sink,"]");
    return CoffReportResult(CoffReportStatus::Ready,CoffMaterialStatus::Ready);
}
void query_generation(ArtifactSink sink,CoffQueryLayout layout) on cpu requires nonzero(sink.append) {
    if(layout.view.kind==CoffLayoutKind::Startup){query_ascii(sink,"{\"reason\":\"application_startup\"}");}
    else if(layout.view.kind==CoffLayoutKind::ImportThunk){query_ascii(sink,"{\"reason\":\"import_thunk\"}");}
    else if(layout.view.kind==CoffLayoutKind::ResourceFactory){query_ascii(sink,"{\"reason\":\"resource_factory\"}");}
    else if(layout.view.kind==CoffLayoutKind::Print){
        query_ascii(sink,"{\"reason\":\"scalar_output\",\"scalar\":");json_string(sink,layout.scalar);query_ascii(sink,"}");
    }else{query_ascii(sink,"null");}
}
void query_references(ArtifactSink sink,CoffQueryInput input,CoffQueryLayout layout) on cpu
    requires nonzero(sink.append) requires nonzero(input.reference) {
    if(layout.has_references==0){query_ascii(sink,"null");return;}
    query_ascii(sink,"[");
    u64 index=0u64;
    while(index<layout.references.length){
        if(index!=0u64){query_ascii(sink,",");}
        let row=input.reference(layout.references.data,index);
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
    on cpu requires nonzero(sink.append) requires nonzero(input.name) requires nonzero(input.section) requires nonzero(input.layout)
    requires nonzero(input.decode) requires nonzero(input.physical.symbol) requires nonzero(input.reference) {
    if(!input.name(input.context,row.name)){return CoffReportResult(CoffReportStatus::Typed,CoffMaterialStatus::Ready);}
    query_ascii(sink,"{\"section_number\":");decimal(sink,index+1u64);
    query_ascii(sink,",\"name\":");json_string(sink,row.name);
    if(range.source==0){
        let file=input.section(input.context,index);
        query_ascii(sink,",\"header_file_offset_bytes\":");decimal(sink,20u64+index*40u64);
        query_ascii(sink,",\"data_file_offset_bytes\":");decimal(sink,address_bits(row.bytes.data)-address_bits(input.artifact.data));
        query_ascii(sink,",\"relocation_table_file_offset_bytes\":");decimal(sink,file.relocation_offset);
        query_ascii(sink,",\"header_bytes\":");json_hex(sink,query_slice(input.headers,index*40u64,(index+1u64)*40u64));
        query_ascii(sink,",\"characteristics\":");decimal(sink,row.flags);
        query_ascii(sink,",\"byte_length\":");decimal(sink,row.bytes.length);
        query_ascii(sink,",\"relocation_count\":");decimal(sink,row.relocations.length);
        query_ascii(sink,",\"selected\":");query_bool(sink,selected);
        if(file.zero_fill!=0u64){query_ascii(sink,",\"zero_fill_bytes\":");decimal(sink,file.zero_fill);}
        if(!selected){query_ascii(sink,"}");return CoffReportResult(CoffReportStatus::Ready,CoffMaterialStatus::Ready);}
        query_ascii(sink,",\"bytes\":");json_hex(sink,row.bytes);
    }else{query_ascii(sink,",\"byte_length\":");decimal(sink,row.bytes.length);}
    let layout=input.layout(input.context,index);
    query_ascii(sink,",\"regions\":");
    let regions=query_regions(input,sink,index,row,layout,range);
    if(regions.status!=CoffReportStatus::Ready){return regions;}
    if(range.source==0){
        query_ascii(sink,",\"relocations\":[");
        u64 relocation=0u64;
        while(relocation<row.relocations.length){
            let entry=query_relocation(row.relocations,relocation);
            let symbol=input.physical.symbol(input.physical.context,entry.symbol);
            if(!input.name(input.context,symbol.name)){return CoffReportResult(CoffReportStatus::Typed,CoffMaterialStatus::Ready);}
            if(relocation!=0u64){query_ascii(sink,",");}
            query_relocation_row(sink,entry,symbol);
            relocation+=1u64;
        }
        query_ascii(sink,"]");
    }
    query_ascii(sink,",\"generation\":");query_generation(sink,layout);
    query_ascii(sink,",\"function_abi\":");write_saved_source(layout.sources.abi,range.start,range.end,range.source,0,sink);
    query_ascii(sink,",\"operation_ranges\":");write_saved_source(layout.sources.operations,range.start,range.end,range.source,1,sink);
    if(range.source==0){query_ascii(sink,",\"tail_references\":");query_references(sink,input,layout);}
    query_ascii(sink,"}");
    return CoffReportResult(CoffReportStatus::Ready,CoffMaterialStatus::Ready);
}
extern "C" CoffReportResult write_coff_report(CoffQueryInput input,CoffQueryRange range,CoffQueryTarget target,
    CoffQuerySelection selected,ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(input.physical.section) requires nonzero(input.physical.symbol)
    requires nonzero(input.symbol) requires nonzero(input.section) requires nonzero(input.layout) requires nonzero(input.reference)
    requires nonzero(input.name) requires nonzero(input.decode) {
    if(range.source==0){query_ascii(sink,"{\"kind\":\"coff_code\",\"artifact_sha256\":");}
    else{query_ascii(sink,"{\"kind\":\"coff_source_ranges\",\"artifact_sha256\":");}
    array<u8,32> digest;
    sha256(input.artifact.data,input.artifact.length,address_of(digest[0]));
    json_hex(sink,EncodedBytes(address_of(digest[0]),32u64));
    if(range.source==0){
        query_ascii(sink,",\"bitness\":64,\"address_basis\":\"section_relative\",\"header_bytes\":");
        json_hex(sink,query_slice(input.artifact,0u64,20u64));
        query_ascii(sink,",\"symbol_table_file_offset_bytes\":");decimal(sink,input.symbols_offset);
        query_ascii(sink,",\"string_table_file_offset_bytes\":");decimal(sink,address_bits(input.strings.data)-address_bits(input.artifact.data));
        query_ascii(sink,",\"string_table_bytes\":");json_hex(sink,input.strings);
    }else{
        query_ascii(sink,",\"address_basis\":\"section_relative\",\"range_unit\":\"byte\",\"range_kind\":\"half_open\",\"start_byte\":");
        decimal(sink,range.start);query_ascii(sink,",\"end_byte\":");decimal(sink,range.end);
    }
    query_ascii(sink,",\"selection\":");query_selection(sink,target,selected);
    if(range.source==0){
        query_ascii(sink,",\"symbol_record_count\":");decimal(sink,input.symbol_count);
        query_ascii(sink,",\"symbols\":[");
        if(!query_symbols(input,sink)){return CoffReportResult(CoffReportStatus::Typed,CoffMaterialStatus::Ready);}
        query_ascii(sink,"],\"function_tables\":[");
        sink.append(sink.context,input.records.data,input.records.length);
        query_ascii(sink,"]");
    }
    query_ascii(sink,",\"sections\":[");
    bool first=true;
    u64 index=0u64;
    while(index<input.physical.count){
        let row=input.physical.section(input.physical.context,index);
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
    if(range.source==0&&input.material!=0){query_ascii(sink,",\"code_observations\":\"matched\"");}
    query_ascii(sink,"}");
    return CoffReportResult(CoffReportStatus::Ready,CoffMaterialStatus::Ready);
}
