module bootstrap.archive;
import blink.windows.coff;

const u64 ARCHIVE_SIGNATURE = 0x0a3e686372613c21u64;
const u64 MEMBER_HEADER_BYTES = 60u64;

u32 signature_byte(u64 index) on cpu {
    return u32((ARCHIVE_SIGNATURE >> (index * 8u64)) & 255u64);
}

void put(address bytes,u64 at,u32 value) on cpu {
    unsafe_position<u8>(unsafe_address(address_bits(bytes)+at))=u8(value);
}
address member_address(ArchiveInput input,u64 at) on cpu {
    return unsafe_address(address_bits(input.members)+at*MEMBER_BYTES);
}
ArchiveMember member_at(ArchiveInput input,u64 at) on cpu {
    return unsafe_position<ArchiveMember>(member_address(input,at));
}
ArchiveSymbol symbol_at(address symbols,u64 at) on cpu {
    return unsafe_position<ArchiveSymbol>(unsafe_address(address_bits(symbols)+at*SYMBOL_BYTES));
}
void symbol_put(address symbols,u64 at,ArchiveSymbol value) on cpu {
    unsafe_position<ArchiveSymbol>(unsafe_address(address_bits(symbols)+at*SYMBOL_BYTES))=value;
}
u64 member_span(u64 bytes) on cpu {return MEMBER_HEADER_BYTES+bytes+bytes%2u64;}
ArchiveLayout invalid(u32 code) on cpu {return ArchiveLayout(0u64,0u64,0u64,0u64,code);}

