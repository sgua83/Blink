module blink.text_core;

u8 hexadecimal_digit(u32 value) on cpu {
    if (value<10) { return u8(48+value); }
    return u8(87+value);
}

extern "C" void write_hexadecimal(address input,u64 count,address output) on cpu {
    u64 index=0u64;
    while (index<count) {
        u32 value=u32(unsafe_position<u8>(unsafe_address(address_bits(input)+index)));
        unsafe_position<u8>(unsafe_address(address_bits(output)+index*2u64))=hexadecimal_digit(value>>4);
        unsafe_position<u8>(unsafe_address(address_bits(output)+index*2u64+1u64))=hexadecimal_digit(value&15);
        index+=1u64;
    }
}

SourcePoint advance_source(address input, u64 start, u64 end, SourcePoint first) on cpu {
    u64 index = start;
    SourcePoint point = first;
    while (index < end) {
        u8 byte = unsafe_position<u8>(unsafe_address(address_bits(input) + index));
        index += 1u64;
        if (byte == u8(10)) {
            point.line += 1u64;
            point.column = 1u64;
            point.line_start = index;
        } else if ((byte & u8(192)) != u8(128)) {
            point.column += 1u64;
        }
    }
    return point;
}

extern "C" SourceSpan source_span(address input, u64 start, u64 end) on cpu {
    SourcePoint first = advance_source(input, 0u64, start, SourcePoint(1u64, 1u64, 0u64));
    SourcePoint last = advance_source(input, start, end, first);
    return SourceSpan(first, last);
}

extern "C" SourceLine source_line(address input, u64 count, u64 offset) on cpu {
    SourcePoint point = advance_source(input, 0u64, offset, SourcePoint(1u64, 1u64, 0u64));
    u64 end = offset;
    while (end < count) {
        if (unsafe_position<u8>(unsafe_address(address_bits(input) + end)) == u8(10)) {
            break;
        }
        end += 1u64;
    }
    return SourceLine(point, end);
}
