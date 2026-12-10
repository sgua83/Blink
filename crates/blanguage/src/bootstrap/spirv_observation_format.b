module bootstrap.spirv_observation_format;
import bootstrap.spirv_observation_catalog;
import bootstrap.bindings;

void literal<const N:u32>(Sink out, read array<u8,N> value) on cpu requires nonzero(out.append) {
    out.append(out.output, address_of(value[0]), u64(N));
}

void append_text(Sink out, Text value) on cpu requires nonzero(out.append) {
    if (value.count != 0u64) { out.append(out.output, value.bytes, value.count); }
}

void decimal(Sink out, u64 value) on cpu requires nonzero(out.append) {
    array<u8,20> digits;
    address base = address_of(digits[0]);
    u64 start = 20u64;
    u64 number = value;
    while (start == 20u64 || number != 0u64) {
        start -= 1u64;
        unsafe_position<u8>(at(base, start)) = u8(48u64 + number % 10u64);
        number /= 10u64;
    }
    out.append(out.output, at(base, start), 20u64 - start);
}

u8 hex_digit(u64 value) on cpu {
    return u8(value < 10u64 ? value + 48u64 : value + 87u64);
}

void quoted_bits(Sink out, u64 value, u64 width) on cpu requires nonzero(out.append) {
    array<u8,20> digits;
    address base = address_of(digits[0]);
    digits[0] = u8(34);
    digits[1] = u8(48);
    digits[2] = u8(120);
    u64 left = width;
    u64 bits = value;
    while (left != 0u64) {
        left -= 1u64;
        unsafe_position<u8>(at(base, 3u64 + left)) = hex_digit(bits & 15u64);
        bits >>= 4;
    }
    unsafe_position<u8>(at(base, 3u64 + width)) = u8(34);
    out.append(out.output, base, 4u64 + width);
}

void escaped_byte(Sink out, u8 value) on cpu requires nonzero(out.append) {
    if (value == u8(34)) { literal(out, "\\\""); }
    else if (value == u8(92)) { literal(out, "\\\\"); }
    else if (value == u8(10)) { literal(out, "\\n"); }
    else if (value == u8(13)) { literal(out, "\\r"); }
    else if (value == u8(9)) { literal(out, "\\t"); }
    else {
        array<u8,6> escaped = array<u8,6>(u8(92),u8(117),u8(48),u8(48),
            hex_digit(u64(value) >> 4),hex_digit(u64(value) & 15u64));
        out.append(out.output, address_of(escaped[0]), 6u64);
    }
}

void escaped_text(Sink out, Text value) on cpu requires nonzero(out.append) {
    u64 first = 0u64;
    u64 index = 0u64;
    while (index < value.count) {
        u8 byte = unsafe_position<u8>(at(value.bytes,index));
        if (byte == u8(34) || byte == u8(92) || byte < u8(32)) {
            append_text(out, Text(at(value.bytes,first), index - first));
            escaped_byte(out, byte);
            first = index + 1u64;
        }
        index += 1u64;
    }
    append_text(out, Text(at(value.bytes,first), value.count - first));
}

void quoted(Sink out, Text value) on cpu requires nonzero(out.append) {
    literal(out, "\"");
    escaped_text(out,value);
    literal(out, "\"");
}

void optional_text(Sink out, Text value) on cpu requires nonzero(out.append) {
    if (value.bytes == address()) { literal(out, "null"); }
    else { quoted(out, value); }
}

void optional_id(Sink out, u32 value, u32 present) on cpu requires nonzero(out.append) {
    if (present == 0) { literal(out, "null"); }
    else { decimal(out, u64(value)); }
}

void words(Sink out, Words input, u64 first, u64 count) on cpu requires nonzero(out.append) {
    literal(out, "[");
    u64 index = 0u64;
    while (index < count) {
        if (index != 0u64) { literal(out, ","); }
        decimal(out, u64(word(input, first + index)));
        index += 1u64;
    }
    literal(out, "]");
}

void begin(Words input, Sink out) on cpu requires nonzero(out.append) {
    literal(out, "{\"kind\":\"spirv_module\",\"representation\":\"spirv_intermediate\",\"endianness\":\"little\",\"word_count\":");
    decimal(out, input.count);
    literal(out, ",\"byte_length\":");
    decimal(out, input.count * 4u64);
    literal(out, ",\"header\":{\"words\":");
    words(out,input,0u64,HEADER_WORDS);
    literal(out, ",\"magic\":");
    quoted_bits(out,u64(word(input,0u64)),8u64);
    literal(out, ",\"version_word\":");
    quoted_bits(out,u64(word(input,1u64)),8u64);
    literal(out, ",\"generator\":");
    decimal(out,u64(word(input,2u64)));
    literal(out, ",\"id_bound\":");
    decimal(out,u64(word(input,3u64)));
    literal(out, ",\"schema\":");
    decimal(out,u64(word(input,4u64)));
    literal(out, "},\"entry_points\":[");
}

u64 string_words(u64 count) on cpu {
    return (count + 4u64) / 4u64;
}

