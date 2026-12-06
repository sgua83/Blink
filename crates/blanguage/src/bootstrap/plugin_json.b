module bootstrap.plugin_json;
import blink.unicode_scalar;
import blink.windows.path_core;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";

address offset(address base,usize bytes) on cpu {
    return unsafe_address(address_bits(base)+bytes);
}

u32 byte_at(JsonText text,usize at) on cpu {
    if (at<text.length) { return u32(unsafe_position<u8>(offset(text.bytes,at))); }
    return 0;
}

void skip_space(JsonText text,inout usize at) on cpu {
    while (true) {
        let byte=byte_at(text,at);
        if (byte!=32&&byte!=9&&byte!=10&&byte!=13) { return; }
        at+=1u64;
    }
}

bool consume(JsonText text,inout usize at,u32 byte) on cpu {
    if (byte_at(text,at)!=byte) { return false; }
    at+=1u64;
    return true;
}

bool digit(u32 byte) on compute {
    return byte>=48&&byte<=57;
}

bool literal<const N:u32>(JsonText text,inout usize at,read array<u8,N> spelling) on cpu {
    for (index in 0..N) {
        if (!consume(text,at,u32(spelling[index]))) { return false; }
    }
    return true;
}

u32 hex_digit(u32 byte) on compute {
    if (digit(byte)) { return byte-48; }
    if (byte>=65&&byte<=70) { return byte-65+10; }
    if (byte>=97&&byte<=102) { return byte-97+10; }
    return 16;
}

u32 code_unit(JsonText text,inout usize at) on cpu {
    u32 value=0;
    for (index in 0..4) {
        let part=hex_digit(byte_at(text,at));
        if (part==16) { return 0x10000; }
        value=value*16+part;
        at+=1u64;
    }
    return value;
}

u32 escape_scalar(JsonText text,inout usize at) on cpu {
    let byte=byte_at(text,at);
    if (byte==0) { return 0x110000; }
    at+=1u64;
    if (byte==34||byte==47||byte==92) { return byte; }
    if (byte==98) { return 8; }
    if (byte==102) { return 12; }
    if (byte==110) { return 10; }
    if (byte==114) { return 13; }
    if (byte==116) { return 9; }
    if (byte!=117) { return 0x110000; }
    let first=code_unit(text,at);
    if (first==0x10000||(first>=0xdc00&&first<=0xdfff)) { return 0x110000; }
    if (first<0xd800||first>0xdbff) { return first; }
    if (!consume(text,at,92)||!consume(text,at,117)) { return 0x110000; }
    let second=code_unit(text,at);
    if (second<0xdc00||second>0xdfff) { return 0x110000; }
    return 0x10000+(first-0xd800)*1024+second-0xdc00;
}

u32 string_scalar(JsonText text,inout usize at) on cpu {
    if (consume(text,at,92)) { return escape_scalar(text,at); }
    let first=byte_at(text,at);
    if (first<128) { at+=1u64; return first; }
    let decoded=utf8_prefix(first,byte_at(text,at+1u64),byte_at(text,at+2u64),
        byte_at(text,at+3u64),text.length-at);
    if (decoded.issue!=Utf8Issue::None) { return 0x110000; }
    at+=u64(decoded.bytes);
    return decoded.value;
}

bool scan_string(JsonText text,inout usize at) on cpu {
    if (!consume(text,at,34)) { return false; }
    while (true) {
        let byte=byte_at(text,at);
        if (byte<32) { return false; }
        if (byte==34) { at+=1u64; return true; }
        if (string_scalar(text,at)==0x110000) { return false; }
    }
}

void digits(JsonText text,inout usize at) on cpu {
    while (digit(byte_at(text,at))) { at+=1u64; }
}

bool scan_number(JsonText text,inout usize at) on cpu {
    consume(text,at,45);
    if (!consume(text,at,48)) {
        if (!digit(byte_at(text,at))) { return false; }
        digits(text,at);
    }
    if (consume(text,at,46)) {
        if (!digit(byte_at(text,at))) { return false; }
        digits(text,at);
    }
    if (consume(text,at,101)||consume(text,at,69)) {
        if (!consume(text,at,43)) { consume(text,at,45); }
        if (!digit(byte_at(text,at))) { return false; }
        digits(text,at);
    }
    return true;
}

JsonValue invalid(usize at) on compute {
    return JsonValue(JsonKind::Invalid,at,at);
}

bool scan_children(JsonText text,inout usize at,bool object,u32 nesting) on cpu {
    let close=object ? 125 : 93;
    at+=1u64;
    skip_space(text,at);
    if (consume(text,at,close)) { return true; }
    while (true) {
        if (object) {
            if (!scan_string(text,at)) { return false; }
            skip_space(text,at);
            if (!consume(text,at,58)) { return false; }
        }
        if (scan_value(text,at,nesting).kind==JsonKind::Invalid) { return false; }
        skip_space(text,at);
        if (consume(text,at,close)) { return true; }
        if (!consume(text,at,44)) { return false; }
        skip_space(text,at);
    }
}

