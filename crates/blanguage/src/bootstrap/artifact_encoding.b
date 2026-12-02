module bootstrap.artifact_encoding;
import bootstrap.spirv_observation;
import blink.text_core;
import blink.unicode_scalar;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address destination,address source,usize bytes) on cpu from "KERNEL32.dll";

struct Buffer { address data; u64 length; u64 capacity; bool failed; };

bool reserve(inout Buffer buffer,u64 length) on cpu {
    if (length <= buffer.capacity) { return true; }
    u64 capacity = length;
    if (capacity < 256u64) { capacity = 256u64; }
    if (buffer.capacity <= 0x7fffffffffffffffu64) {
        u64 doubled = buffer.capacity * 2u64;
        if (doubled > capacity) { capacity = doubled; }
    }
    handle heap = GetProcessHeap();
    address data;
    if (buffer.data == address()) { data = HeapAlloc(heap,0,capacity); }
    else { data = HeapReAlloc(heap,0,buffer.data,capacity); }
    if (data == address()) { return false; }
    buffer.data = data;
    buffer.capacity = capacity;
    return true;
}

extern "C" void append_encoded(address context,address bytes,u64 count) on cpu {
    if (count == 0u64) { return; }
    if (unsafe_position<Buffer>(context).failed) { return; }
    u64 length = unsafe_position<Buffer>(context).length;
    if (count > 0xffffffffffffffffu64 - length ||
        !reserve(unsafe_position<Buffer>(context),length + count)) {
        unsafe_position<Buffer>(context).failed = true;
        return;
    }
    address data = unsafe_position<Buffer>(context).data;
    RtlMoveMemory(unsafe_address(address_bits(data) + length),bytes,count);
    unsafe_position<Buffer>(context).length = length + count;
}

extern "C" void release_artifact_bytes(address data) on cpu {
    if (data != address()) { HeapFree(GetProcessHeap(),0,data); }
}

struct SpirvBuffers {
    Buffer summary;
    Buffer instructions;
    Buffer diagnostic;
    Buffer early;
};

SpirvBuffers spirv_buffers() on cpu {
    Buffer empty = Buffer(address(),0u64,0u64,false);
    return SpirvBuffers(empty,empty,empty,empty);
}

extern "C" Text view_spirv_buffer(address context) on cpu {
    let buffer = unsafe_position<Buffer>(context);
    return Text(buffer.data,buffer.length);
}

extern "C" void clear_spirv_buffer(address context) on cpu {
    unsafe_position<Buffer>(context).length = 0u64;
}

Encoding take_spirv_encoding(ReadOutcome decoded,SpirvBuffers buffers) on cpu {
    release_artifact_bytes(buffers.instructions.data);
    release_artifact_bytes(buffers.early.data);
    if (buffers.summary.failed || buffers.instructions.failed || buffers.diagnostic.failed || buffers.early.failed) {
        release_artifact_bytes(buffers.summary.data);
        release_artifact_bytes(buffers.diagnostic.data);
        return Encoding(EncodedBytes(address(),0u64),0xffffffffffffffffu64,EncodeStatus::NoMemory);
    }
    if (decoded.valid) {
        release_artifact_bytes(buffers.diagnostic.data);
        return Encoding(EncodedBytes(buffers.summary.data,buffers.summary.length),decoded.word_offset,EncodeStatus::Ready);
    }
    release_artifact_bytes(buffers.summary.data);
    return Encoding(EncodedBytes(buffers.diagnostic.data,buffers.diagnostic.length),decoded.word_offset,EncodeStatus::FormatError);
}

extern "C" SpirvByteEncoding encode_spirv_bytes(address data,u64 length) on cpu {
    SpirvBuffers buffers = spirv_buffers();
    Host host = Host(address_of(buffers.summary),address_of(buffers.instructions),
        address_of(buffers.diagnostic),c_function(append_encoded));
    BytesOutcome outcome = read_bytes(data,length,host);
    if (outcome.decoded.valid && !buffers.instructions.failed) {
        finish(host.summary,Text(buffers.instructions.data,buffers.instructions.length),c_function(append_encoded));
    }
    return SpirvByteEncoding(take_spirv_encoding(outcome.decoded,buffers),outcome.partial_word);
}

extern "C" Encoding encode_spirv(address words,u64 count) on cpu {
    return encode_spirv_bytes(words,count * 4u64).report;
}

extern "C" Encoding encode_shader(ShaderView shader) on cpu {
    SpirvBuffers buffers = spirv_buffers();
    Host host = Host(address_of(buffers.summary),address_of(buffers.instructions),
        address_of(buffers.diagnostic),c_function(append_encoded));
    ImageOutput output = ImageOutput(host,address_of(buffers.early),
        c_function(view_spirv_buffer),c_function(clear_spirv_buffer));
    ReadOutcome decoded = write_shader(shader,output);
    return take_spirv_encoding(decoded,buffers);
}