ArchiveLayout layout(ArchiveInput input) on cpu {
    if(input.symbol_count>4294967295u64){return invalid(3);}
    if(input.member_count>4294967295u64){return invalid(4);}
    u64 strings=0u64;
    u64 i=0u64;
    while(i<input.symbol_count){
        ArchiveSymbol symbol=symbol_at(input.symbols,i);
        if(symbol.member>=65535u64){return invalid(5);}
        strings+=symbol.name_length+1u64;i+=1u64;
    }
    u64 names=0u64;i=0u64;
    while(i<input.member_count){
        names+=member_at(input,i).name_length+1u64;i+=1u64;
    }
    u64 first=4u64+4u64*input.symbol_count+strings;
    u64 second=8u64+4u64*input.member_count+2u64*input.symbol_count+strings;
    if(first>9999999999u64 || second>9999999999u64 || names>9999999999u64){return invalid(1);}
    u64 at=8u64+member_span(first)+member_span(second)+member_span(names);
    i=0u64;
    while(i<input.member_count){
        address row=member_address(input,i);
        u64 length=unsafe_position<ArchiveMember>(row).byte_length;
        if(at>4294967295u64){return invalid(2);}
        if(length>9999999999u64){return invalid(1);}
        unsafe_position<ArchiveMember>(row).offset=at;
        at+=member_span(length);i+=1u64;
    }
    return ArchiveLayout(at,first,second,names,0);
}
void copy(address out,u64 at,address bytes,u64 length) on cpu {
    u64 i=0u64;while(i<length){unsafe_position<u8>(unsafe_address(address_bits(out)+at+i))=unsafe_position<u8>(unsafe_address(address_bits(bytes)+i));i+=1u64;}
}
void le32(address out,u64 at,u64 value) on cpu {
    u32 i=0;while(i<4){put(out,at+u64(i),u32(value>>u64(i*8))&255);i+=1;}
}
void be32(address out,u64 at,u64 value) on cpu {
    u32 i=0;while(i<4){put(out,at+u64(i),u32(value>>u64((3-i)*8))&255);i+=1;}
}
u64 digits(u64 value) on cpu {
    u64 remaining=value;u64 count=1u64;while(remaining>=10u64){remaining/=10u64;count+=1u64;}return count;
}
void decimal(address out,u64 at,u64 value) on cpu {
    u64 remaining=value;u64 count=digits(value);
    while(count>0u64){count-=1u64;put(out,at+count,48+u32(remaining%10u64));remaining/=10u64;}
}
void header(address out,u64 at,u64 size,u32 kind,u64 name) on cpu {
    u64 i=0u64;while(i<MEMBER_HEADER_BYTES){put(out,at+i,32);i+=1u64;}
    put(out,at,47);
    if(kind==1){put(out,at+1u64,47);}
    else if(kind==2){decimal(out,at+1u64,name);}
    put(out,at+16u64,48);put(out,at+40u64,48);decimal(out,at+48u64,size);
    put(out,at+58u64,96);put(out,at+59u64,10);
    if(size%2u64!=0u64){put(out,at+MEMBER_HEADER_BYTES+size,10);}
}
i32 compare_names(ArchiveSymbol left,ArchiveSymbol right) on cpu {
    u64 count=left.name_length;if(right.name_length<count){count=right.name_length;}
    u64 i=0u64;
    while(i<count){
        u32 a=u32(unsafe_position<u8>(unsafe_address(address_bits(left.name)+i)));u32 b=u32(unsafe_position<u8>(unsafe_address(address_bits(right.name)+i)));
        if(a<b){return i32(-1);}if(a>b){return i32(1);}i+=1u64;
    }
    if(left.name_length<right.name_length){return i32(-1);}if(left.name_length>right.name_length){return i32(1);}
    return i32(0);
}
bool later(ArchiveSymbol left,ArchiveSymbol right,bool input_order) on cpu {
    i32 order=compare_names(left,right);
    if(order!=i32(0)){return order>i32(0);}
    // Directory names borrow one immutable string table. Their addresses
    // retain the original directory order when identical names are sorted.
    if(input_order){return address_bits(left.name)>address_bits(right.name);}
    return left.member>right.member;
}
void exchange(address symbols,u64 left,u64 right) on cpu {
    ArchiveSymbol a=symbol_at(symbols,left);ArchiveSymbol b=symbol_at(symbols,right);
    symbol_put(symbols,left,b);symbol_put(symbols,right,a);
}
void sift(address symbols,u64 root,u64 end,bool input_order) on cpu {
    u64 parent=root;
    u64 child=parent*2u64+1u64;
    while(child<end){
        if(child+1u64<end && later(symbol_at(symbols,child+1u64),symbol_at(symbols,child),input_order)){child+=1u64;}
        if(!later(symbol_at(symbols,child),symbol_at(symbols,parent),input_order)){return;}
        exchange(symbols,parent,child);parent=child;child=parent*2u64+1u64;
    }
}
void sort_symbols(address symbols,u64 count,bool input_order) on cpu {
    u64 at=count/2u64;
    while(at>0u64){at-=1u64;sift(symbols,at,count,input_order);}
    u64 end=count;
    while(end>1u64){end-=1u64;exchange(symbols,0u64,end);sift(symbols,0u64,end,input_order);}
}
void encode(ArchiveInput input,ArchiveLayout layout,address out) on cpu {
    for (index in 0..8) {
        put(out, u64(index), signature_byte(u64(index)));
    }
    u64 first=8u64;header(out,first,layout.first,0,0u64);
    u64 at=first+MEMBER_HEADER_BYTES;be32(out,at,input.symbol_count);at+=4u64;
    u64 name_at=at+4u64*input.symbol_count;
    u64 i=0u64;
    while(i<input.symbol_count){
        ArchiveSymbol symbol=symbol_at(input.symbols,i);ArchiveMember member=member_at(input,symbol.member);
        be32(out,at,member.offset);at+=4u64;
        copy(out,name_at,symbol.name,symbol.name_length);
        name_at+=symbol.name_length;put(out,name_at,0);name_at+=1u64;i+=1u64;
    }
    sort_symbols(input.symbols,input.symbol_count,false);
    u64 second=first+member_span(layout.first);header(out,second,layout.second,0,0u64);
    at=second+MEMBER_HEADER_BYTES;le32(out,at,input.member_count);at+=4u64;i=0u64;
    while(i<input.member_count){ArchiveMember member=member_at(input,i);le32(out,at,member.offset);at+=4u64;i+=1u64;}
    le32(out,at,input.symbol_count);at+=4u64;i=0u64;
    name_at=at+2u64*input.symbol_count;
    while(i<input.symbol_count){
        ArchiveSymbol symbol=symbol_at(input.symbols,i);u64 index=symbol.member+1u64;
        put(out,at,u32(index)&255);put(out,at+1u64,u32(index>>8u64)&255);at+=2u64;
        copy(out,name_at,symbol.name,symbol.name_length);
        name_at+=symbol.name_length;put(out,name_at,0);name_at+=1u64;i+=1u64;
    }
    u64 names=second+member_span(layout.second);header(out,names,layout.names,1,0u64);
    u64 name_start=names+MEMBER_HEADER_BYTES;at=name_start;i=0u64;
    while(i<input.member_count){
        ArchiveMember member=member_at(input,i);
        header(out,member.offset,member.byte_length,2,at-name_start);
        copy(out,at,member.name,member.name_length);
        at+=member.name_length;put(out,at,0);at+=1u64;i+=1u64;
    }
}


