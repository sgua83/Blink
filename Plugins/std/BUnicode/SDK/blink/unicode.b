module blink.unicode;
import blink.unicode_scalar;

result<DecodedScalar,DecodeError> decode_utf8(read dataset<u8> text,u32 offset) on cpu {
    if (offset >= text.length) {
        return Err(DecodeError(offset,DecodeReason::EndOfInput));
    }
    let first=u32(text[offset]);
    if (first < 0x80) { return Ok(DecodedScalar(first,offset+1)); }
    let available=text.length-offset;
    u32 second=0;
    u32 third=0;
    u32 fourth=0;
    let second_index=offset+1;
    if (second_index < text.length) {
        second=u32(text[second_index]);
        let third_index=second_index+1;
        if (third_index < text.length) {
            third=u32(text[third_index]);
            let fourth_index=third_index+1;
            if (fourth_index < text.length) {
                fourth=u32(text[fourth_index]);
            }
        }
    }
    let prefix=utf8_prefix(first,second,third,fourth,u64(available));
    let end=offset+prefix.bytes;
    if (prefix.issue == Utf8Issue::None) { return Ok(DecodedScalar(prefix.value,end)); }
    if (prefix.issue == Utf8Issue::InvalidLead) { return Err(DecodeError(offset,DecodeReason::InvalidLead)); }
    if (prefix.issue == Utf8Issue::Truncated) { return Err(DecodeError(end,DecodeReason::Truncated)); }
    if (prefix.issue == Utf8Issue::InvalidContinuation) { return Err(DecodeError(end,DecodeReason::InvalidContinuation)); }
    return Err(DecodeError(end,DecodeReason::InvalidSequence));
}

result<DecodedScalar,DecodeError> decode_utf16(read dataset<u16> text,u32 offset) on cpu {
    if (offset >= text.length) {
        return Err(DecodeError(offset,DecodeReason::EndOfInput));
    }
    u32 first=u32(text[offset]);
    u32 second_index=offset+1;
    if (first < 0xd800 || first > 0xdfff) {
        return Ok(DecodedScalar(first,second_index));
    }
    if (first >= 0xdc00) {
        return Err(DecodeError(offset,DecodeReason::InvalidSurrogate));
    }
    if (second_index >= text.length) {
        return Err(DecodeError(second_index,DecodeReason::Truncated));
    }
    u32 second=u32(text[second_index]);
    if (second < 0xdc00 || second > 0xdfff) {
        return Err(DecodeError(second_index,DecodeReason::InvalidSurrogate));
    }
    return Ok(DecodedScalar(0x10000+((first-0xd800)<<10)+(second-0xdc00),second_index+1));
}

result<u32,DecodeError> scalar_length_utf8(read dataset<u8> text) on cpu {
    u32 offset=0;
    u32 count=0;
    while (offset<text.length) {
        DecodedScalar decoded=try(decode_utf8(text,offset));
        offset=decoded.next;
        count+=1;
    }
    return Ok(count);
}

result<u32,DecodeError> scalar_length_utf16(read dataset<u16> text) on cpu {
    u32 offset=0;
    u32 count=0;
    while (offset<text.length) {
        DecodedScalar decoded=try(decode_utf16(text,offset));
        offset=decoded.next;
        count+=1;
    }
    return Ok(count);
}

result<view<u8>,SliceError> borrow_utf8(read dataset<u8> text,u32 start,u32 end) on cpu {
    view<u8> selected=view<u8>(text,text.length,text.length);
    u32 offset=0;
    u32 count=0;
    for(unit in 0..text.length){
        if(unit<offset){continue;}
        if(count==start){selected=view<u8>(text,unit,text.length);break;}
        match(decode_utf8(text,unit)){
            Ok(decoded){offset=decoded.next;}
            Err(error){return Err(SliceError::Decode(error));}
        }
        count+=1;
    }
    u32 begin=offset;
    for(unit in begin..text.length){
        if(unit<offset){continue;}
        if(count==end){selected=view<u8>(text,begin,unit);}
        match(decode_utf8(text,unit)){
            Ok(decoded){offset=decoded.next;}
            Err(error){return Err(SliceError::Decode(error));}
        }
        count+=1;
    }
    if(start>end||end>count){return Err(SliceError::Range(ScalarRangeError(start,end,count)));}
    return Ok(selected);
}

result<dataset<u8>,SliceError> slice_utf8(read dataset<u8> text,u32 start,u32 end) on cpu {
    view<u8> selected=try(borrow_utf8(text,start,end));
    dataset<u8> output=dataset<u8>(selected.length);
    for(unit in 0..selected.length){output[unit]=selected[unit];}
    return Ok(output);
}