extern "C" Encoding encode_spirv_image(Text name,u64 count,ImageSource source) on cpu
    requires nonzero(source.stage) requires nonzero(source.additional) requires nonzero(source.sorted) {
    SpirvBuffers buffers = spirv_buffers();
    Host host = Host(address_of(buffers.summary),address_of(buffers.instructions),
        address_of(buffers.diagnostic),c_function(append_encoded));
    ImageOutput output = ImageOutput(host,address_of(buffers.early),
        c_function(view_spirv_buffer),c_function(clear_spirv_buffer));
    ReadOutcome decoded = write_image(name,count,source,output);
    return take_spirv_encoding(decoded,buffers);
}

void ascii<const N:u32>(ArtifactSink sink,read array<u8,N> bytes) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(bytes[0]),u64(N));
}

extern "C" void decimal(ArtifactSink sink,u64 value) on cpu requires nonzero(sink.append) {
    array<u8,20> digits;
    u64 base = address_bits(address_of(digits[0]));
    u64 first = 20u64;
    u64 remaining = value;
    while (first == 20u64 || remaining != 0u64) {
        first -= 1u64;
        unsafe_position<u8>(unsafe_address(base + first)) = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
    }
    sink.append(sink.context,unsafe_address(base + first),20u64 - first);
}

u8 hex_digit(u8 value) on cpu {
    return value < 10 ? value + 48 : value + 87;
}

void escape_symbol_byte(ArtifactSink sink,u8 value) on cpu requires nonzero(sink.append) {
    if (value == 34) { ascii(sink,"\\\""); }
    else if (value == 92) { ascii(sink,"\\\\"); }
    else if (value == 10) { ascii(sink,"\\n"); }
    else if (value == 13) { ascii(sink,"\\r"); }
    else if (value == 9) { ascii(sink,"\\t"); }
    else if (value == 0) { ascii(sink,"\\0"); }
    else {
        ascii(sink,"\\u{");
        array<u8,2> digits = array<u8,2>(hex_digit(value >> 4),hex_digit(value & 15));
        u64 start = value < 16 ? 1u64 : 0u64;
        sink.append(sink.context,unsafe_address(address_bits(address_of(digits[0])) + start),2u64 - start);
        ascii(sink,"}");
    }
}

void symbol_name(ArtifactSink sink,EncodedBytes value) on cpu requires nonzero(sink.append) {
    // The compiler's identifiers and C link strings use their original ASCII names.
    ascii(sink,"\"");
    u64 base = address_bits(value.data);
    u64 first = 0u64;
    u64 index = 0u64;
    while (index < value.length) {
        u8 byte = unsafe_position<u8>(unsafe_address(base + index));
        if (byte < 32 || byte == 127 || byte == 34 || byte == 92) {
            sink.append(sink.context,unsafe_address(base + first),index - first);
            escape_symbol_byte(sink,byte);
            first = index + 1u64;
        }
        index += 1u64;
    }
    sink.append(sink.context,unsafe_address(base + first),value.length - first);
    ascii(sink,"\"");
}

void print_scalar(ArtifactSink sink,u32 scalar) on cpu requires nonzero(sink.append) {
    if (scalar == 0) { ascii(sink,"F32"); }
    else if (scalar == 1) { ascii(sink,"U32"); }
    else if (scalar == 2) { ascii(sink,"I32"); }
    else if (scalar == 3) { ascii(sink,"Bool"); }
    else if (scalar == 4) { ascii(sink,"U64"); }
    else if (scalar == 5) { ascii(sink,"I64"); }
    else if (scalar == 6) { ascii(sink,"F64"); }
    else if (scalar == 7) { ascii(sink,"U8"); }
    else if (scalar == 8) { ascii(sink,"I8"); }
    else if (scalar == 9) { ascii(sink,"U16"); }
    else { ascii(sink,"I16"); }
}

extern "C" RelocationText encode_relocations(address source,u64 count,cfn<RelocationRow,address,u64> row) on cpu
    requires nonzero(row) {
    Buffer output = Buffer(address(),0u64,0u64,false);
    ArtifactSink sink = ArtifactSink(address_of(output),c_function(append_encoded));
    u64 index = 0u64;
    while (index < count && !output.failed) {
        RelocationRow value = row(source,index);
        decimal(sink,value.offset);
        if (value.kind == RelocationKind::Print) {
            ascii(sink," Print(");
            print_scalar(sink,value.scalar);
            ascii(sink,")\n");
        } else if (value.kind == RelocationKind::External) {
            ascii(sink," External { library: ");
            symbol_name(sink,value.first);
            ascii(sink,", symbol: ");
            symbol_name(sink,value.second);
            ascii(sink," }\n");
        } else {
            ascii(sink," Function(");
            symbol_name(sink,value.first);
            ascii(sink,")\n");
        }
        index += 1u64;
    }
    if (output.failed) {
        release_artifact_bytes(output.data);
        return RelocationText(EncodedBytes(address(),0u64),1);
    }
    return RelocationText(EncodedBytes(output.data,output.length),0);
}

