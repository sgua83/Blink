module bootstrap.source_observation;
import blink.text_core;
import blink.windows.native_rows;

void wire_word(ArtifactSink sink,u64 word) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(word),8u64);
}

void wire_tag(ArtifactSink sink,u32 tag) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(tag),4u64);
}

void wire_bool(ArtifactSink sink,bool present) on cpu requires nonzero(sink.append) {
    let tag=u8(present ? 1 : 0);
    sink.append(sink.context,address_of(tag),1u64);
}

void wire_text(ArtifactSink sink,EncodedBytes bytes) on cpu requires nonzero(sink.append) {
    wire_word(sink,bytes.length);
    sink.append(sink.context,bytes.data,bytes.length);
}

void wire_optional_text(ArtifactSink sink,EncodedBytes bytes,bool present) on cpu requires nonzero(sink.append) {
    wire_bool(sink,present);
    if(present){wire_text(sink,bytes);}
}

void wire_position(ArtifactSink sink,SourcePoint point) on cpu requires nonzero(sink.append) {
    wire_bool(sink,true);
    wire_word(sink,point.line);
    wire_word(sink,point.column);
}

void wire_position_value(ArtifactSink sink,IrValue value) on cpu requires nonzero(sink.append) {
    let present=value.kind==ValueKind::Position;
    wire_bool(sink,present);
    if(present){
        wire_word(sink,value.word);
        wire_word(sink,value.detail);
    }
}

struct HexDigestCollector {
    array<u8,32> digest;
    u32 nibbles;
};

extern "C" void collect_hex_digest(address context,address data,u64 length) on cpu {
    HexDigestCollector state=unsafe_position<HexDigestCollector>(context);
    let base=address_of(state.digest[0]);
    u64 i=0u64;
    while(i<length){
        let b=unsafe_position<u8>(unsafe_address(address_bits(data)+i));
        u32 nibble=16;
        if(b>=u8(48)&&b<=u8(57)){nibble=u32(b-u8(48));}
        else if(b>=u8(97)&&b<=u8(102)){nibble=u32(b-u8(87));}
        else if(b>=u8(65)&&b<=u8(70)){nibble=u32(b-u8(55));}
        if(nibble<16&&state.nibbles<64){
            let slot=unsafe_address(address_bits(base)+u64(state.nibbles>>1));
            if((state.nibbles&1)==0){unsafe_position<u8>(slot)=u8(nibble<<4);}
            else{unsafe_position<u8>(slot)=unsafe_position<u8>(slot)|u8(nibble);}
            state.nibbles+=1;
        }
        i+=1u64;
    }
    unsafe_position<HexDigestCollector>(context)=state;
}

struct PathUnitCollector {
    Rows rows;
    u64 current;
    u32 width;
    u32 has_digit;
};

void flush_path_unit(inout PathUnitCollector state) on cpu {
    if(state.has_digit==0){return;}
    let stride=state.width==2 ? 2u64 : 1u64;
    if(!reserve_one(state.rows,stride)){abort_memory();}
    let slot=unsafe_address(address_bits(state.rows.data)+state.rows.count*stride);
    if(state.width==2){unsafe_position<u16>(slot)=u16(state.current);}
    else{unsafe_position<u8>(slot)=u8(state.current);}
    state.rows.count+=1u64;
    state.current=0u64;
    state.has_digit=0;
}

extern "C" void collect_path_units(address context,address data,u64 length) on cpu {
    PathUnitCollector state=unsafe_position<PathUnitCollector>(context);
    u64 i=0u64;
    while(i<length){
        let b=unsafe_position<u8>(unsafe_address(address_bits(data)+i));
        if(b>=u8(48)&&b<=u8(57)){
            state.current=state.current*10u64+u64(b-u8(48));
            state.has_digit=1;
        }else{
            flush_path_unit(state);
        }
        i+=1u64;
    }
    unsafe_position<PathUnitCollector>(context)=state;
}

IrValue row_value(read IrFields row,u32 index) on cpu {
    return unsafe_position<IrValue>(unsafe_address(address_bits(address_of(row.values[0]))+u64(index)*size_of<IrValue>()));
}

