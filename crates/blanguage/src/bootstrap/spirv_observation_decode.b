module bootstrap.spirv_observation_decode;
import bootstrap.spirv_observation_catalog;
import bootstrap.spirv_observation_format;
import bootstrap.bindings;
import blink.windows.native_rows;

struct Observation {
    u64 cursor;
    u64 entry_count;
    BindingForest sets;
    u64 set_capacity;
};

void literal<const N:u32>(Sink out, read array<u8,N> value) on cpu requires nonzero(out.append) {
    out.append(out.output, address_of(value[0]), u64(N));
}

void reserve_binding(inout Observation state) on cpu {
    if (state.sets.count == state.set_capacity) {
        u64 capacity = state.set_capacity == 0u64 ? 8u64 : state.set_capacity * 2u64;
        state.sets.nodes = realloc_bytes(state.sets.nodes, capacity * size_of<BindingNode>());
        state.set_capacity = capacity;
    }
}

enum Kind:u32 {
    ResultType=1; Result=2; Id=3; Scope=4; Memory=5; Bits=6; String=7; Extended=8;
    Spec=9; Context=10; SwitchPair=11; IdLiteralPair=12; IdPair=13;
    ExecutionModel=44;
};

struct Reader {
    Words input;
    Catalog catalog;
    u64 start;
    u64 end;
    u64 cursor;
    u64 ordinal;
    u64 emitted;
    Text name;
    Fault fault;
};

void fail(inout Reader reader,FaultKind kind,u64 at) on cpu {
    reader.fault = problem(kind,reader.start,at,reader.ordinal);
}