extern "C" void json_string(ArtifactSink sink,EncodedBytes value) on cpu requires nonzero(sink.append) {
    ascii(sink,"\"");
    u64 base = address_bits(value.data);
    u64 first = 0u64;
    u64 index = 0u64;
    while (index < value.length) {
        u8 byte = unsafe_position<u8>(unsafe_address(base + index));
        if (byte < 32 || byte == 34 || byte == 92) {
            if (index != first) { sink.append(sink.context,unsafe_address(base + first),index - first); }
            if (byte == 34) { ascii(sink,"\\\""); }
            else if (byte == 92) { ascii(sink,"\\\\"); }
            else if (byte == 10) { ascii(sink,"\\n"); }
            else if (byte == 13) { ascii(sink,"\\r"); }
            else if (byte == 9) { ascii(sink,"\\t"); }
            else {
                array<u8,6> escape = array<u8,6>(u8(92),u8(117),u8(48),u8(48),
                    hex_digit(byte >> 4),hex_digit(byte & 15));
                sink.append(sink.context,address_of(escape[0]),6u64);
            }
            first = index + 1u64;
        }
        index += 1u64;
    }
    if (value.length != first) {
        sink.append(sink.context,unsafe_address(base + first),value.length - first);
    }
    ascii(sink,"\"");
}

extern "C" void json_hex(ArtifactSink sink,EncodedBytes bytes) on cpu requires nonzero(sink.append) {
    ascii(sink,"\"");
    array<u8,128> scratch;
    address output = address_of(scratch[0]);
    u64 index = 0u64;
    while (index < bytes.length) {
        u64 count = bytes.length - index;
        if (count > 64u64) { count = 64u64; }
        write_hexadecimal(unsafe_address(address_bits(bytes.data) + index),count,output);
        sink.append(sink.context,output,count * 2u64);
        index += count;
    }
    ascii(sink,"\"");
}

void json_address(ArtifactSink sink,u64 ip) on cpu requires nonzero(sink.append) {
    ascii(sink,"\"0x");
    array<u8,16> digits;
    u64 base = address_bits(address_of(digits[0]));
    u64 index = 16u64;
    u64 value = ip;
    while (index != 0u64) {
        index -= 1u64;
        unsafe_position<u8>(unsafe_address(base + index)) = hex_digit(u8(value & 15u64));
        value >>= 4;
    }
    sink.append(sink.context,unsafe_address(base),16u64);
    ascii(sink,"\"");
}

void json_relocation(ArtifactSink sink,RelocationRow row) on cpu requires nonzero(sink.append) {
    ascii(sink,"{\"offset_bytes\":");
    decimal(sink,row.offset);
    ascii(sink,",\"target\":");
    if (row.kind == RelocationKind::Print) {
        ascii(sink,"{\"kind\":\"print\",\"scalar\":\"");
        print_scalar(sink,row.scalar);
        ascii(sink,"\"}");
    } else if (row.kind == RelocationKind::External) {
        ascii(sink,"{\"kind\":\"external\",\"library\":");
        json_string(sink,row.first);
        ascii(sink,",\"symbol\":");
        json_string(sink,row.second);
        ascii(sink,"}");
    } else {
        ascii(sink,"{\"kind\":\"function\",\"name\":");
        json_string(sink,row.first);
        ascii(sink,"}");
    }
    ascii(sink,"}");
}

void json_references(NativeCodeView code,NativeCodeSource source,ArtifactSink sink) on cpu
    requires nonzero(source.reference_at) requires nonzero(sink.append) {
    if (code.has_references == 0) { ascii(sink,"null"); return; }
    ascii(sink,"[");
    u64 index = 0u64;
    while (index < code.references) {
        if (index != 0u64) { ascii(sink,","); }
        NativeTailReference row = source.reference_at(source.context,index);
        ascii(sink,"{\"target_offset_bytes\":");
        decimal(sink,row.target);
        ascii(sink,",\"rel32_field_offsets_bytes\":[");
        u64 field = 0u64;
        while (field < row.fields.length) {
            if (field != 0u64) { ascii(sink,","); }
            decimal(sink,unsafe_position<u64>(unsafe_address(address_bits(row.fields.data) + field * 8u64)));
            field += 1u64;
        }
        ascii(sink,"]}");
        index += 1u64;
    }
    ascii(sink,"]");
}

void region_kind(ArtifactSink sink,u32 kind) on cpu requires nonzero(sink.append) {
    if (kind == 0) { ascii(sink,"\"main_function\""); }
    else if (kind == 1) { ascii(sink,"\"stack_probe\""); }
    else if (kind == 2) { ascii(sink,"\"alignment\""); }
    else { ascii(sink,"\"literal\""); }
}

NativeEncoding json_region(NativeCodeSource source,ArtifactSink sink,EncodedBytes code,u64 start,u64 end,u64 ip,u32 kind) on cpu
    requires nonzero(source.decode) requires nonzero(sink.append) {
    if (start > end || end > code.length) { return NativeEncoding::InvalidRegion; }
    ascii(sink,"{\"kind\":");
    region_kind(sink,kind);
    ascii(sink,",\"offset_bytes\":");
    decimal(sink,start);
    ascii(sink,",\"length_bytes\":");
    decimal(sink,end - start);
    ascii(sink,",\"bytes\":");
    json_hex(sink,EncodedBytes(unsafe_address(address_bits(code.data) + start),end - start));
    ascii(sink,",\"instructions\":");
    if (kind <= 1) {
        if (source.decode(source.context,sink,start,end,ip) == 0) { return NativeEncoding::DecodeFailed; }
    } else { ascii(sink,"null"); }
    ascii(sink,"}");
    return NativeEncoding::Ready;
}