JsonValue scan_value(JsonText text,inout usize at,u32 nesting) on cpu {
    skip_space(text,at);
    let first=at;
    let byte=byte_at(text,at);
    if (byte==34&&scan_string(text,at)) { return JsonValue(JsonKind::String,first,at); }
    if (byte==123||byte==91) {
        if (nesting==0||!scan_children(text,at,byte==123,nesting-1)) { return invalid(at); }
        return JsonValue(byte==123 ? JsonKind::Object : JsonKind::Array,first,at);
    }
    if ((byte==45||digit(byte))&&scan_number(text,at)) { return JsonValue(JsonKind::Number,first,at); }
    if (byte==110&&literal(text,at,"null")) { return JsonValue(JsonKind::Null,first,at); }
    if ((byte==116&&literal(text,at,"true"))||(byte==102&&literal(text,at,"false"))) {
        return JsonValue(JsonKind::Boolean,first,at);
    }
    return invalid(at);
}

JsonValue document(JsonText text) on cpu {
    usize at=0u64;
    let value=scan_value(text,at,127);
    skip_space(text,at);
    if (at!=text.length) { return invalid(at); }
    return value;
}

bool equal_ascii<const N:u32>(JsonText text,JsonValue value,read array<u8,N> spelling) on cpu {
    if (value.kind!=JsonKind::String) { return false; }
    usize at=value.first+1u64;
    for (index in 0..N) {
        if (at>=value.end-1u64||string_scalar(text,at)!=u32(spelling[index])) { return false; }
    }
    return at==value.end-1u64;
}

bool equal_units(JsonText text,JsonValue value,UnitSpan units) on cpu {
    if (value.kind!=JsonKind::String) { return false; }
    usize at=value.first+1u64;
    usize index=0u64;
    while (at<value.end-1u64&&index<units.length) {
        let scalar=string_scalar(text,at);
        if (scalar<0x10000) {
            if (unit(units,index)!=u16(scalar)) { return false; }
            index+=1u64;
        } else {
            let pair=scalar-0x10000;
            if (index+1u64>=units.length||
                unit(units,index)!=u16(0xd800+(pair>>10))||
                unit(units,index+1u64)!=u16(0xdc00+(pair&0x3ff))) { return false; }
            index+=2u64;
        }
    }
    return at==value.end-1u64&&index==units.length;
}

result<NativePath,u32> string_units(JsonText text,JsonValue value) on cpu {
    if (value.kind!=JsonKind::String) { return Err(13); }
    let capacity=value.end-value.first-1u64;
    let data=HeapAlloc(GetProcessHeap(),0,capacity*2u64);
    if (data==address()) { return Err(8); }
    usize at=value.first+1u64;
    usize used=0u64;
    while (at<value.end-1u64) {
        let scalar=string_scalar(text,at);
        if (scalar<0x10000) {
            unsafe_position<u16>(offset(data,used*2u64))=u16(scalar);
            used+=1u64;
        } else {
            let pair=scalar-0x10000;
            unsafe_position<u16>(offset(data,used*2u64))=u16(0xd800+(pair>>10));
            unsafe_position<u16>(offset(data,(used+1u64)*2u64))=u16(0xdc00+(pair&0x3ff));
            used+=2u64;
        }
    }
    unsafe_position<u16>(offset(data,used*2u64))=u16(0);
    return Ok(NativePath(data,data,used,0));
}

result<u64,usize> unsigned_value(JsonText text,JsonValue value) on cpu {
    if (value.kind!=JsonKind::Number) { return Err(value.first); }
    u64 number=0u64;
    usize at=value.first;
    while (at<value.end) {
        let byte=byte_at(text,at);
        if (!digit(byte)) { return Err(at); }
        let next=u64(byte-48);
        if (number>(0xffffffffffffffffu64-next)/10u64) { return Err(at); }
        number=number*10u64+next;
        at+=1u64;
    }
    return Ok(number);
}

JsonMember next_member(JsonText text,inout usize at) on cpu {
    skip_space(text,at);
    let first=at;
    if (!scan_string(text,at)) { return JsonMember(invalid(at),invalid(at)); }
    let name=JsonValue(JsonKind::String,first,at);
    skip_space(text,at);
    consume(text,at,58);
    let value=scan_value(text,at,127);
    skip_space(text,at);
    consume(text,at,44);
    return JsonMember(name,value);
}

JsonValue next_element(JsonText text,inout usize at) on cpu {
    let value=scan_value(text,at,127);
    skip_space(text,at);
    consume(text,at,44);
    return value;
}