void emit(inout Reader reader,Sink out,u64 start,Operand operand) on cpu requires nonzero(out.append) {
    if (reader.emitted != 0u64) { literal(out,","); }
    write_operand(out,reader.input,start,reader.cursor - start,reader.catalog,operand);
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

void read_string(inout Reader reader,Sink out) on cpu requires nonzero(out.append) {
    u64 start = reader.cursor;
    Text text = terminated_text(reader.input,start,reader.end);
    if (text.bytes == address()) {
        fail(reader,FaultKind::WordLimit,reader.end);
        return;
    }
    Utf8 invalid = utf8_status(text);
    if (invalid.invalid) {
        fail(reader,FaultKind::InvalidString,start);
        reader.fault.value = invalid.length;
        reader.fault.utf8_index = invalid.index;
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

void read_atom(inout Reader reader,Sink out,u32 kind) on cpu requires nonzero(out.append) {
    if (kind == u32(Kind::String)) {
        read_string(reader,out);
        return;
    }
    u64 start = reader.cursor;
    if (!take_word(reader)) {
        if (kind >= 32) { fail(reader,FaultKind::EndOfStream,start); }
        return;
    }
    u32 value = word(reader.input,start);
    if (kind >= 32) {
        Catalog catalog = reader.catalog;
        NamedKind definition = named_kind(catalog,kind);
        if (definition.mask != 0 && (value & ~definition.mask) == 0) {
            u64 mask = (u64(kind) << 32) | u64(value);
            emit(reader,out,start,Operand(definition.name,Text(address(),0u64),mask,OperandForm::Mask));
            return;
        }
        Text name = Text(address(),0u64);
        if (definition.mask == 0) { name = enum_name(catalog,definition,value); }
        if (name.bytes == address()) {
            fail(reader,FaultKind::InvalidSymbol,start);
            reader.fault.value = value;
            reader.fault.detail = definition.name;
        } else {
            emit(reader,out,start,Operand(definition.name,name,0u64,OperandForm::Symbol));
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

void read_parameters(inout Reader reader,Sink out,u32 kind,u32 value) on cpu requires nonzero(out.append) {
    Catalog catalog = reader.catalog;
    NamedKind definition = named_kind(catalog,kind);
    u64 index = 0u64;
    while (index < definition.selector_count) {
        u64 row = (definition.selectors + index) * 3u64;
        u32 mask = catalog_word(catalog.selectors,row);
        u32 selector = catalog_word(catalog.selectors,row + 1u64);
        if ((value & mask) == selector) {
            u32 span = catalog_word(catalog.selectors,row + 2u64);
            u64 first = u64(span >> 8);
            u64 count = u64(span & 255);
            u64 operand = 0u64;
            while (operand < count) {
                u32 argument = u32(unsafe_position<u8>(at(catalog.parameters,first + operand)));
                read_atom(reader,out,argument);
                if (reader.fault.kind != FaultKind::Success) { return; }
                operand += 1u64;
            }
        }
        index += 1u64;
    }
}

void read_operand(inout Reader reader,Sink out,u32 kind) on cpu requires nonzero(out.append) {
    if (kind == u32(Kind::IdLiteralPair) || kind == u32(Kind::IdPair)) {
        read_atom(reader,out,u32(Kind::Id));
        if (reader.fault.kind == FaultKind::Success) {
            u32 next = kind == u32(Kind::IdPair) ? u32(Kind::Id) : u32(Kind::Bits);
            read_atom(reader,out,next);
        }
        return;
    }
    u64 start = reader.cursor;
    read_atom(reader,out,kind);
    if (kind >= 32 && reader.fault.kind == FaultKind::Success) {
        read_parameters(reader,out,kind,word(reader.input,start));
    }
}

u64 numeric_type(BindingForest bindings,Words input,u64 type_word) on cpu {
    u64 node = find(bindings,bindings.imports,id_key(input,type_word));
    if (node == 0u64) { return 0u64; }
    return node_at(bindings,node).value;
}

void read_context_number(inout Reader reader,Sink out,u64 type_fact) on cpu requires nonzero(out.append) {
    u64 width = type_fact >> 2;
    if (width == 64u64) {
        u64 start = reader.cursor;
        if (!take_word(reader) || !take_word(reader)) { return; }
        u64 low = u64(word(reader.input,start));
        u64 high = u64(word(reader.input,start + 1u64));
        emit_number(reader,out,start,"LiteralBit64",low | (high << 32),OperandForm::Bits64);
    } else if (type_fact == 0u64 || width == 32u64 || width == 16u64 ||
        (width == 8u64 && (type_fact & 3u64) == 1u64)) {
        read_atom(reader,out,u32(Kind::Bits));
    } else {
        fail(reader,FaultKind::UnsupportedType,reader.cursor);
    }
}

void read_spec(inout Reader reader,Sink out) on cpu requires nonzero(out.append) {
    u64 start = reader.cursor;
    if (!take_word(reader)) { return; }
    u32 opcode = word(reader.input,start);
    Syntax syntax = syntax_for(reader.catalog,opcode);
    if (syntax.name.bytes == address()) {
        fail(reader,FaultKind::InvalidSpecOpcode,reader.cursor);
        return;
    }
    emit_number(reader,out,start,"LiteralSpecConstantOpInteger",u64(opcode),OperandForm::SpecOpcode);
    u64 index = 0u64;
    while (index < syntax.count) {
        Logical operand = logical_at(reader.catalog,syntax,index);
        u32 kind = operand.kind;
        if (kind == u32(Kind::Spec) || kind == u32(Kind::Context) || kind == u32(Kind::SwitchPair)) {
            fail(reader,FaultKind::InvalidSpecOpcode,reader.cursor);
            return;
        }
        if (kind != u32(Kind::ResultType) && kind != u32(Kind::Result)) {
            read_operand(reader,out,kind);
            if (reader.fault.kind != FaultKind::Success) { return; }
        }
        index += 1u64;
    }
}

void read_arguments(inout Reader reader,Sink out,BindingForest bindings,Syntax syntax,
    u64 first,u64 grammar_index) on cpu requires nonzero(out.append) {
    u64 index = grammar_index;
    while (index < syntax.count) {
        Logical operand = logical_at(reader.catalog,syntax,index);
        if (reader.cursor == reader.end) {
            if (operand.quantifier == 0) { fail(reader,FaultKind::ExpectedOperand,reader.cursor); }
            return;
        }
        u32 kind = operand.kind;
        if (kind == u32(Kind::Context)) {
            read_context_number(reader,out,numeric_type(bindings,reader.input,reader.start + 1u64));
        } else if (kind == u32(Kind::SwitchPair)) {
            read_context_number(reader,out,numeric_type(bindings,reader.input,first));
            if (reader.fault.kind == FaultKind::Success) { read_atom(reader,out,u32(Kind::Id)); }
        } else if (kind == u32(Kind::Spec)) {
            read_spec(reader,out);
        } else {
            read_operand(reader,out,kind);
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
    } else if (!syntax.type_definition && inst.has_type != 0) {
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
    requires nonzero(host.append) requires nonzero(out.append) {
    if (opcode == 11) {
        reserve_binding(state);
        BindingInsert result = insert_binding(state.sets,state.sets.names,id_key(reader.input,first - 1u64),first,true);
        state.sets.names = result.root;
    } else if (opcode == 15) {
        u32 model = word(reader.input,first);
        Catalog catalog = reader.catalog;
        Text model_name = enum_name(catalog,named_kind(catalog,u32(Kind::ExecutionModel)),model);
        Detail detail = Detail(reader.name,model_name,model,word(reader.input,first + 1u64));
        write_entry(Sink(host.summary,host.append),reader.input,reader.start,first,reader.end,detail,state.entry_count);
        state.entry_count += 1u64;
    } else if (opcode == 12) {
        Text empty = Text(address(),0u64);
        Detail detail = Detail(empty,empty,word(reader.input,first),word(reader.input,first + 1u64));
        write_extension(out,reader.input,first,detail,state.sets,reader.catalog);
    }
}

Fault read_instruction(inout Observation state,Words input,Host host,Catalog catalog,u64 start,u64 ordinal)
    on cpu requires nonzero(host.append) {
    u32 header = word(input,start);
    u64 length = u64(header >> 16);
    if (length == 0u64) { return problem(FaultKind::ZeroWordCount,start,start,ordinal); }
    if (length > input.count - start) { return problem(FaultKind::Extent,start,start,ordinal); }
    u32 opcode = header & 65535;
    Syntax syntax = syntax_for(catalog,opcode);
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
        Logical operand = logical_at(catalog,syntax,index);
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
    Reader reader = Reader(input,catalog,start,end,first,ordinal,0u64,Text(address(),0u64),
        problem(FaultKind::Success,start,start,ordinal));
    read_arguments(reader,out,state.sets,syntax,first,index);
    if (reader.fault.kind != FaultKind::Success) { return reader.fault; }
    literal(out,"]");
    remember_type(state,input,opcode,syntax,inst,start,first);
    annotate(state,reader,host,out,opcode,first);
    literal(out,"}");
    state.cursor = end;
    return reader.fault;
}

Fault read_with_catalog(Words input,Host host,Catalog catalog) on cpu requires nonzero(host.append) {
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
        fault = read_instruction(state,input,host,catalog,state.cursor,ordinal);
        if (fault.kind != FaultKind::Success) { break; }
        ordinal += 1u64;
    }
    free_bytes(state.sets.nodes);
    return fault;
}

ReadOutcome impl_read_module(Words input, Host host) on cpu requires nonzero(host.append) {
    address base = alloc_bytes(spirv_catalog_bytes());
    Catalog catalog = init_spirv_catalog(base);
    Fault fault = read_with_catalog(input, host, catalog);
    bool valid = fault.kind == FaultKind::Success;
    if (!valid) { format_fault(Sink(host.diagnostic, host.append), fault); }
    free_bytes(base);
    return ReadOutcome(fault.word_offset, valid);
}

BytesOutcome impl_read_bytes(address data, u64 length, Host host) on cpu requires nonzero(host.append) {
    u64 words = length / 4u64;
    if (length % 4u64 != 0u64) {
        Sink out = Sink(host.diagnostic, host.append);
        literal(out, "SPIR-V file ends with an incomplete word at byte ");
        decimal(out, words * 4u64);
        return BytesOutcome(ReadOutcome(0u64, false), true);
    }
    return BytesOutcome(impl_read_module(Words(data, words), host), false);
}