extern "C" NativeEncoding write_native_code(NativeCodeView code,NativeCodeSource source,u64 ip,ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(source.call_site) requires nonzero(source.relocation)
    requires nonzero(source.reference_at) requires nonzero(source.decode) requires nonzero(source.origin) {
    ascii(sink,"{\"kind\":\"native_code\",\"bitness\":64,\"origin_ip\":");
    json_address(sink,ip);
    ascii(sink,",\"byte_length\":");
    decimal(sink,code.bytes.length);
    ascii(sink,",\"function_end\":");
    decimal(sink,code.function_end);
    ascii(sink,",\"stack_bytes\":");
    decimal(sink,code.stack_bytes);
    ascii(sink,",\"call_sites\":[");
    u64 index = 0u64;
    while (index < code.calls) {
        if (index != 0u64) { ascii(sink,","); }
        NativeOffset offset = source.call_site(source.context,index);
        if (offset.present != 0) { decimal(sink,offset.value); }
        else { ascii(sink,"null"); }
        index += 1u64;
    }
    ascii(sink,"],\"unwind_bytes\":");
    json_hex(sink,code.unwind);
    ascii(sink,",\"relocations\":[");
    index = 0u64;
    while (index < code.relocations.length) {
        if (index != 0u64) { ascii(sink,","); }
        json_relocation(sink,source.relocation(code.relocations.data,index));
        index += 1u64;
    }
    ascii(sink,"],\"regions\":[");
    NativeEncoding status = json_region(source,sink,code.bytes,0u64,code.function_end,ip,0);
    if (status != NativeEncoding::Ready) { return status; }
    index = 0u64;
    u64 start = code.function_end;
    while (index < code.tails.length) {
        NativeTailRegion row = unsafe_position<NativeTailRegion>(
            unsafe_address(address_bits(code.tails.data) + index * size_of<NativeTailRegion>()));
        ascii(sink,",");
        status = json_region(source,sink,code.bytes,start,row.end,ip,u32(row.kind) + 1);
        if (status != NativeEncoding::Ready) { return status; }
        start = row.end;
        index += 1u64;
    }
    ascii(sink,"],\"operation_ranges\":");
    source.origin(source.context,sink,NativeOrigin::Operations);
    ascii(sink,",\"function_abi\":");
    source.origin(source.context,sink,NativeOrigin::FunctionAbi);
    ascii(sink,",\"tail_references\":");
    json_references(code,source,sink);
    ascii(sink,"}");
    return NativeEncoding::Ready;
}

void json_boolean(ArtifactSink sink,bool value) on cpu requires nonzero(sink.append) {
    if (value) { ascii(sink,"true"); }
    else { ascii(sink,"false"); }
}

void json_register(ArtifactSink sink,X64NamedSize value) on cpu requires nonzero(sink.append) {
    if (value.name.length == 0u64) { ascii(sink,"null"); return; }
    ascii(sink,"{\"name\":");
    json_string(sink,value.name);
    ascii(sink,",\"size_bytes\":");
    decimal(sink,value.bytes);
    ascii(sink,"}");
}

void json_memory_size(ArtifactSink sink,X64NamedSize value) on cpu requires nonzero(sink.append) {
    ascii(sink,"{\"name\":");
    json_string(sink,value.name);
    ascii(sink,",\"size_bytes\":");
    if (value.bytes == 0u64) { ascii(sink,"null"); }
    else { decimal(sink,value.bytes); }
    ascii(sink,"}");
}

void json_memory_address(ArtifactSink sink,X64Memory memory) on cpu requires nonzero(sink.append) {
    ascii(sink,"\"segment\":");
    json_register(sink,memory.segment);
    ascii(sink,",\"base\":");
    json_register(sink,memory.base);
    ascii(sink,",\"index\":");
    json_register(sink,memory.index);
    ascii(sink,",\"scale\":");
    decimal(sink,u64(memory.scale));
}

void json_operand_memory(ArtifactSink sink,X64Memory memory) on cpu requires nonzero(sink.append) {
    ascii(sink,"{");
    json_memory_address(sink,memory);
    if (memory.ip_relative != 0) { ascii(sink,",\"displacement\":{\"kind\":\"ip_relative_target\",\"address\":"); }
    else { ascii(sink,",\"displacement\":{\"kind\":\"displacement\",\"bits\":"); }
    json_address(sink,memory.displacement);
    ascii(sink,"},\"size\":");
    json_memory_size(sink,memory.size);
    ascii(sink,"}");
}

void json_operand(ArtifactSink sink,X64InstructionView view,u32 index) on cpu
    requires nonzero(sink.append) requires nonzero(view.operand) requires nonzero(view.operand_memory) {
    X64Operand operand = view.operand(view.context,index);
    ascii(sink,"{\"kind\":");
    json_string(sink,operand.name);
    ascii(sink,",\"value\":");
    if (operand.kind == X64OperandKind::Register) {
        ascii(sink,"{\"register\":");
        json_register(sink,operand.register);
        ascii(sink,"}");
    } else if (operand.kind == X64OperandKind::Memory) {
        json_operand_memory(sink,view.operand_memory(view.context,index));
    } else {
        if (operand.kind == X64OperandKind::Near) { ascii(sink,"{\"target_ip\":"); }
        else if (operand.kind == X64OperandKind::Far) {
            ascii(sink,"{\"selector\":");
            decimal(sink,u64(operand.selector));
            ascii(sink,",\"offset_bits\":");
        } else { ascii(sink,"{\"value_bits\":"); }
        json_address(sink,operand.bits);
        ascii(sink,"}");
    }
    ascii(sink,"}");
}

void json_constant(ArtifactSink sink,X64Constant value) on cpu requires nonzero(sink.append) {
    if (value.bytes.length == 0u64) { ascii(sink,"null"); return; }
    ascii(sink,"{\"offset_bytes\":");
    decimal(sink,value.offset);
    ascii(sink,",\"length_bytes\":");
    decimal(sink,value.bytes.length);
    ascii(sink,",\"bytes\":");
    json_hex(sink,value.bytes);
    ascii(sink,"}");
}

void json_x64_modifiers(ArtifactSink sink,X64Modifiers modifiers) on cpu requires nonzero(sink.append) {
    ascii(sink,",\"prefixes\":{\"lock\":");
    json_boolean(sink,(modifiers.prefixes & 1) != 0);
    ascii(sink,",\"rep\":");
    json_boolean(sink,(modifiers.prefixes & 2) != 0);
    ascii(sink,",\"repne\":");
    json_boolean(sink,(modifiers.prefixes & 4) != 0);
    ascii(sink,",\"xacquire\":");
    json_boolean(sink,(modifiers.prefixes & 8) != 0);
    ascii(sink,",\"xrelease\":");
    json_boolean(sink,(modifiers.prefixes & 16) != 0);
    ascii(sink,",\"segment\":");
    json_register(sink,modifiers.segment);
    ascii(sink,"},\"vector\":{\"op_mask\":");
    json_register(sink,modifiers.op_mask);
    ascii(sink,",\"zeroing\":");
    json_boolean(sink,(modifiers.vector & 1) != 0);
    ascii(sink,",\"broadcast\":");
    json_boolean(sink,(modifiers.vector & 2) != 0);
    ascii(sink,",\"rounding\":");
    json_string(sink,modifiers.rounding);
    ascii(sink,",\"suppress_all_exceptions\":");
    json_boolean(sink,(modifiers.vector & 4) != 0);
    ascii(sink,"}");
}

void json_flag<const N:u32>(ArtifactSink sink,u32 mask,u32 bit,read array<u8,N> name,inout bool written) on cpu
    requires nonzero(sink.append) {
    if ((mask & bit) == 0) { return; }
    if (written) { ascii(sink,","); }
    ascii(sink,name);
    written = true;
}

void json_flags(ArtifactSink sink,u32 mask) on cpu requires nonzero(sink.append) {
    // Bits follow the current decoder's RflagsBits; the output order is the observation contract.
    ascii(sink,"[");
    bool written = false;
    json_flag(sink,mask,0x0001,"\"OF\"",written);
    json_flag(sink,mask,0x0002,"\"SF\"",written);
    json_flag(sink,mask,0x0004,"\"ZF\"",written);
    json_flag(sink,mask,0x0008,"\"AF\"",written);
    json_flag(sink,mask,0x0010,"\"CF\"",written);
    json_flag(sink,mask,0x0020,"\"PF\"",written);
    json_flag(sink,mask,0x0040,"\"DF\"",written);
    json_flag(sink,mask,0x0080,"\"IF\"",written);
    json_flag(sink,mask,0x0100,"\"AC\"",written);
    json_flag(sink,mask,0x0200,"\"UIF\"",written);
    json_flag(sink,mask,0x0400,"\"C0\"",written);
    json_flag(sink,mask,0x0800,"\"C1\"",written);
    json_flag(sink,mask,0x1000,"\"C2\"",written);
    json_flag(sink,mask,0x2000,"\"C3\"",written);
    ascii(sink,"]");
}

extern "C" void write_x64_instruction(X64InstructionView view,u64 ordinal,ArtifactSink sink) on cpu
    requires nonzero(sink.append) requires nonzero(view.header) requires nonzero(view.operand)
    requires nonzero(view.operand_memory) requires nonzero(view.operand_access) requires nonzero(view.constants)
    requires nonzero(view.modifiers) requires nonzero(view.effects) requires nonzero(view.used_register)
    requires nonzero(view.used_memory) requires nonzero(view.memory_use) {
    X64Header head = view.header(view.context);
    if (ordinal != 0u64) { ascii(sink,","); }
    ascii(sink,"{\"offset_bytes\":");
    decimal(sink,head.offset);
    ascii(sink,",\"ip\":");
    json_address(sink,head.ip);
    ascii(sink,",\"next_ip\":");
    json_address(sink,head.next_ip);
    ascii(sink,",\"length_bytes\":");
    decimal(sink,head.bytes.length);
    ascii(sink,",\"bytes\":");
    json_hex(sink,head.bytes);
    ascii(sink,",\"code\":");
    json_string(sink,head.code);
    ascii(sink,",\"mnemonic\":");
    json_string(sink,head.mnemonic);
    ascii(sink,",\"encoding\":");
    json_string(sink,head.encoding);
    ascii(sink,",\"flow_control\":");
    json_string(sink,head.flow);
    ascii(sink,",\"operands\":[");
    u32 operand = 0;
    while (operand < head.operands) {
        if (operand != 0) { ascii(sink,","); }
        json_operand(sink,view,operand);
        operand += 1;
    }
    ascii(sink,"],\"operand_access\":[");
    operand = 0;
    while (operand < head.operands) {
        if (operand != 0) { ascii(sink,","); }
        json_string(sink,view.operand_access(view.context,operand));
        operand += 1;
    }

    X64Constants constants = view.constants(view.context);
    ascii(sink,"],\"encoded_constants\":{\"displacement\":");
    json_constant(sink,constants.displacement);
    ascii(sink,",\"immediate\":");
    json_constant(sink,constants.immediate);
    ascii(sink,",\"immediate2\":");
    json_constant(sink,constants.immediate2);
    ascii(sink,"}");
    json_x64_modifiers(sink,view.modifiers(view.context));

    X64Effects effects = view.effects(view.context);
    ascii(sink,",\"used_registers\":[");
    u64 index = 0u64;
    while (index < effects.registers) {
        if (index != 0u64) { ascii(sink,","); }
        X64RegisterUse row = view.used_register(view.context,index);
        ascii(sink,"{\"register\":");
        json_register(sink,row.register);
        ascii(sink,",\"access\":");
        json_string(sink,row.access);
        ascii(sink,"}");
        index += 1u64;
    }
    ascii(sink,"],\"used_memory\":[");
    index = 0u64;
    while (index < effects.memory) {
        if (index != 0u64) { ascii(sink,","); }
        X64Memory memory = view.used_memory(view.context,index);
        ascii(sink,"{");
        json_memory_address(sink,memory);
        ascii(sink,",\"displacement_bits\":");
        json_address(sink,memory.displacement);
        ascii(sink,",\"size\":");
        json_memory_size(sink,memory.size);
        X64MemoryUse access = view.memory_use(view.context,index);
        ascii(sink,",\"access\":");
        json_string(sink,access.access);
        ascii(sink,",\"address_size\":");
        json_string(sink,access.address_size);
        ascii(sink,",\"vsib_size\":");
        decimal(sink,u64(access.vsib));
        ascii(sink,"}");
        index += 1u64;
    }
    ascii(sink,"],\"flags\":{\"read\":");
    json_flags(sink,effects.read_flags);
    ascii(sink,",\"written\":");
    json_flags(sink,effects.written_flags);
    ascii(sink,",\"cleared\":");
    json_flags(sink,effects.cleared_flags);
    ascii(sink,",\"set\":");
    json_flags(sink,effects.set_flags);
    ascii(sink,",\"undefined\":");
    json_flags(sink,effects.undefined_flags);
    ascii(sink,"}}");
}

extern "C" X64Encoding write_x64_instructions(address context,cfn<X64Step,address,ArtifactSink,u64> next,
    u64 ip,u64 bytes,ArtifactSink sink) on cpu requires nonzero(next) requires nonzero(sink.append) {
    // Count is published before the array. Encode the array once, then transfer its bytes.
    Buffer body = Buffer(address(),0u64,0u64,false);
    ArtifactSink rows = ArtifactSink(address_of(body),c_function(append_encoded));
    u64 count = 0u64;
    while (!body.failed) {
        X64Step step = next(context,rows,count);
        if (step == X64Step::End) { break; }
        if (step == X64Step::DecodeFailed) {
            release_artifact_bytes(body.data);
            return X64Encoding::DecodeFailed;
        }
        count += 1u64;
    }
    if (body.failed) {
        release_artifact_bytes(body.data);
        return X64Encoding::NoMemory;
    }
    ascii(sink,"{\"kind\":\"x64_instructions\",\"bitness\":64,\"decoder\":\"iced-x86\",\"origin_ip\":");
    json_address(sink,ip);
    ascii(sink,",\"byte_length\":");
    decimal(sink,bytes);
    ascii(sink,",\"instruction_count\":");
    decimal(sink,count);
    ascii(sink,",\"instructions\":[");
    if (body.length != 0u64) { sink.append(sink.context,body.data,body.length); }
    release_artifact_bytes(body.data);
    ascii(sink,"]}");
    return X64Encoding::Ready;
}

struct WindowsText {
    Buffer bytes;
    bool valid;
};

u32 path_unit(address path,u64 index) on cpu {
    return u32(unsafe_position<u16>(unsafe_address(address_bits(path) + index * 2u64)));
}

WindowsText encode_windows_text(address path,u64 units) on cpu {
    Buffer bytes = Buffer(address(),0u64,0u64,false);
    bool valid = true;
    u64 index = 0u64;
    while (index < units && !bytes.failed) {
        u32 scalar = path_unit(path,index);
        index += 1u64;
        if (scalar >= 0xd800 && scalar <= 0xdbff && index < units) {
            u32 low = path_unit(path,index);
            if (low >= 0xdc00 && low <= 0xdfff) {
                scalar = 0x10000 + ((scalar - 0xd800) << 10) + (low - 0xdc00);
                index += 1u64;
            }
        }
        // Windows path identity includes unpaired surrogates. They have an
        // encoded byte representation but cannot appear in JSON text.
        if (!is_scalar(scalar)) { valid = false; }
        Utf8Units encoding = utf8_units(scalar);
        array<u8,4> encoded = array<u8,4>(u8(encoding.bits),u8(encoding.bits >> 8),
            u8(encoding.bits >> 16),u8(encoding.bits >> 24));
        append_encoded(address_of(bytes),address_of(encoded[0]),u64(encoding.length));
    }
    return WindowsText(bytes,valid);
}

extern "C" X64Report encode_x64_report(address path,u64 units,u64 ip,u64 offset,u64 start_ip,
    EncodedBytes input,address context,cfn<u32,address,EncodedBytes,u64,ArtifactSink> decode) on cpu
    requires nonzero(decode) {
    WindowsText name = encode_windows_text(path,units);
    if (name.bytes.failed) {
        release_artifact_bytes(name.bytes.data);
        return X64Report(EncodedBytes(address(),0u64),X64Encoding::NoMemory);
    }
    Buffer output = Buffer(address(),0u64,0u64,false);
    ArtifactSink sink = ArtifactSink(address_of(output),c_function(append_encoded));
    EncodedBytes text = EncodedBytes(name.bytes.data,name.bytes.length);
    ascii(sink,"{\"kind\":\"x64_query\",\"source_path\":");
    if (name.valid) { json_string(sink,text); }
    else { ascii(sink,"null"); }
    ascii(sink,",\"source_path_encoded_bytes\":");
    json_hex(sink,text);
    release_artifact_bytes(name.bytes.data);
    ascii(sink,",\"file_base_ip\":");
    json_address(sink,ip);
    ascii(sink,",\"offset_bytes\":");
    decimal(sink,offset);
    ascii(sink,",\"length_bytes\":");
    decimal(sink,input.length);
    ascii(sink,",\"decode\":");
    if (output.failed) {
        release_artifact_bytes(output.data);
        return X64Report(EncodedBytes(address(),0u64),X64Encoding::NoMemory);
    }
    if (decode(context,input,start_ip,sink) == 0) {
        release_artifact_bytes(output.data);
        return X64Report(EncodedBytes(address(),0u64),X64Encoding::DecodeFailed);
    }
    ascii(sink,"}\n");
    if (output.failed) {
        release_artifact_bytes(output.data);
        return X64Report(EncodedBytes(address(),0u64),X64Encoding::NoMemory);
    }
    return X64Report(EncodedBytes(output.data,output.length),X64Encoding::Ready);
}

const u64 CPU_OBSERVATION_FORMAT = 0x0000000752434c42u64;

extern "C" ObservationStatus capture_cpu_observation(ObservationCapture writer) on cpu
    requires nonzero(writer.sink.append) requires nonzero(writer.next) requires nonzero(writer.patch) {
    let header = array<u64,2>(CPU_OBSERVATION_FORMAT,0u64);
    writer.sink.append(writer.sink.context,address_of(header[0]),16u64);
    u64 count = 0u64;
    ObservationWrite state = writer.next(writer.sink.context);
    while (state == ObservationWrite::Row) {
        count += 1u64;
        state = writer.next(writer.sink.context);
    }
    if (state == ObservationWrite::Failed) { return ObservationStatus::Failed; }
    if (count == 0u64) { return ObservationStatus::NoImages; }
    writer.patch(writer.sink.context,8u64,address_of(count),8u64);
    return ObservationStatus::Ready;
}

u64 observation_byte(address bytes,u64 index) on cpu {
    return u64(unsafe_position<u8>(unsafe_address(address_bits(bytes)+index)));
}

extern "C" ObservationStatus restore_cpu_observation(EncodedBytes bytes,u64 images,ObservationRestore reader) on cpu
    requires nonzero(reader.decode) requires nonzero(reader.verify) requires nonzero(reader.apply) {
    if (bytes.length < 8u64) { return ObservationStatus::Unrecognized; }
    u64 index = 0u64;
    while (index < 8u64) {
        let expected = (CPU_OBSERVATION_FORMAT >> (index * 8u64)) & 255u64;
        if (observation_byte(bytes.data,index) != expected) { return ObservationStatus::Unrecognized; }
        index += 1u64;
    }
    let payload = EncodedBytes(unsafe_address(address_bits(bytes.data)+8u64),bytes.length-8u64);
    let loaded = reader.decode(reader.context,payload);
    if (loaded.valid == 0) { return ObservationStatus::Failed; }
    if (images == 0u64) { return ObservationStatus::NoImages; }
    if (images != loaded.count) { return ObservationStatus::CountMismatch; }
    index = 0u64;
    while (index < images) {
        if (reader.verify(reader.context,index) == 0) { return ObservationStatus::Failed; }
        index += 1u64;
    }
    index = 0u64;
    while (index < images) {
        reader.apply(reader.context,index);
        index += 1u64;
    }
    return ObservationStatus::Ready;
}

extern "C" ObservationTails cpu_observation_tails(u64 length,u64 function_end,EncodedBytes tails) on cpu {
    if (function_end > length) { return ObservationTails::Function; }
    u64 end = function_end;
    u64 index = 0u64;
    while (index < tails.length) {
        let region = unsafe_position<NativeTailRegion>(unsafe_address(address_bits(tails.data)+index*size_of<NativeTailRegion>()));
        if (region.end < end || region.end > length) { return ObservationTails::Region; }
        end = region.end;
        index += 1u64;
    }
    return end == length ? ObservationTails::Ready : ObservationTails::Coverage;
}

extern "C" ObservationReference cpu_observation_reference(EncodedBytes code,NativeTailReference reference) on cpu {
    if (reference.target > code.length) { return ObservationReference::Target; }
    u64 index = 0u64;
    while (index < reference.fields.length) {
        let field = unsafe_position<u64>(unsafe_address(address_bits(reference.fields.data)+index*8u64));
        if (field > code.length || code.length-field < 4u64) { return ObservationReference::Field; }
        let raw = observation_byte(code.data,field) | (observation_byte(code.data,field+1u64)<<8u64)
            | (observation_byte(code.data,field+2u64)<<16u64) | (observation_byte(code.data,field+3u64)<<24u64);
        let next = field+4u64;
        let target = reference.target;
        if (raw < 0x80000000u64) {
            if (target < next || target-next != raw) { return ObservationReference::Displacement; }
        } else {
            if (target > next || next-target != 0x100000000u64-raw) { return ObservationReference::Displacement; }
        }
        index += 1u64;
    }
    return ObservationReference::Ready;
}

bool write_query_images(ObservationOutput output,u64 count,u32 conditional,bool selected) on cpu
    requires nonzero(output.image) requires nonzero(output.sink.append) {
    let sink = output.sink;
    ascii(sink,"[");
    u64 index = 0u64;
    while (index < count) {
        let image = output.image(output.context,index,conditional);
        if (image.kind == ObservationImageKind::Failed) { return false; }
        if (index != 0u64) { ascii(sink,","); }
        ascii(sink,"{\"index\":");
        decimal(sink,index);
        if (image.kind == ObservationImageKind::Cpu) { ascii(sink,",\"target\":\"cpu\",\"code\":"); }
        else { ascii(sink,",\"target\":\"gpu\",\"code\":"); }
        if (selected && image.kind == ObservationImageKind::Gpu) { ascii(sink,"{\"status\":\"not_supported\"}"); }
        else { sink.append(sink.context,image.code.data,image.code.length); }
        ascii(sink,"}");
        index += 1u64;
    }
    ascii(sink,"]");
    return true;
}

extern "C" ObservationQueryStatus write_observation_query(ObservationQuery input,ObservationOutput output) on cpu
    requires nonzero(output.image) requires nonzero(output.sink.append) {
    if (input.selected != 0 && input.start > input.end) { return ObservationQueryStatus::Reversed; }
    let sink = output.sink;
    if (input.execution_image != 0) {
        if (input.selected != 0) { ascii(sink,"{\"kind\":\"execution_image_source_ranges\""); }
        else { ascii(sink,"{\"kind\":\"execution_image_code\""); }
    } else {
        if (input.selected != 0) { ascii(sink,"{\"kind\":\"build_source_ranges\""); }
        else { ascii(sink,"{\"kind\":\"build_code\""); }
    }
    ascii(sink,",\"artifact_sha256\":\"");
    sink.append(sink.context,input.digest.data,input.digest.length);
    ascii(sink,"\"");
    if (input.selected != 0) {
        ascii(sink,",\"range_unit\":\"byte\",\"range_kind\":\"half_open\",\"start_byte\":");
        decimal(sink,input.start);
        ascii(sink,",\"end_byte\":");
        decimal(sink,input.end);
    }
    if (input.execution_image != 0) {
        ascii(sink,",\"images\":");
    } else {
        ascii(sink,",\"programs\":");
    }
    if (!write_query_images(output,input.programs,0,input.selected != 0)) { return ObservationQueryStatus::Failed; }
    if (input.execution_image == 0) {
        ascii(sink,",\"templates\":");
        if (!write_query_images(output,input.templates,1,input.selected != 0)) { return ObservationQueryStatus::Failed; }
    }
    ascii(sink,"}");
    return ObservationQueryStatus::Ready;
}