extern "C" address realloc(address bytes,u64 size) on cpu from "ucrtbase.dll";
struct WriteBuffer {address bytes;u64 count;u64 capacity;};
struct ArchiveWriter {WriteBuffer members;WriteBuffer symbols;bool allocation_failed;};

bool extend(inout WriteBuffer buffer,u64 stride) on cpu requires nonzero(stride) {
    if(buffer.count<buffer.capacity){return true;}
    u64 limit=18446744073709551615u64/stride;
    if(buffer.count==limit){return false;}
    u64 capacity=buffer.count+1u64;
    if(buffer.capacity<=limit/2u64 && buffer.capacity*2u64>capacity){
        capacity=buffer.capacity*2u64;
    }
    address bytes=realloc(buffer.bytes,capacity*stride);
    if(address_bits(bytes)==0u64){return false;}
    buffer.bytes=bytes;
    buffer.capacity=capacity;
    return true;
}

extern "C" void declare_symbol(address writer,address name,u64 length) on cpu {
    ArchiveWriter state=unsafe_position<ArchiveWriter>(writer);
    if(state.allocation_failed){return;}
    if(extend(state.symbols,SYMBOL_BYTES)){
        symbol_put(state.symbols.bytes,state.symbols.count,ArchiveSymbol(name,length,state.members.count));
        state.symbols.count+=1u64;
    }else{
        state.allocation_failed=true;
    }
    unsafe_position<ArchiveWriter>(writer)=state;
}

ArchiveWriteResult assemble(address context,inout ArchiveWriter writer,cfn<ArchiveEntry,address,address> next,
    cfn<address,address,u64> allocate,cfn<void,address,address> body) on cpu
    requires nonzero(next) requires nonzero(allocate) requires nonzero(body) {
    while(true){
        ArchiveEntry entry=next(context,address_of(writer));
        if(entry.status==2){return ArchiveWriteResult(0u64,7);}
        if(entry.status==0){break;}
        if(writer.allocation_failed||!extend(writer.members,MEMBER_BYTES)){return ArchiveWriteResult(0u64,6);}
        address at=unsafe_address(address_bits(writer.members.bytes)+writer.members.count*MEMBER_BYTES);
        unsafe_position<ArchiveMember>(at)=ArchiveMember(entry.name,entry.name_length,entry.byte_length,0u64);
        writer.members.count+=1u64;
    }

    ArchiveInput input=ArchiveInput(writer.members.bytes,writer.members.count,writer.symbols.bytes,writer.symbols.count);
    ArchiveLayout shape=layout(input);
    if(shape.error!=0){return ArchiveWriteResult(0u64,shape.error);}
    address output=allocate(context,shape.length);
    if(address_bits(output)==0u64){return ArchiveWriteResult(0u64,6);}
    encode(input,shape,output);
    u64 index=0u64;
    while(index<input.member_count){
        ArchiveMember member=member_at(input,index);
        body(context,unsafe_address(address_bits(output)+member.offset+MEMBER_HEADER_BYTES));
        index+=1u64;
    }
    return ArchiveWriteResult(shape.length,0);
}