void wire_definition_row(ArtifactSink sink,IrFields row,bool declaration,IrHost host) on cpu
    requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(sink.append) {
    u32 shift=declaration ? 1 : 0;
    let module_val=row_value(row,0);
    let name_val=row_value(row,1);
    let path_val=row_value(row,2+shift);
    let digest_val=row_value(row,3+shift);
    let source_len=row_value(row,4+shift);
    let span_start=row_value(row,7+shift);
    let span_end=row_value(row,8+shift);
    let pos_first=row_value(row,11+shift);
    let pos_last=row_value(row,12+shift);
    let utf16_val=row_value(row,13+shift);
    let bytes_val=row_value(row,14+shift);

    wire_text(sink,EncodedBytes(module_val.data,module_val.word));
    wire_text(sink,EncodedBytes(name_val.data,name_val.word));
    wire_optional_text(sink,EncodedBytes(path_val.data,path_val.word),path_val.kind==ValueKind::Text);

    HexDigestCollector hex=HexDigestCollector(
        array<u8,32>(u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),
            u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),
            u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),
            u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),u8(0),u8(0)),
        0);
    let hex_sink=IrSink(address_of(hex),c_function(collect_hex_digest));
    host.raw(digest_val,address_of(hex_sink));
    sink.append(sink.context,address_of(hex.digest[0]),32u64);

    wire_word(sink,source_len.word);
    wire_word(sink,span_start.word);
    wire_word(sink,span_end.word);
    wire_position_value(sink,pos_first);
    wire_position_value(sink,pos_last);

    let is_utf16=utf16_val.kind==ValueKind::List;
    u32 path_kind=is_utf16 ? 0 : 1;
    u32 width=is_utf16 ? 2 : 1;
    PathUnitCollector units=PathUnitCollector(empty_rows(),0u64,width,0);
    let unit_sink=IrSink(address_of(units),c_function(collect_path_units));
    if(is_utf16){host.visit(utf16_val,address_of(unit_sink));}
    else if(bytes_val.kind==ValueKind::List){host.visit(bytes_val,address_of(unit_sink));}
    flush_path_unit(units);
    wire_tag(sink,path_kind);
    wire_word(sink,units.rows.count);
    if(units.rows.count!=0u64){
        sink.append(sink.context,units.rows.data,units.rows.count*u64(width));
    }
    free_bytes(units.rows.data);
}

void wire_inline_link(ArtifactSink sink,IrFields row,IrHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(sink.append) {
    let origin=row_value(row,0);
    let instance=row_value(row,1);
    let has_source=origin.kind==ValueKind::Record;
    wire_bool(sink,has_source);
    if(has_source){wire_definition_row(sink,host.project(origin),false,host);}
    wire_optional_text(sink,EncodedBytes(instance.data,instance.word),instance.kind==ValueKind::Text);
    wire_word(sink,row_value(row,4).word);
    wire_word(sink,row_value(row,5).word);
    wire_position_value(sink,row_value(row,8));
    wire_position_value(sink,row_value(row,9));
}

void wire_domain_link(ArtifactSink sink,IrFields row,IrHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(sink.append) {
    let transition=row_value(row,0);
    let origin=row_value(row,1);
    let instance=row_value(row,2);
    let target=row_value(row,3);
    let has_source=origin.kind==ValueKind::Record;
    wire_bool(sink,has_source);
    if(has_source){wire_definition_row(sink,host.project(origin),false,host);}
    wire_optional_text(sink,EncodedBytes(instance.data,instance.word),instance.kind==ValueKind::Text);
    wire_word(sink,row_value(row,6).word);
    wire_word(sink,row_value(row,7).word);
    wire_position_value(sink,row_value(row,10));
    wire_position_value(sink,row_value(row,11));
    wire_text(sink,EncodedBytes(target.data,target.word));
    wire_tag(sink,u32(transition.word));
}

extern "C" void write_source_range(EncodedBytes source,u64 start,u64 end,ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    wire_word(sink,start);
    wire_word(sink,end);
    let span=source_span(source.data,start,end);
    wire_position(sink,span.first);
    wire_position(sink,span.last);
}

extern "C" void write_source_site_row(IrFields row,IrHost host,ArtifactSink sink) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(sink.append) {
    let syntax=row_value(row,0);
    let origin=row_value(row,1);
    let instance=row_value(row,2);
    let inlines=row_value(row,4);
    let domains=row_value(row,6);
    wire_definition_row(sink,host.project(origin),false,host);
    wire_optional_text(sink,EncodedBytes(instance.data,instance.word),instance.kind==ValueKind::Text);
    wire_tag(sink,u32(syntax.word));
    wire_word(sink,inlines.word);
    u64 index=0u64;
    while(index<inlines.word){
        address item=unsafe_address(address_bits(inlines.data)+index*inlines.detail);
        wire_inline_link(sink,host.project(IrValue(item,0u64,0u64,ValueKind::Record,inlines.role)),host);
        index+=1u64;
    }
    wire_word(sink,domains.word);
    index=0u64;
    while(index<domains.word){
        address item=unsafe_address(address_bits(domains.data)+index*domains.detail);
        wire_domain_link(sink,host.project(IrValue(item,0u64,0u64,ValueKind::Record,domains.role)),host);
        index+=1u64;
    }
    wire_word(sink,row_value(row,9).word);
    wire_word(sink,row_value(row,10).word);
    wire_position_value(sink,row_value(row,13));
    wire_position_value(sink,row_value(row,14));
}

extern "C" void write_source_fact(SourceFactKind kind,address node,IrHost host,ArtifactSink sink) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(sink.append) {
    if(kind==SourceFactKind::Definition){
        wire_definition_row(sink,host.project(IrValue(node,0u64,0u64,ValueKind::Record,45)),false,host);
        return;
    }
    if(kind==SourceFactKind::Declaration){
        let row=host.project(IrValue(node,0u64,0u64,ValueKind::Record,46));
        wire_definition_row(sink,row,true,host);
        wire_tag(sink,u32(row_value(row,2).word));
        return;
    }
    write_source_site_row(host.project(IrValue(node,0u64,0u64,ValueKind::Record,49)),host,sink);
}