void detail_operand(Sink out,Catalog catalog,Operand operand) on cpu requires nonzero(out.append) {
    if (operand.form == OperandForm::Id) {
        literal(out, ",\"id\":");
        decimal(out,operand.number);
    } else if (operand.form == OperandForm::Bits32 || operand.form == OperandForm::Bits64) {
        literal(out, ",\"bits\":");
        quoted_bits(out,operand.number,operand.form == OperandForm::Bits32 ? 8u64 : 16u64);
    } else if (operand.form == OperandForm::String) {
        literal(out, ",\"string\":");
        quoted(out,operand.text);
    } else if (operand.form == OperandForm::ExtInteger) {
        literal(out, ",\"value\":");
        decimal(out,operand.number);
    } else if (operand.form == OperandForm::SpecOpcode) {
        literal(out, ",\"opcode\":");
        decimal(out,operand.number);
    } else {
        literal(out, ",\"symbolic\":\"");
        escaped_text(out,operand.kind);
        literal(out,"(");
        if (operand.form == OperandForm::Mask) { write_mask(out,catalog,operand); }
        else { escaped_text(out,operand.text); }
        literal(out,")\"");
    }
}

void write_operand(Sink out, Words input, u64 start,u64 length,Catalog catalog,Operand operand)
    on cpu requires nonzero(out.append) {
    literal(out, "{\"kind\":");
    quoted(out,operand.kind);
    literal(out, ",\"offset_words\":");
    decimal(out,start);
    literal(out, ",\"word_count\":");
    decimal(out,length);
    literal(out, ",\"words\":");
    words(out,input,start,length);
    detail_operand(out,catalog,operand);
    literal(out, "}");
}

void write_operation(Sink out, Words input, u64 start, u64 length, Instruction inst)
    on cpu requires nonzero(out.append) {
    if (start != HEADER_WORDS) { literal(out, ","); }
    literal(out, "{\"offset_words\":");
    decimal(out,start);
    literal(out, ",\"offset_bytes\":");
    decimal(out,start * 4u64);
    literal(out, ",\"word_count\":");
    decimal(out,length);
    literal(out, ",\"words\":");
    words(out,input,start,length);
    literal(out, ",\"opcode\":");
    decimal(out,u64(word(input,start) & 65535));
    literal(out, ",\"name\":");
    quoted(out,inst.name);
    literal(out, ",\"result_type_id\":");
    optional_id(out,inst.type_id,inst.has_type);
    literal(out, ",\"result_id\":");
    optional_id(out,inst.result_id,inst.has_result);
    literal(out, ",\"operands\":[");
}

void write_entry(Sink out, Words input, u64 start,u64 first,u64 end, Detail detail, u64 entries)
    on cpu requires nonzero(out.append) {
    if (entries != 0u64) { literal(out, ","); }
    literal(out, "{\"offset_words\":");
    decimal(out,start);
    literal(out, ",\"execution_model\":");
    decimal(out,u64(detail.first));
    literal(out, ",\"execution_model_name\":");
    quoted(out,detail.model);
    literal(out, ",\"entry_id\":");
    decimal(out,u64(detail.second));
    literal(out, ",\"name\":");
    quoted(out,detail.name);
    literal(out, ",\"interface_ids\":");
    u64 interfaces = first + 2u64 + string_words(detail.name.count);
    words(out,input,interfaces,end - interfaces);
    literal(out, "}");
}

BindingKey id_key(Words input,u64 index) on cpu {
    return BindingKey(BindingBytes(word_location(input,index),4u64),BindingBytes(address(),0u64));
}

Text extension_set(BindingForest sets,Words input,u64 first_operand) on cpu {
    u64 found = find(sets,sets.names,id_key(input,first_operand));
    if (found == 0u64) { return Text(address(),0u64); }
    u64 name_word = node_at(sets,found).value;
    address name = word_location(input,name_word);
    // The grammar parser has checked the string terminator and UTF-8.
    u64 length = 0u64;
    while (unsafe_position<u8>(at(name,length)) != u8(0)) { length += 1u64; }
    return Text(name,length);
}

bool glsl(Text name) on cpu {
    array<u8,12> label = "GLSL.std.450";
    return bytes_compare(BindingBytes(name.bytes,name.count),BindingBytes(address_of(label[0]),12u64)) == 0;
}

void write_extension(Sink out,Words input,u64 first,Detail detail,BindingForest sets,Catalog catalog)
    on cpu requires nonzero(out.append) {
    Text set = extension_set(sets,input,first);
    Text name = Text(address(),0u64);
    if (glsl(set)) { name = extension_name(catalog,detail.second); }

    literal(out, ",\"extended_instruction\":{\"set_id\":");
    decimal(out,u64(detail.first));
    literal(out, ",\"set_name\":");
    optional_text(out,set);
    literal(out, ",\"number\":");
    decimal(out,u64(detail.second));
    literal(out, ",\"name\":");
    optional_text(out,name);
    literal(out, "}");
}

