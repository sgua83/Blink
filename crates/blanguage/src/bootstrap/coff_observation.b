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