extern "C" ArchiveWriteResult write_archive(address context,cfn<ArchiveEntry,address,address> next,
    cfn<address,address,u64> allocate,cfn<void,address,address> body) on cpu
    requires nonzero(next) requires nonzero(allocate) requires nonzero(body) {
    WriteBuffer empty=WriteBuffer(address(),0u64,0u64);
    ArchiveWriter writer=ArchiveWriter(empty,empty,false);
    ArchiveWriteResult result=assemble(context,writer,next,allocate,body);
    free(writer.members.bytes);
    free(writer.symbols.bytes);
    return result;
}

struct ArchiveReadHeader {ArchiveRange name;ArchiveRange body;u64 next;u32 error;u64 at;};
struct ArchiveReadNumber {u64 value;bool valid;};

u32 read_byte(address bytes,u64 at) on cpu {
    return u32(unsafe_position<u8>(unsafe_address(address_bits(bytes)+at)));
}
bool matches_signature(address bytes) on cpu {
    for (index in 0..8) {
        if (read_byte(bytes, u64(index)) != signature_byte(u64(index))) { return false; }
    }
    return true;
}

extern "C" bool has_signature(address bytes, u64 length) on cpu {
    return length >= 8u64 && matches_signature(bytes);
}

u32 read_word(address bytes,u64 at) on cpu {
    return read_byte(bytes,at)|read_byte(bytes,at+1u64)<<8
        |read_byte(bytes,at+2u64)<<16|read_byte(bytes,at+3u64)<<24;
}
// Match the whitespace consumed by the existing UTF-8 read_header text reader.
u32 header_space_width(address bytes,u64 at,u64 end) on cpu {
    u32 a=read_byte(bytes,at);
    if(a>=9&&a<=13||a==32){return 1;}
    if(end-at>=2u64&&a==194){
        u32 b=read_byte(bytes,at+1u64);
        if(b==133||b==160){return 2;}
    }
    if(end-at>=3u64){
        u32 b=read_byte(bytes,at+1u64);u32 c=read_byte(bytes,at+2u64);
        if(a==225&&b==154&&c==128
            ||a==226&&b==128&&(c>=128&&c<=138||c==168||c==169||c==175)
            ||a==226&&b==129&&c==159||a==227&&b==128&&c==128){return 3;}
    }
    return 0;
}
ArchiveRange trim_header(address bytes,ArchiveRange range,bool leading) on cpu {
    u64 at=range.start;u64 end=at+range.length;
    if(leading){
        while(at<end){u32 width=header_space_width(bytes,at,end);if(width==0){break;}at+=u64(width);}
    }
    u64 start=at;u64 content_end=at;
    while(at<end){
        u32 width=header_space_width(bytes,at,end);
        if(width==0){at+=1u64;content_end=at;}else{at+=u64(width);}
    }
    return ArchiveRange(start,content_end-start);
}
ArchiveReadNumber read_decimal(address bytes,ArchiveRange range) on cpu {
    u64 at=range.start;u64 end=at+range.length;
    if(at<end&&read_byte(bytes,at)==43){at+=1u64;}
    if(at==end){return ArchiveReadNumber(0u64,false);}
    u64 value=0u64;
    while(at<end){
        u32 digit=read_byte(bytes,at);
        if(digit<48||digit>57){return ArchiveReadNumber(0u64,false);}
        value=value*10u64+u64(digit-48);at+=1u64;
    }
    return ArchiveReadNumber(value,true);
}
ArchiveReadHeader read_header(address bytes,u64 length,u64 at) on cpu {
    if(at>4294967295u64){return ArchiveReadHeader(ArchiveRange(0u64,0u64),ArchiveRange(0u64,0u64),0u64,10,at);}
    if(length-at<MEMBER_HEADER_BYTES){return ArchiveReadHeader(ArchiveRange(0u64,0u64),ArchiveRange(0u64,0u64),0u64,1,at);}
    if(read_byte(bytes,at+58u64)!=96||read_byte(bytes,at+59u64)!=10){
        return ArchiveReadHeader(ArchiveRange(0u64,0u64),ArchiveRange(0u64,0u64),0u64,2,at);
    }
    ArchiveReadNumber size=read_decimal(bytes,trim_header(bytes,ArchiveRange(at+48u64,10u64),true));
    if(!size.valid){return ArchiveReadHeader(ArchiveRange(0u64,0u64),ArchiveRange(0u64,0u64),0u64,3,at+48u64);}
    u64 body=at+MEMBER_HEADER_BYTES;
    if(size.value>length-body){return ArchiveReadHeader(ArchiveRange(0u64,0u64),ArchiveRange(0u64,0u64),0u64,1,body);}
    u64 next=body+size.value;
    if(next%2u64!=0u64){
        if(next==length){return ArchiveReadHeader(ArchiveRange(0u64,0u64),ArchiveRange(0u64,0u64),0u64,1,next);}
        next+=1u64;
    }
    return ArchiveReadHeader(trim_header(bytes,ArchiveRange(at,16u64),false),ArchiveRange(body,size.value),next,0,at);
}
bool header_named(address bytes,ArchiveRange name,u32 slashes) on cpu {
    if(name.length!=u64(slashes)){return false;}
    for(i in 0..slashes){if(read_byte(bytes,name.start+u64(i))!=47){return false;}}
    return true;
}
ArchiveReadResult read_ok(u64 at) on cpu {
    return ArchiveReadResult(0,at,ArchiveRange(0u64,0u64));
}
ArchiveReadResult read_err(u32 error,u64 at) on cpu {
    return ArchiveReadResult(error,at,ArchiveRange(0u64,0u64));
}
ArchiveReadResult read_invalid_utf8(ArchiveRange name) on cpu {
    return ArchiveReadResult(11,name.start,name);
}
bool valid_archive_utf8(address bytes,ArchiveRange range) on cpu {
    u64 i=0u64;
    while(i<range.length){
        u32 b0=read_byte(bytes,range.start+i);
        if(b0<128){
            i+=1u64;
        }else if(b0>=194&&b0<=223){
            if(i+1u64>=range.length){return false;}
            u32 b1=read_byte(bytes,range.start+i+1u64);
            if((b1&192)!=128){return false;}
            i+=2u64;
        }else if(b0>=224&&b0<=239){
            if(i+2u64>=range.length){return false;}
            u32 b1=read_byte(bytes,range.start+i+1u64);
            u32 b2=read_byte(bytes,range.start+i+2u64);
            if((b1&192)!=128||(b2&192)!=128){return false;}
            if(b0==224&&b1<160){return false;}
            if(b0==237&&b1>=160){return false;}
            i+=3u64;
        }else if(b0>=240&&b0<=244){
            if(i+3u64>=range.length){return false;}
            u32 b1=read_byte(bytes,range.start+i+1u64);
            u32 b2=read_byte(bytes,range.start+i+2u64);
            u32 b3=read_byte(bytes,range.start+i+3u64);
            if((b1&192)!=128||(b2&192)!=128||(b3&192)!=128){return false;}
            if(b0==240&&b1<144){return false;}
            if(b0==244&&b1>=144){return false;}
            i+=4u64;
        }else{
            return false;
        }
    }
    return true;
}
ArchiveReadResult read_terminated(address bytes,ArchiveRange region,u64 offset) on cpu {
    if(offset>region.length){return read_err(7,region.start);}
    u64 at=offset;
    while(at<region.length){if(read_byte(bytes,region.start+at)==0){return read_ok(region.start+at);}at+=1u64;}
    return read_err(8,region.start+offset);
}
// The directory header and both row arrays share one allocation. Symbol names
// borrow the caller's immutable archive until the directory is destroyed.
extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address bytes) on cpu from "ucrtbase.dll";

