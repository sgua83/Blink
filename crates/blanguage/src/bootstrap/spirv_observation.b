module bootstrap.spirv_observation;
import bootstrap.bindings;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address memory,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

struct Sink {
    address output;
    cfn<void,address,address,u64> append;
};

address at(address bytes, u64 offset) on cpu {
    return unsafe_address(address_bits(bytes) + offset);
}

address word_location(Words input, u64 index) on cpu {
    return at(input.data, index * 4u64);
}

u32 word(Words input, u64 index) on cpu {
    return unsafe_position<u32>(word_location(input, index));
}

const u64 HEADER_WORDS = 5u64;
const u32 SPIRV_MAGIC = 0x07230203;

extern "C" u64 complete_instruction_prefix(Words input) on cpu {
    if (input.count < HEADER_WORDS || word(input,0u64) != SPIRV_MAGIC) {
        return input.count;
    }
    u64 cursor = HEADER_WORDS;
    while (cursor < input.count) {
        u64 length = u64(word(input,cursor) >> 16);
        // The grammar decoder reports the zero-length instruction itself.
        if (length == 0u64) { return input.count; }
        if (length > input.count - cursor) { break; }
        cursor += length;
    }
    return cursor;
}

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

void quoted(Sink out, Text value) on cpu requires nonzero(out.append) {
    literal(out, "\"");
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

extern "C" void begin(inout Observation state, Words input, address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    Sink out = Sink(output, append);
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
    state.cursor = HEADER_WORDS;
}

u64 string_words(u64 count) on cpu {
    return (count + 4u64) / 4u64;
}

u64 operand_words(Operand operand) on cpu {
    if (operand.form == OperandForm::String) { return string_words(operand.text.count); }
    if (operand.form == OperandForm::Bits64) { return 2u64; }
    return 1u64;
}

void detail_operand(Sink out, Operand operand) on cpu requires nonzero(out.append) {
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
        literal(out, ",\"symbolic\":");
        quoted(out,operand.text);
    }
}

void write_operand(Sink out, Words input, u64 start, u64 length, Operand operand)
    on cpu requires nonzero(out.append) {
    literal(out, "{\"kind\":");
    quoted(out,operand.kind);
    literal(out, ",\"offset_words\":");
    decimal(out,start);
    literal(out, ",\"word_count\":");
    decimal(out,length);
    literal(out, ",\"words\":");
    words(out,input,start,length);
    detail_operand(out,operand);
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

void remember_set(inout Observation state,Words input,u64 name_word) on cpu {
    if (state.sets.count == state.set_capacity) {
        u64 capacity = state.set_capacity == 0u64 ? 8u64 : state.set_capacity * 2u64;
        handle heap = GetProcessHeap();
        if (state.sets.nodes == address()) {
            state.sets.nodes = HeapAlloc(heap,4,capacity * size_of<BindingNode>());
        } else {
            state.sets.nodes = HeapReAlloc(heap,4,state.sets.nodes,capacity * size_of<BindingNode>());
        }
        state.set_capacity = capacity;
    }
    // The original result ID and name are in the caller's immutable module.
    BindingInsert result = insert_binding(state.sets,state.sets.names,id_key(input,name_word - 1u64),name_word,true);
    state.sets.names = result.root;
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

void write_extension(Sink out,Words input,u64 first,Detail detail,BindingForest sets,Host host)
    on cpu requires nonzero(out.append) requires nonzero(host.extension) {
    Text set = extension_set(sets,input,first);
    Text name = Text(address(),0u64);
    if (glsl(set)) { name = host.extension(host.context,detail.second); }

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

extern "C" Step write_instruction(inout Observation state,Words input,Instruction inst,Host host) on cpu
    requires nonzero(host.operand) requires nonzero(host.extension) requires nonzero(host.append) {
    u64 start = state.cursor;
    u64 length = u64(word(input,start) >> 16);
    u64 end = start + length;

    Sink out = Sink(host.instructions,host.append);
    write_operation(out,input,start,length,inst);
    u64 first = start + 1u64 + u64(inst.has_type) + u64(inst.has_result);
    u64 at = first;
    u64 index = 0u64;
    while (index < inst.operands) {
        Operand operand = host.operand(host.context,index);
        u64 count = operand_words(operand);
        if (at > end || count > end - at) { return Step::OperandExtent; }
        if (index != 0u64) { literal(out, ","); }
        write_operand(out,input,at,count,operand);
        at += count;
        index += 1u64;
    }
    if (at != end) { return Step::OperandCoverage; }
    literal(out, "]");
    if (inst.detail.kind == DetailKind::Import) {
        remember_set(state,input,first);
    } else if (inst.detail.kind == DetailKind::Entry) {
        write_entry(Sink(host.summary,host.append),input,start,first,end,inst.detail,state.entry_count);
        state.entry_count += 1u64;
    } else if (inst.detail.kind == DetailKind::Extended) {
        write_extension(out,input,first,inst.detail,state.sets,host);
    }
    literal(out, "}");
    state.cursor = end;
    return Step::Complete;
}

extern "C" void end(address output,Text instructions,cfn<void,address,address,u64> append)
    on cpu requires nonzero(append) {
    Sink out = Sink(output,append);
    literal(out, "],\"instructions\":[");
    append_text(out,instructions);
    literal(out, "]}");
}

extern "C" void release(inout Observation state) on cpu {
    if (state.sets.nodes != address()) {
        HeapFree(GetProcessHeap(),0,state.sets.nodes);
    }
}
