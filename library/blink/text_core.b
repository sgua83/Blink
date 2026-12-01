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

extern "C" void append_json_string(address input, u64 count, address output,
    cfn<void,address,address,u64> emit) on cpu
    requires nonzero(emit) {
    array<u8,6> escape = array<u8,6>(u8(34), u8(0), u8(48), u8(48), u8(0), u8(0));
    address encoded = address_of(escape[0]);
    emit(output, encoded, 1u64);
    u64 start = 0u64;
    u64 index = 0u64;
    while (index < count) {
        u8 byte = unsafe_position<u8>(unsafe_address(address_bits(input) + index));
        if (byte < u8(32) || byte == u8(34) || byte == u8(92)) {
            if (start < index) {
                emit(output, unsafe_address(address_bits(input) + start), index - start);
            }
            escape[0] = u8(92);
            u64 length = 2u64;
            if (byte == u8(34) || byte == u8(92)) { escape[1] = byte; }
            else if (byte == u8(10)) { escape[1] = u8(110); }
            else if (byte == u8(13)) { escape[1] = u8(114); }
            else if (byte == u8(9)) { escape[1] = u8(116); }
            else {
                escape[1] = u8(117);
                escape[4] = hexadecimal_digit(u32(byte) >> 4);
                escape[5] = hexadecimal_digit(u32(byte) & 15);
                length = 6u64;
            }
            emit(output, encoded, length);
            start = index + 1u64;
        }
        index += 1u64;
    }
    if (start < count) {
        emit(output, unsafe_address(address_bits(input) + start), count - start);
    }
    escape[0] = u8(34);
    emit(output, encoded, 1u64);
}