struct LibraryMember {ArchiveReadMember member;u32 taken;};
struct LibraryDirectory {u64 member_count;u64 symbol_count;u64 symbol_offset;};
u64 directory_member_offset(u64 index) on cpu {
    return size_of<LibraryDirectory>()+index*size_of<LibraryMember>();
}
address directory_member_address(address library,u64 index) on cpu {
    return unsafe_address(address_bits(library)+directory_member_offset(index));
}
void directory_member_put(address library,u64 index,LibraryMember member) on cpu {
    unsafe_position<LibraryMember>(directory_member_address(library,index))=member;
}
address directory_symbols(address library) on cpu {
    return unsafe_address(address_bits(library)+unsafe_position<LibraryDirectory>(library).symbol_offset);
}
address directory_symbol(address symbols,u64 count,ArchiveSymbol name) on cpu {
    u64 first=0u64;u64 end=count;
    while(first<end){
        u64 middle=first+(end-first)/2u64;
        ArchiveSymbol candidate=symbol_at(symbols,middle);
        i32 order=compare_names(candidate,name);
        if(order==i32(0)){return unsafe_address(address_bits(symbols)+middle*size_of<ArchiveSymbol>());}
        if(order<i32(0)){first=middle+1u64;}else{end=middle;}
    }
    return address();
}
struct SymbolOrder { u64 count; bool unordered; };

