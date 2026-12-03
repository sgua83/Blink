module bootstrap.source_observation_read;

address at(address bytes,u64 offset) on cpu {
    return unsafe_address(address_bits(bytes)+offset);
}
u64 byte_at(address bytes,u64 offset) on cpu {
    return u64(unsafe_position<u8>(at(bytes,offset)));
}
struct Coordinates { u64 line; u64 column; };

// The decoded record borrows the existing material. A validation-only caller
// gets the same record boundary without building a second source tree.
struct Cursor {
    EncodedBytes input;
    u64 used;
    SourceFactStatus status;
    EncodedBytes bad_text;
};

// A decoder owns one cursor for this synchronous native read. Nested field
// readers borrow its address for the call and retain only ranges of the input.
void fail(address state,SourceFactStatus status) on cpu {
    let cursor=unsafe_position<Cursor>(state);
    unsafe_position<Cursor>(state)=Cursor(cursor.input,cursor.used,status,cursor.bad_text);
}

EncodedBytes take(address state,u64 size) on cpu {
    let cursor=unsafe_position<Cursor>(state);
    if(cursor.status!=SourceFactStatus::Ready){return EncodedBytes(address(),0u64);}
    if(size>0xffffffffffffffffu64-cursor.used){fail(state,SourceFactStatus::Overflow);return EncodedBytes(address(),0u64);}
    if(size>cursor.input.length-cursor.used){fail(state,SourceFactStatus::Truncated);return EncodedBytes(address(),0u64);}
    unsafe_position<Cursor>(state)=Cursor(cursor.input,cursor.used+size,cursor.status,cursor.bad_text);
    return EncodedBytes(at(cursor.input.data,cursor.used),size);
}

u64 read_unsigned<const W:u32 in {1,4,8}>(address state) on cpu {
    let bytes=take(state,u64(W));
    if(bytes.length==0u64){return 0u64;}
    u64 value=0u64;
    for(i in 0..W){value|=byte_at(bytes.data,u64(i))<<(u64(i)*8u64);}
    return value;
}

bool read_bool(address state) on cpu {
    let flag=read_unsigned<1>(state);
    if(flag>1u64){fail(state,SourceFactStatus::Boolean);}
    return flag==1u64;
}

extern "C" bool valid_source_utf8(EncodedBytes bytes) on cpu {
    u64 index=0u64;
    while(index<bytes.length){
        let first=byte_at(bytes.data,index);
        index+=1u64;
        if(first<128u64){continue;}
        if(first<194u64||first>244u64){return false;}
        let width=first<224u64 ? 1u64 : (first<240u64 ? 2u64 : 3u64);
        if(width>bytes.length-index){return false;}
        let second=byte_at(bytes.data,index);
        if(second<128u64||second>191u64){return false;}
        if((first==224u64&&second<160u64)||(first==237u64&&second>159u64)||
           (first==240u64&&second<144u64)||(first==244u64&&second>143u64)){return false;}
        u64 count=1u64;
        while(count<width){
            let tail=byte_at(bytes.data,index+count);
            if(tail<128u64||tail>191u64){return false;}
            count+=1u64;
        }
        index+=width;
    }
    return true;
}

EncodedBytes read_text(address state) on cpu {
    let size=read_unsigned<8>(state);
    let value=take(state,size);
    if(!valid_source_utf8(value)){
        let cursor=unsafe_position<Cursor>(state);
        unsafe_position<Cursor>(state)=Cursor(cursor.input,cursor.used,SourceFactStatus::Utf8,value);
    }
    return value;
}

struct TextOption { EncodedBytes bytes; bool present; };
TextOption read_optional_text(address state) on cpu {
    if(read_bool(state)){return TextOption(read_text(state),true);}
    return TextOption(EncodedBytes(address(),0u64),false);
}

struct PositionOption { Coordinates value; bool present; };
PositionOption read_position(address state) on cpu {
    if(read_bool(state)){
        let line=read_unsigned<8>(state);
        let column=read_unsigned<8>(state);
        return PositionOption(Coordinates(line,column),true);
    }
    return PositionOption(Coordinates(0u64,0u64),false);
}

struct SourceRange { u64 start; u64 end; PositionOption first; PositionOption last; };
SourceRange read_range(address state) on cpu {
    let start=read_unsigned<8>(state);
    let end=read_unsigned<8>(state);
    let first=read_position(state);
    let last=read_position(state);
    return SourceRange(start,end,first,last);
}