result<view<u16>,SliceError> borrow_utf16(read dataset<u16> text,u32 start,u32 end) on cpu {
    view<u16> selected=view<u16>(text,text.length,text.length);
    u32 offset=0;
    u32 count=0;
    for(unit in 0..text.length){
        if(unit<offset){continue;}
        if(count==start){selected=view<u16>(text,unit,text.length);break;}
        match(decode_utf16(text,unit)){
            Ok(decoded){offset=decoded.next;}
            Err(error){return Err(SliceError::Decode(error));}
        }
        count+=1;
    }
    u32 begin=offset;
    for(unit in begin..text.length){
        if(unit<offset){continue;}
        if(count==end){selected=view<u16>(text,begin,unit);}
        match(decode_utf16(text,unit)){
            Ok(decoded){offset=decoded.next;}
            Err(error){return Err(SliceError::Decode(error));}
        }
        count+=1;
    }
    if(start>end||end>count){return Err(SliceError::Range(ScalarRangeError(start,end,count)));}
    return Ok(selected);
}

result<dataset<u16>,SliceError> slice_utf16(read dataset<u16> text,u32 start,u32 end) on cpu {
    view<u16> selected=try(borrow_utf16(text,start,end));
    dataset<u16> output=dataset<u16>(selected.length);
    for(unit in 0..selected.length){output[unit]=selected[unit];}
    return Ok(output);
}

Utf8Encoding utf8_encoding(u32 value) on cpu {
    Utf8Units units=utf8_units(value);
    if(units.length==1){return Utf8Encoding::One(u8(units.bits));}
    if(units.length==2){return Utf8Encoding::Two(array<u8,2>(u8(units.bits),u8(units.bits>>8)));}
    if(units.length==3){return Utf8Encoding::Three(array<u8,3>(u8(units.bits),u8(units.bits>>8),u8(units.bits>>16)));}
    return Utf8Encoding::Four(array<u8,4>(u8(units.bits),u8(units.bits>>8),u8(units.bits>>16),u8(units.bits>>24)));
}

Utf16Encoding utf16_encoding(u32 value) on cpu {
    if (value < 0x10000) { return Utf16Encoding::One(u16(value)); }
    u32 rest=value-0x10000;
    return Utf16Encoding::Two(array<u16,2>(u16(0xd800+(rest>>10)),u16(0xdc00+(rest&0x3ff))));
}

result<Utf8Encoding,u32> encode_utf8(u32 value) on cpu {
    if (!is_scalar(value)) { return Err(value); }
    return Ok(utf8_encoding(value));
}

result<Utf16Encoding,u32> encode_utf16(u32 value) on cpu {
    if (value > 0x10ffff || (value >= 0xd800 && value <= 0xdfff)) { return Err(value); }
    return Ok(utf16_encoding(value));
}

result<dataset<T>,TextError> append_units<T,const N:u32>(dataset<T> output,array<T,N> units) on cpu {
    for (index in 0..N) {
        match (blink.sequence::push(output,units[index])) {
            Ok(next) { output=next; }
            Err(failure) { return Err(TextError::Sequence(failure.reason)); }
        }
    }
    return Ok(output);
}

result<dataset<u16>,TextError> to_utf16(read dataset<u8> text) on cpu {
    dataset<u16> output=dataset<u16>(0);
    u32 offset=0;
    while (offset<text.length) {
        match (decode_utf8(text,offset)) {
            Ok(decoded) {
                match (utf16_encoding(decoded.value)) {
                    Utf16Encoding::One(units) { output=try(append_units(output,array<u16,1>(units))); }
                    Utf16Encoding::Two(units) { output=try(append_units(output,units)); }
                }
                offset=decoded.next;
            }
            Err(error) { return Err(TextError::Decode(error)); }
        }
    }
    return Ok(output);
}

result<dataset<u8>,TextError> to_utf8(read dataset<u16> text) on cpu {
    dataset<u8> output=dataset<u8>(0);
    u32 offset=0;
    while (offset<text.length) {
        match (decode_utf16(text,offset)) {
            Ok(decoded) {
                match (utf8_encoding(decoded.value)) {
                    Utf8Encoding::One(units) { output=try(append_units(output,array<u8,1>(units))); }
                    Utf8Encoding::Two(units) { output=try(append_units(output,units)); }
                    Utf8Encoding::Three(units) { output=try(append_units(output,units)); }
                    Utf8Encoding::Four(units) { output=try(append_units(output,units)); }
                }
                offset=decoded.next;
            }
            Err(error) { return Err(TextError::Decode(error)); }
        }
    }
    return Ok(output);
}