SymbolOrder compact_directory_symbols(address symbols,u64 count) on cpu {
    if(count==0u64){return SymbolOrder(0u64,false);}
    ArchiveSymbol previous=symbol_at(symbols,0u64);
    u64 written=1u64;
    bool unordered=false;
    u64 index=1u64;
    while(index<count){
        ArchiveSymbol current=symbol_at(symbols,index);
        i32 order=compare_names(previous,current);
        if(order!=i32(0)){
            if(order>i32(0)){unordered=true;}
            if(written!=index){symbol_put(symbols,written,current);}
            written+=1u64;
            previous=current;
        }
        index+=1u64;
    }
    return SymbolOrder(written,unordered);
}

u64 order_directory_symbols(address symbols,u64 count) on cpu {
    SymbolOrder order=compact_directory_symbols(symbols,count);
    if(!order.unordered){return order.count;}
    sort_symbols(symbols,order.count,true);
    return compact_directory_symbols(symbols,order.count).count;
}
extern "C" u64 library_member_count(address library) on cpu {return unsafe_position<LibraryDirectory>(library).member_count;}
extern "C" ArchiveMemberState library_member(address library,u64 index) on cpu {
    LibraryMember member=unsafe_position<LibraryMember>(directory_member_address(library,index));
    u32 available=0;if(member.taken==0){available=1;}
    return ArchiveMemberState(member.member,available);
}
extern "C" ArchiveSelection library_take(address library,address name,u64 length) on cpu {
    LibraryDirectory value=unsafe_position<LibraryDirectory>(library);
    ArchiveRange empty=ArchiveRange(0u64,0u64);
    ArchiveReadMember missing=ArchiveReadMember(empty,empty);
    ArchiveSymbol key=ArchiveSymbol(name,length,0u64);
    let found=directory_symbol(directory_symbols(library),value.symbol_count,key);
    if(found==address()){return ArchiveSelection(missing,0);}
    let body_start=unsafe_position<ArchiveSymbol>(found).member;
    u64 first=0u64;u64 end=value.member_count;
    while(first<end){
        u64 middle=first+(end-first)/2u64;
        address slot=directory_member_address(library,middle);
        u64 candidate=unsafe_position<LibraryMember>(slot).member.body.start;
        if(candidate==body_start){
            if(unsafe_position<LibraryMember>(slot).taken!=0){return ArchiveSelection(missing,0);}
            unsafe_position<LibraryMember>(slot).taken=1;
            return ArchiveSelection(unsafe_position<LibraryMember>(slot).member,1);
        }
        if(candidate<body_start){first=middle+1u64;}else{end=middle;}
    }
    return ArchiveSelection(missing,2);
}

extern "C" void library_destroy(address library) on cpu {free(library);}

struct ArchiveReadLayout {
    ArchiveRange directory;ArchiveRange names;
    u64 member_count;u64 offsets;u64 indices;
    u32 offset_count;u32 symbol_entries;
    ArchiveReadResult result;
};