struct Definition {
    EncodedBytes module_name;
    EncodedBytes name;
    TextOption path;
    EncodedBytes digest;
    u64 length;
    SourceRange range;
    u64 path_kind;
    EncodedBytes path_bytes;
};
Definition read_definition(address state) on cpu {
    let module_name=read_text(state);
    let name=read_text(state);
    let path=read_optional_text(state);
    let digest=take(state,32u64);
    let length=read_unsigned<8>(state);
    let range=read_range(state);
    let kind=read_unsigned<4>(state);
    EncodedBytes units=EncodedBytes(address(),0u64);
    if(unsafe_position<Cursor>(state).status==SourceFactStatus::Ready){
        if(kind>1u64){fail(state,SourceFactStatus::Path);}
        else{
            let width=kind==0u64 ? 2u64 : 1u64;
            let count=read_unsigned<8>(state);
            if(unsafe_position<Cursor>(state).status==SourceFactStatus::Ready){
                let cursor=unsafe_position<Cursor>(state);
                if(count>(cursor.input.length-cursor.used)/width){fail(state,SourceFactStatus::Truncated);}
                else{units=take(state,count*width);}
            }
        }
    }
    return Definition(module_name,name,path,digest,length,range,kind,units);
}

u64 variant(address state,u64 limit,SourceFactStatus invalid) on cpu {
    let value=read_unsigned<4>(state);
    if(value>=limit){fail(state,invalid);}
    return value;
}

void ascii<const N:u32>(ArtifactSink sink,read array<u8,N> bytes) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(bytes[0]),u64(N));
}

void optional_text(ArtifactSink sink,TextOption text) on cpu requires nonzero(sink.append) {
    if(text.present){json_string(sink,text.bytes);}
    else{ascii(sink,"null");}
}

void json_position(ArtifactSink sink,PositionOption position) on cpu requires nonzero(sink.append) {
    if(!position.present){ascii(sink,"null");return;}
    ascii(sink,"{\"line\":");
    decimal(sink,position.value.line);
    ascii(sink,",\"column\":");
    decimal(sink,position.value.column);
    ascii(sink,"}");
}

void json_range(ArtifactSink sink,SourceRange range) on cpu requires nonzero(sink.append) {
    ascii(sink,"\"span_unit\":\"utf8_byte\",\"span_range\":\"half_open\",\"start_byte\":");
    decimal(sink,range.start);
    ascii(sink,",\"end_byte\":");
    decimal(sink,range.end);
    ascii(sink,",\"column_unit\":\"unicode_scalar\",\"position_base\":1,\"start\":");
    json_position(sink,range.first);
    ascii(sink,",\"end\":");
    json_position(sink,range.last);
}

void json_definition(ArtifactSink sink,Definition value,bool declaration,u64 representation) on cpu
    requires nonzero(sink.append) {
    if(declaration){ascii(sink,"{\"kind\":\"source_declaration\",\"module\":");}
    else{ascii(sink,"{\"kind\":\"source_definition\",\"module\":");}
    json_string(sink,value.module_name);
    if(declaration){ascii(sink,",\"declaration\":");}
    else{ascii(sink,",\"definition\":");}
    json_string(sink,value.name);
    if(declaration){
        if(representation==0u64){ascii(sink,",\"representation\":\"source\"");}
        else{ascii(sink,",\"representation\":\"compiled_interface\"");}
    }
    ascii(sink,",\"source_path\":");
    optional_text(sink,value.path);
    ascii(sink,",\"source_sha256\":");
    json_hex(sink,value.digest);
    ascii(sink,",\"source_bytes\":");
    decimal(sink,value.length);
    ascii(sink,",");
    json_range(sink,value.range);
    let width=value.path_kind==0u64 ? 2u64 : 1u64;
    if(value.path_kind==0u64){ascii(sink,",\"path_utf16\":[");}
    else{ascii(sink,",\"path_bytes\":[");}
    u64 index=0u64;
    while(index<value.path_bytes.length){
        if(index!=0u64){ascii(sink,",");}
        u64 unit=byte_at(value.path_bytes.data,index);
        if(width==2u64){unit|=byte_at(value.path_bytes.data,index+1u64)<<8u64;}
        decimal(sink,unit);
        index+=width;
    }
    ascii(sink,"]}");
}