Utf8 utf8_status(Text text) on cpu {
    u64 index = 0u64;
    while (index < text.count) {
        u32 lead = u32(unsafe_position<u8>(at(text.bytes,index)));
        if (lead < 128) {
            index += 1u64;
            continue;
        }
        u32 count = 0;
        if (lead >= 194 && lead <= 223) { count = 2; }
        else if (lead >= 224 && lead <= 239) { count = 3; }
        else if (lead >= 240 && lead <= 244) { count = 4; }
        else { return Utf8(index,1,true); }
        u32 position = 1;
        while (position < count) {
            u64 next = index + u64(position);
            if (next == text.count) { return Utf8(index,0,true); }
            u32 byte = u32(unsafe_position<u8>(at(text.bytes,next)));
            u32 low = 128;
            u32 high = 191;
            if (position == 1) {
                if (lead == 224) { low = 160; }
                else if (lead == 237) { high = 159; }
                else if (lead == 240) { low = 144; }
                else if (lead == 244) { high = 143; }
            }
            if (byte < low || byte > high) { return Utf8(index,position,true); }
            position += 1;
        }
        index += u64(count);
    }
    return Utf8(index,0,false);
}

void write_mask(Sink out,Catalog catalog,Operand operand) on cpu requires nonzero(out.append) {
    append_text(out,operand.kind);
    literal(out,"(");
    u32 value = u32(operand.number);
    if (value == 0) {
        literal(out,"0x0");
    } else {
        NamedKind kind = named_kind(catalog,u32(operand.number >> 32));
        u64 index = 0u64;
        u32 remaining = value;
        while (index < kind.count && remaining != 0) {
            u64 row = (kind.symbols + index) * 2u64;
            u32 bits = catalog_word(catalog.symbols,row);
            if (bits != 0 && (remaining & bits) == bits) {
                if (remaining != value) { literal(out," | "); }
                Text name = catalog_text(catalog,catalog_word(catalog.symbols,row + 1u64));
                append_text(out,name);
                remaining &= ~bits;
            }
            index += 1u64;
        }
    }
    literal(out,")");
}

void instruction_position(Sink out,Fault fault) on cpu requires nonzero(out.append) {
    literal(out," for instruction #");
    decimal(out,fault.instruction);
    literal(out," at offset ");
    decimal(out,fault.byte_offset);
}

void format_fault(Sink out,Fault fault) on cpu requires nonzero(out.append) {
    FaultKind kind = fault.kind;
    if (kind == FaultKind::ShortHeader) {
        literal(out,"incomplete module header: expected more bytes in the stream at index ");
        decimal(out,fault.byte_offset);
    } else if (kind == FaultKind::BadMagic) {
        literal(out,"incorrect module header");
    } else if (kind == FaultKind::Endianness) {
        literal(out,"unsupported endianness");
    } else if (kind == FaultKind::Extent) {
        literal(out,"instruction extends past the original module");
    } else if (kind == FaultKind::ZeroWordCount) {
        literal(out,"zero word count found");
        instruction_position(out,fault);
    } else if (kind == FaultKind::UnknownOpcode) {
        literal(out,"unknown opcode (");
        decimal(out,u64(fault.value));
        literal(out,")");
        instruction_position(out,fault);
    } else if (kind == FaultKind::ExpectedOperand) {
        literal(out,"expected more operands");
        instruction_position(out,fault);
    } else if (kind == FaultKind::ExtraOperand) {
        literal(out,"found extra operands");
        instruction_position(out,fault);
    } else if (kind == FaultKind::UnsupportedType) {
        literal(out,"unsupported type");
        instruction_position(out,fault);
    } else if (kind == FaultKind::InvalidSpecOpcode) {
        literal(out,"incorrect SpecConstantOp number");
        instruction_position(out,fault);
    } else if (kind == FaultKind::WordLimit) {
        literal(out,"operand decoding error: reached word limit at index ");
        decimal(out,fault.byte_offset);
    } else if (kind == FaultKind::EndOfStream) {
        literal(out,"operand decoding error: expected more bytes in the stream at index ");
        decimal(out,fault.byte_offset);
    } else if (kind == FaultKind::InvalidSymbol) {
        literal(out,"operand decoding error: unknown value ");
        decimal(out,u64(fault.value));
        literal(out," for operand kind ");
        append_text(out,fault.detail);
        literal(out," at index ");
        decimal(out,fault.byte_offset);
    } else {
        literal(out,"operand decoding error: cannot decode string at index ");
        decimal(out,fault.byte_offset);
        if (fault.value == 0) {
            literal(out,": incomplete utf-8 byte sequence from index ");
        } else {
            literal(out,": invalid utf-8 sequence of ");
            decimal(out,u64(fault.value));
            literal(out," bytes from index ");
        }
        decimal(out,fault.utf8_index);
    }
}

Fault problem(FaultKind kind,u64 start,u64 at,u64 ordinal) on cpu {
    return Fault(kind,0,start,at * 4u64,ordinal,Text(address(),0u64),0u64);
}

void impl_finish(address output,Text instructions,cfn<void,address,address,u64> append)
    on cpu requires nonzero(append) {
    Sink out = Sink(output,append);
    literal(out, "],\"instructions\":[");
    append_text(out,instructions);
    literal(out, "]}");
}