ArchiveReadResult read_entries(address bytes,u64 length,ArchiveReadLayout layout,address library,address list) on cpu {
    address symbols=address_bits(library)==0u64 ? library : directory_symbols(library);
    u64 at=layout.indices+u64(layout.symbol_entries)*2u64;
    for(i in 0..layout.symbol_entries){
        u64 index_at=layout.indices+u64(i)*2u64;
        u32 index=read_byte(bytes,index_at)|read_byte(bytes,index_at+1u64)<<8;
        if(index==0){return read_err(5,index_at);}
        if(index>layout.offset_count){return read_err(6,index_at);}
        ArchiveReadResult name_end=read_terminated(bytes,layout.directory,at-layout.directory.start);
        if(name_end.error!=0){return name_end;}
        ArchiveRange name=ArchiveRange(at,name_end.at-at);
        if(!valid_archive_utf8(bytes,name)){return read_invalid_utf8(name);}
        if(address_bits(symbols)!=0u64){
            u32 offset=read_word(bytes,layout.offsets+u64(index-1)*4u64);
            symbol_put(symbols,u64(i),ArchiveSymbol(unsafe_address(address_bits(bytes)+at),name.length,u64(offset)+MEMBER_HEADER_BYTES));
        }
        at=name_end.at+1u64;
    }
    // The first pass validated every header. The input stays immutable here.
    at=8u64;
    u64 member_index=0u64;
    while(at<length){
        ArchiveReadHeader item=read_header(bytes,length,at);
        if(!header_named(bytes,item.name,1)&&!header_named(bytes,item.name,2)){
            ArchiveRange name=item.name;
            if(name.length!=0u64&&read_byte(bytes,name.start)==47){
                ArchiveReadNumber index=read_decimal(bytes,ArchiveRange(name.start+1u64,name.length-1u64));
                if(!index.valid){return read_err(3,name.start+1u64);}
                ArchiveReadResult name_end=read_terminated(bytes,layout.names,index.value);
                if(name_end.error!=0){return name_end;}
                name=ArchiveRange(layout.names.start+index.value,name_end.at-layout.names.start-index.value);
            }else{
                if(name.length==0u64||read_byte(bytes,name.start+name.length-1u64)!=47){return read_err(9,name.start);}
                name=ArchiveRange(name.start,name.length-1u64);
            }
            if(!valid_archive_utf8(bytes,name)){return read_invalid_utf8(name);}
            if(address_bits(list)!=0u64){
                unsafe_position<ArchiveReadMember>(unsafe_address(address_bits(list)+member_index*size_of<ArchiveReadMember>()))=
                    ArchiveReadMember(name,item.body);
            }else if(address_bits(library)!=0u64){
                directory_member_put(library,member_index,LibraryMember(ArchiveReadMember(name,item.body),0));
            }
            member_index+=1u64;
        }
        at=item.next;
    }
    return read_ok(0u64);
}

ArchiveReadLayout invalid_read(u32 error,u64 at) on cpu {
    ArchiveRange empty=ArchiveRange(0u64,0u64);
    return ArchiveReadLayout(empty,empty,0u64,0u64,0u64,0,0,read_err(error,at));
}
ArchiveReadLayout inspect(address bytes,u64 length) on cpu {
    if(length<8u64){return invalid_read(1,0u64);}
    u64 at=8u64;
    u32 links=0;
    u64 member_count=0u64;
    ArchiveRange directory=ArchiveRange(0u64,0u64);
    ArchiveRange names=ArchiveRange(0u64,0u64);
    while(at<length){
        ArchiveReadHeader item=read_header(bytes,length,at);
        if(item.error!=0){return invalid_read(item.error,item.at);}
        if(header_named(bytes,item.name,1)){links+=1;if(links==2){directory=item.body;}}
        else if(header_named(bytes,item.name,2)){names=item.body;}
        else {member_count+=1u64;}
        at=item.next;
    }
    if(links<2){return invalid_read(4,0u64);}
    u64 end=directory.start+directory.length;
    if(directory.length<4u64){return invalid_read(1,directory.start);}
    u32 offset_count=read_word(bytes,directory.start);
    u64 offsets=directory.start+4u64;
    if(u64(offset_count)>(end-offsets)/4u64){return invalid_read(1,offsets);}
    at=offsets+u64(offset_count)*4u64;
    if(end-at<4u64){return invalid_read(1,at);}
    u32 symbol_entries=read_word(bytes,at);
    u64 indices=at+4u64;
    if(u64(symbol_entries)>(end-indices)/2u64){return invalid_read(1,indices);}
    return ArchiveReadLayout(directory,names,member_count,offsets,indices,offset_count,
        symbol_entries,read_ok(0u64));
}