void read_link(address state,ArtifactSink sink,bool render,bool domain) on cpu
    requires nonzero(sink.append) {
    let present=read_bool(state);
    Definition definition;
    if(present){definition=read_definition(state);}
    let instance=read_optional_text(state);
    let range=read_range(state);
    EncodedBytes target=EncodedBytes(address(),0u64);
    u64 transition=0u64;
    if(domain){
        target=read_text(state);
        transition=variant(state,2u64,SourceFactStatus::Transition);
    }
    if(!render||unsafe_position<Cursor>(state).status!=SourceFactStatus::Ready){return;}
    if(domain){
        ascii(sink,"{\"kind\":\"domain_site\",\"transition\":");
        if(transition==0u64){ascii(sink,"\"expanded\"");}
        else{ascii(sink,"\"compiled\"");}
    }else{ascii(sink,"{\"kind\":\"inline_site\"");}
    ascii(sink,",\"definition\":");
    if(present){json_definition(sink,definition,false,0u64);}
    else{ascii(sink,"null");}
    ascii(sink,",\"instance\":");
    optional_text(sink,instance);
    if(domain){
        ascii(sink,",\"target\":");
        json_string(sink,target);
    }
    ascii(sink,",");
    json_range(sink,range);
    ascii(sink,"}");
}

void read_links(address state,ArtifactSink sink,bool render,bool domain) on cpu
    requires nonzero(sink.append) {
    let count=read_unsigned<8>(state);
    u64 index=0u64;
    while(index<count&&unsafe_position<Cursor>(state).status==SourceFactStatus::Ready){
        if(render&&index!=0u64){ascii(sink,",");}
        read_link(state,sink,render,domain);
        index+=1u64;
    }
}

void read_site(address state,Definition definition,ArtifactSink sink,bool render) on cpu
    requires nonzero(sink.append) {
    let instance=read_optional_text(state);
    let syntax=variant(state,4u64,SourceFactStatus::Syntax);
    if(unsafe_position<Cursor>(state).status!=SourceFactStatus::Ready){return;}
    if(render){
        ascii(sink,"{\"kind\":\"source_syntax\",\"syntax\":");
        if(syntax==0u64){ascii(sink,"\"statement\"");}
        else if(syntax==1u64){ascii(sink,"\"expression\"");}
        else if(syntax==2u64){ascii(sink,"\"place\"");}
        else{ascii(sink,"\"parameter\"");}
        ascii(sink,",\"definition\":");
        json_definition(sink,definition,false,0u64);
        ascii(sink,",\"instance\":");
        optional_text(sink,instance);
        ascii(sink,",\"inlined_at_order\":\"outermost_first\",\"inlined_at\":[");
    }
    read_links(state,sink,render,false);
    if(render){ascii(sink,"],\"domain_path_order\":\"outermost_first\",\"domain_path\":[");}
    read_links(state,sink,render,true);
    let range=read_range(state);
    if(render&&unsafe_position<Cursor>(state).status==SourceFactStatus::Ready){
        ascii(sink,"],");
        json_range(sink,range);
        ascii(sink,"}");
    }
}

extern "C" SourceFactRead read_source_fact(SourceFactKind kind,EncodedBytes input,u64 start,ArtifactSink sink,u32 output) on cpu
    requires nonzero(sink.append) {
    Cursor cursor=Cursor(input,start,SourceFactStatus::Ready,EncodedBytes(address(),0u64));
    let state=address_of(cursor);
    let render=output!=0;
    if(kind==SourceFactKind::Range){
        let range=read_range(state);
        if(render&&unsafe_position<Cursor>(state).status==SourceFactStatus::Ready){json_range(sink,range);}
    }else{
        let definition=read_definition(state);
        if(kind==SourceFactKind::Site){read_site(state,definition,sink,render);}
        else{
            let declaration=kind==SourceFactKind::Declaration;
            u64 representation=0u64;
            if(declaration){representation=variant(state,2u64,SourceFactStatus::Representation);}
            if(render&&unsafe_position<Cursor>(state).status==SourceFactStatus::Ready){json_definition(sink,definition,declaration,representation);}
        }
    }
    let result=unsafe_position<Cursor>(state);
    return SourceFactRead(result.used,result.bad_text,result.status);
}
