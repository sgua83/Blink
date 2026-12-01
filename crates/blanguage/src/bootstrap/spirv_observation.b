module bootstrap.spirv_observation;
import bootstrap.bindings;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address memory,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

struct Observation {
    u64 cursor;
    u64 entry_count;
    BindingForest sets;
    u64 set_capacity;
};
enum OperandForm:u32 { Symbol=0; Id=1; Bits32=2; Bits64=3; String=4; ExtInteger=5; SpecOpcode=6; };
struct Operand { Text kind; Text text; u64 number; OperandForm form; };
struct Detail { Text name; Text model; u32 first; u32 second; };
struct Instruction { Text name; u32 type_id; u32 result_id; u32 has_type; u32 has_result; };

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
        literal(out, ",\"symbolic\":\"");
        escaped_text(out,operand.kind);
        literal(out,"(");
        escaped_text(out,operand.text);
        literal(out,")\"");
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

void reserve_binding(inout Observation state) on cpu {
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

enum Kind:u32 {
    ResultType=1; Result=2; Id=3; Scope=4; Memory=5; Bits=6; String=7; Extended=8;
    Spec=9; Context=10; SwitchPair=11; IdLiteralPair=12; IdPair=13;
    ExecutionModel=44;
};

struct Reader {
    Words input;
    u64 start;
    u64 end;
    u64 cursor;
    u64 ordinal;
    u64 emitted;
    Text name;
    Fault fault;
};

Fault problem(FaultKind kind,u64 start,u64 at,u64 ordinal) on cpu {
    return Fault(kind,0,start,at * 4u64,ordinal,Text(address(),0u64));
}

void fail(inout Reader reader,FaultKind kind,u64 at) on cpu {
    reader.fault = problem(kind,reader.start,at,reader.ordinal);
}

void emit(inout Reader reader,Sink out,u64 start,Operand operand) on cpu requires nonzero(out.append) {
    if (reader.emitted != 0u64) { literal(out,","); }
    write_operand(out,reader.input,start,reader.cursor - start,operand);
    reader.emitted += 1u64;
}

void emit_simple<const N:u32>(inout Reader reader,Sink out,u64 start,read array<u8,N> kind,
    Text text,u64 number,OperandForm form) on cpu requires nonzero(out.append) {
    emit(reader,out,start,Operand(Text(address_of(kind[0]),u64(N)),text,number,form));
}

void emit_number<const N:u32>(inout Reader reader,Sink out,u64 start,read array<u8,N> kind,
    u64 value,OperandForm form) on cpu requires nonzero(out.append) {
    emit_simple(reader,out,start,kind,Text(address(),0u64),value,form);
}

Text terminated_text(Words input,u64 word_index,u64 end) on cpu {
    address bytes = word_location(input,word_index);
    u64 count = 0u64;
    u64 available = (end - word_index) * 4u64;
    while (count < available) {
        if (unsafe_position<u8>(at(bytes,count)) == u8(0)) { return Text(bytes,count); }
        count += 1u64;
    }
    return Text(address(),0u64);
}

void read_string(inout Reader reader,Host host,Sink out) on cpu
    requires nonzero(host.utf8) requires nonzero(out.append) {
    u64 start = reader.cursor;
    Text text = terminated_text(reader.input,start,reader.end);
    if (text.bytes == address()) {
        fail(reader,FaultKind::WordLimit,reader.end);
        return;
    }
    Text invalid = host.utf8(host.context,text);
    if (invalid.bytes != address()) {
        fail(reader,FaultKind::InvalidString,start);
        reader.fault.detail = invalid;
        return;
    }
    reader.cursor += string_words(text.count);
    reader.name = text;
    emit_simple(reader,out,start,"LiteralString",text,0u64,OperandForm::String);
}

bool take_word(inout Reader reader) on cpu {
    if (reader.cursor == reader.end) {
        fail(reader,FaultKind::WordLimit,reader.cursor);
        return false;
    }
    reader.cursor += 1u64;
    return true;
}

void read_atom(inout Reader reader,Host host,Sink out,u32 kind) on cpu
    requires nonzero(host.utf8) requires nonzero(host.symbol) requires nonzero(out.append) {
    if (kind == u32(Kind::String)) {
        read_string(reader,host,out);
        return;
    }
    u64 start = reader.cursor;
    if (!take_word(reader)) {
        if (kind >= 32) { fail(reader,FaultKind::EndOfStream,start); }
        return;
    }
    u32 value = word(reader.input,start);
    if (kind >= 32) {
        Symbol symbol = host.symbol(host.context,kind,value);
        if (symbol.name.bytes == address()) {
            fail(reader,FaultKind::InvalidSymbol,start);
            reader.fault.value = value;
            reader.fault.detail = symbol.kind;
        } else {
            emit(reader,out,start,Operand(symbol.kind,symbol.name,0u64,OperandForm::Symbol));
        }
    } else if (kind == u32(Kind::Id)) {
        emit_number(reader,out,start,"IdRef",u64(value),OperandForm::Id);
    } else if (kind == u32(Kind::Scope)) {
        emit_number(reader,out,start,"IdScope",u64(value),OperandForm::Id);
    } else if (kind == u32(Kind::Memory)) {
        emit_number(reader,out,start,"IdMemorySemantics",u64(value),OperandForm::Id);
    } else if (kind == u32(Kind::Extended)) {
        emit_number(reader,out,start,"LiteralExtInstInteger",u64(value),OperandForm::ExtInteger);
    } else {
        emit_number(reader,out,start,"LiteralBit32",u64(value),OperandForm::Bits32);
    }
}

void read_parameters(inout Reader reader,Host host,Sink out,u32 kind,u32 value) on cpu
    requires nonzero(host.utf8) requires nonzero(host.symbol) requires nonzero(host.parameters)
    requires nonzero(out.append) {
    Parameters parameters = host.parameters(kind);
    u64 index = 0u64;
    while (index < parameters.count) {
        Parameter row = unsafe_position<Parameter>(at(parameters.rows,index * size_of<Parameter>()));
        if ((value & row.mask) == row.value) {
            u64 operand = 0u64;
            while (operand < row.count) {
                u32 argument = unsafe_position<u32>(at(row.operands,operand * 4u64));
                read_atom(reader,host,out,argument);
                if (reader.fault.kind != FaultKind::Success) { return; }
                operand += 1u64;
            }
        }
        index += 1u64;
    }
}

void read_operand(inout Reader reader,Host host,Sink out,u32 kind) on cpu
    requires nonzero(host.utf8) requires nonzero(host.symbol) requires nonzero(host.parameters)
    requires nonzero(out.append) {
    if (kind == u32(Kind::IdLiteralPair) || kind == u32(Kind::IdPair)) {
        read_atom(reader,host,out,u32(Kind::Id));
        if (reader.fault.kind == FaultKind::Success) {
            u32 next = kind == u32(Kind::IdPair) ? u32(Kind::Id) : u32(Kind::Bits);
            read_atom(reader,host,out,next);
        }
        return;
    }
    u64 start = reader.cursor;
    read_atom(reader,host,out,kind);
    if (kind >= 32 && reader.fault.kind == FaultKind::Success) {
        read_parameters(reader,host,out,kind,word(reader.input,start));
    }
}

u64 numeric_type(BindingForest bindings,Words input,u64 type_word) on cpu {
    u64 node = find(bindings,bindings.imports,id_key(input,type_word));
    if (node == 0u64) { return 0u64; }
    return node_at(bindings,node).value;
}

void read_context_number(inout Reader reader,Host host,Sink out,u64 type_fact) on cpu
    requires nonzero(host.utf8) requires nonzero(host.symbol) requires nonzero(out.append) {
    u64 width = type_fact >> 2;
    if (width == 64u64) {
        u64 start = reader.cursor;
        if (!take_word(reader) || !take_word(reader)) { return; }
        u64 low = u64(word(reader.input,start));
        u64 high = u64(word(reader.input,start + 1u64));
        emit_number(reader,out,start,"LiteralBit64",low | (high << 32),OperandForm::Bits64);
    } else if (type_fact == 0u64 || width == 32u64 || width == 16u64 ||
        (width == 8u64 && (type_fact & 3u64) == 1u64)) {
        read_atom(reader,host,out,u32(Kind::Bits));
    } else {
        fail(reader,FaultKind::UnsupportedType,reader.cursor);
    }
}

void read_spec(inout Reader reader,Host host,Sink out) on cpu
    requires nonzero(host.syntax) requires nonzero(host.logical) requires nonzero(host.utf8)
    requires nonzero(host.symbol) requires nonzero(host.parameters) requires nonzero(out.append) {
    u64 start = reader.cursor;
    if (!take_word(reader)) { return; }
    u32 opcode = word(reader.input,start);
    Syntax syntax = host.syntax(host.context,opcode);
    if (syntax.name.bytes == address()) {
        fail(reader,FaultKind::InvalidSpecOpcode,reader.cursor);
        return;
    }
    emit_number(reader,out,start,"LiteralSpecConstantOpInteger",u64(opcode),OperandForm::SpecOpcode);
    u64 index = 0u64;
    while (index < syntax.count) {
        Logical operand = host.logical(syntax.operands,index);
        u32 kind = operand.kind;
        if (kind == u32(Kind::Spec) || kind == u32(Kind::Context) || kind == u32(Kind::SwitchPair)) {
            fail(reader,FaultKind::InvalidSpecOpcode,reader.cursor);
            return;
        }
        if (kind != u32(Kind::ResultType) && kind != u32(Kind::Result)) {
            read_operand(reader,host,out,kind);
            if (reader.fault.kind != FaultKind::Success) { return; }
        }
        index += 1u64;
    }
}

void read_arguments(inout Reader reader,Host host,Sink out,BindingForest bindings,Syntax syntax,
    u64 first,u64 grammar_index) on cpu
    requires nonzero(host.syntax) requires nonzero(host.logical) requires nonzero(host.utf8)
    requires nonzero(host.symbol) requires nonzero(host.parameters) requires nonzero(out.append) {
    u64 index = grammar_index;
    while (index < syntax.count) {
        Logical operand = host.logical(syntax.operands,index);
        if (reader.cursor == reader.end) {
            if (operand.quantifier == 0) { fail(reader,FaultKind::ExpectedOperand,reader.cursor); }
            return;
        }
        u32 kind = operand.kind;
        if (kind == u32(Kind::Context)) {
            read_context_number(reader,host,out,numeric_type(bindings,reader.input,reader.start + 1u64));
        } else if (kind == u32(Kind::SwitchPair)) {
            read_context_number(reader,host,out,numeric_type(bindings,reader.input,first));
            if (reader.fault.kind == FaultKind::Success) { read_atom(reader,host,out,u32(Kind::Id)); }
        } else if (kind == u32(Kind::Spec)) {
            read_spec(reader,host,out);
        } else {
            read_operand(reader,host,out,kind);
        }
        if (reader.fault.kind != FaultKind::Success) { return; }
        if (operand.quantifier != 2) { index += 1u64; }
    }
    if (reader.cursor != reader.end) { fail(reader,FaultKind::ExtraOperand,reader.cursor); }
}

void remember_type(inout Observation state,Words input,u32 opcode,Syntax syntax,Instruction inst,
    u64 start,u64 first) on cpu {
    if (inst.has_result == 0) { return; }
    u64 value = 0u64;
    if (opcode == 21 || opcode == 22) {
        value = (u64(word(input,first)) << 2) | (opcode == 21 ? 1u64 : 2u64);
    } else if (syntax.type_definition == 0 && inst.has_type != 0) {
        value = numeric_type(state.sets,input,start + 1u64);
    }
    if (value != 0u64) {
        reserve_binding(state);
        u64 result_word = start + 1u64 + u64(inst.has_type);
        BindingInsert result = insert_binding(state.sets,state.sets.imports,id_key(input,result_word),value,true);
        state.sets.imports = result.root;
    }
}

void annotate(inout Observation state,Reader reader,Host host,Sink out,u32 opcode,u64 first) on cpu
    requires nonzero(host.symbol) requires nonzero(host.extension)
    requires nonzero(host.append) requires nonzero(out.append) {
    if (opcode == 11) {
        reserve_binding(state);
        BindingInsert result = insert_binding(state.sets,state.sets.names,id_key(reader.input,first - 1u64),first,true);
        state.sets.names = result.root;
    } else if (opcode == 15) {
        u32 model = word(reader.input,first);
        Symbol symbol = host.symbol(host.context,u32(Kind::ExecutionModel),model);
        Detail detail = Detail(reader.name,symbol.name,model,word(reader.input,first + 1u64));
        write_entry(Sink(host.summary,host.append),reader.input,reader.start,first,reader.end,detail,state.entry_count);
        state.entry_count += 1u64;
    } else if (opcode == 12) {
        Text empty = Text(address(),0u64);
        Detail detail = Detail(empty,empty,word(reader.input,first),word(reader.input,first + 1u64));
        write_extension(out,reader.input,first,detail,state.sets,host);
    }
}

Fault read_instruction(inout Observation state,Words input,Host host,u64 start,u64 ordinal) on cpu
    requires nonzero(host.syntax) requires nonzero(host.logical)
    requires nonzero(host.symbol) requires nonzero(host.parameters)
    requires nonzero(host.utf8) requires nonzero(host.extension) requires nonzero(host.append) {
    u32 header = word(input,start);
    u64 length = u64(header >> 16);
    if (length == 0u64) { return problem(FaultKind::ZeroWordCount,start,start,ordinal); }
    if (length > input.count - start) { return problem(FaultKind::Extent,start,start,ordinal); }
    u32 opcode = header & 65535;
    Syntax syntax = host.syntax(host.context,opcode);
    if (syntax.name.bytes == address()) {
        Fault fault = problem(FaultKind::UnknownOpcode,start,start,ordinal);
        fault.value = opcode;
        return fault;
    }

    u64 end = start + length;
    u64 first = start + 1u64;
    u64 index = 0u64;
    Instruction inst = Instruction(syntax.name,0,0,0,0);
    while (index < syntax.count) {
        Logical operand = host.logical(syntax.operands,index);
        if (operand.kind != u32(Kind::ResultType) && operand.kind != u32(Kind::Result)) { break; }
        if (first == end) { return problem(FaultKind::ExpectedOperand,start,first,ordinal); }
        if (operand.kind == u32(Kind::ResultType)) {
            inst.has_type = 1;
            inst.type_id = word(input,first);
        } else {
            inst.has_result = 1;
            inst.result_id = word(input,first);
        }
        first += 1u64;
        index += 1u64;
    }

    Sink out = Sink(host.instructions,host.append);
    write_operation(out,input,start,length,inst);
    Reader reader = Reader(input,start,end,first,ordinal,0u64,Text(address(),0u64),
        problem(FaultKind::Success,start,start,ordinal));
    read_arguments(reader,host,out,state.sets,syntax,first,index);
    if (reader.fault.kind != FaultKind::Success) { return reader.fault; }
    literal(out,"]");
    remember_type(state,input,opcode,syntax,inst,start,first);
    annotate(state,reader,host,out,opcode,first);
    literal(out,"}");
    state.cursor = end;
    return reader.fault;
}

extern "C" Fault read_module(Words input,Host host) on cpu
    requires nonzero(host.syntax) requires nonzero(host.logical)
    requires nonzero(host.symbol) requires nonzero(host.parameters)
    requires nonzero(host.utf8) requires nonzero(host.extension) requires nonzero(host.append) {
    if (input.count < HEADER_WORDS) {
        return problem(FaultKind::ShortHeader,0xffffffffffffffffu64,input.count,0u64);
    }
    u32 magic = word(input,0u64);
    if (magic == 0x03022307) { return problem(FaultKind::Endianness,0u64,0u64,0u64); }
    if (magic != SPIRV_MAGIC) { return problem(FaultKind::BadMagic,0u64,0u64,0u64); }

    begin(input,Sink(host.summary,host.append));
    BindingForest sets = BindingForest(address(),0u64,0u64,0u64);
    Observation state = Observation(HEADER_WORDS,0u64,sets,0u64);
    u64 ordinal = 1u64;
    Fault fault = problem(FaultKind::Success,0u64,0u64,0u64);
    while (state.cursor < input.count) {
        fault = read_instruction(state,input,host,state.cursor,ordinal);
        if (fault.kind != FaultKind::Success) { break; }
        ordinal += 1u64;
    }
    if (state.sets.nodes != address()) { HeapFree(GetProcessHeap(),0,state.sets.nodes); }
    return fault;
}

extern "C" void finish(address output,Text instructions,cfn<void,address,address,u64> append)
    on cpu requires nonzero(append) {
    Sink out = Sink(output,append);
    literal(out, "],\"instructions\":[");
    append_text(out,instructions);
    literal(out, "]}");
}