extern "C" ArchiveMemberList list_members(address bytes,u64 length) on cpu {
    ArchiveReadLayout layout=inspect(bytes,length);
    if(layout.result.error!=0){return ArchiveMemberList(address(),0u64,layout.result);}
    address list=layout.member_count==0u64 ? address() : malloc(layout.member_count*size_of<ArchiveReadMember>());
    if(layout.member_count!=0u64 && list==address()){return ArchiveMemberList(address(),0u64,read_err(12,0u64));}
    ArchiveReadResult result=read_entries(bytes,length,layout,address(),list);
    if(result.error!=0){
        if(list!=address()){free(list);}
        return ArchiveMemberList(address(),0u64,result);
    }
    return ArchiveMemberList(list,layout.member_count,result);
}

extern "C" void release_member_list(address members) on cpu {
    if(members!=address()){free(members);}
}

ArchiveLoad load_embedded_object(ReadBytes input) on cpu {
    let section_headers=blink.windows.coff::headers(input);
    if(section_headers.error!=0){return ArchiveLoad(address(),read_err(2,0u64));}
    let table=blink.windows.coff::symbols(input);
    if(table.error!=0){return ArchiveLoad(address(),read_err(2,table.offset));}
    let symbol_offset=directory_member_offset(1u64);
    let library=malloc(symbol_offset+table.count*size_of<ArchiveSymbol>());
    if(library==address()){return ArchiveLoad(address(),read_err(12,0u64));}
    unsafe_position<LibraryDirectory>(library)=LibraryDirectory(1u64,0u64,symbol_offset);
    let names=directory_symbols(library);
    ArchiveRange member_name=ArchiveRange(0u64,0u64);
    u64 index=0u64;
    u64 count=0u64;
    while(index<table.count){
        let position=blink.windows.coff::symbol(input,table,index);
        if(position.error!=0){
            library_destroy(library);
            return ArchiveLoad(address(),read_err(2,table.offset+index*18u64));
        }
        if(position.storage==2u64&&position.section>0){
            let start=address_bits(position.name.bytes)-address_bits(input.bytes);
            let name=ArchiveRange(start,position.name.length);
            if(!valid_archive_utf8(input.bytes,name)){
                library_destroy(library);
                return ArchiveLoad(address(),read_invalid_utf8(name));
            }
            if(count==0u64){member_name=name;}
            symbol_put(names,count,ArchiveSymbol(position.name.bytes,position.name.length,0u64));
            count+=1u64;
        }
        index=position.next;
    }
    directory_member_put(library,0u64,LibraryMember(ArchiveReadMember(member_name,ArchiveRange(0u64,input.length)),0));
    unsafe_position<LibraryDirectory>(library).symbol_count=order_directory_symbols(names,count);
    return ArchiveLoad(library,read_ok(0u64));
}

extern "C" ArchiveLoad load(address bytes,u64 length,bool external_archive) on cpu {
    if(!external_archive){return load_embedded_object(ReadBytes(bytes,length));}
    address empty=unsafe_address(0u64);
    ArchiveReadLayout layout=inspect(bytes,length);
    if(layout.result.error!=0){return ArchiveLoad(empty,layout.result);}
    u64 symbol_offset=directory_member_offset(layout.member_count);
    address library=malloc(symbol_offset+u64(layout.symbol_entries)*size_of<ArchiveSymbol>());
    if(library==empty){return ArchiveLoad(empty,read_err(12,0u64));}
    unsafe_position<LibraryDirectory>(library)=LibraryDirectory(layout.member_count,0u64,symbol_offset);
    ArchiveReadResult result=read_entries(bytes,length,layout,library,empty);
    if(result.error!=0){
        library_destroy(library);
        return ArchiveLoad(empty,result);
    }
    unsafe_position<LibraryDirectory>(library).symbol_count=order_directory_symbols(directory_symbols(library),u64(layout.symbol_entries));
    return ArchiveLoad(library,result);
}
