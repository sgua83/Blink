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

u64 observation_byte(address bytes,u64 index) on cpu {
    return u64(unsafe_position<u8>(unsafe_address(address_bits(bytes)+index)));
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

bool image_range_overlaps(ImageRange range,usize start,usize end) on cpu {
    return range.selected==0 || max(range.start,start)<min(range.end,end);
}

void report_bounds(ArtifactSink sink,usize start,usize end) on cpu requires nonzero(sink.append) {
    ascii(sink,"\"start_byte\":");decimal(sink,start);
    ascii(sink,",\"end_byte\":");decimal(sink,end);
}

void write_source_region(ArtifactSink sink,usize start,usize end,u32 kind) on cpu requires nonzero(sink.append) {
    ascii(sink,"{\"kind\":");
    if(kind==0){ascii(sink,"\"main_function\"");}
    else if(kind==1){ascii(sink,"\"stack_probe\"");}
    else if(kind==2){ascii(sink,"\"alignment\"");}
    else{ascii(sink,"\"literal\"");}
    ascii(sink,",");report_bounds(sink,start,end);
    ascii(sink,",\"byte_length\":");decimal(sink,end-start);ascii(sink,"}");
}

extern "C" void write_native_source_report(ImageRegionView view,ImageRange range,ArtifactSink sink,address context,
    cfn<void,address,ArtifactSink,ImageRange,ImageOriginKind> origin) on cpu
    requires nonzero(sink.append) requires nonzero(origin) {
    ascii(sink,"{\"kind\":\"native_source_ranges\",\"address_basis\":\"image_relative\",\"range_unit\":\"byte\",\"range_kind\":\"half_open\",");
    report_bounds(sink,range.start,range.end);
    ascii(sink,",\"byte_length\":");decimal(sink,view.total);
    ascii(sink,",\"function_end\":");decimal(sink,view.main);
    ascii(sink,",\"regions\":");
    if(view.retained==0){ascii(sink,"null");}
    else{
        ascii(sink,"[");bool first=true;
        if(image_range_overlaps(range,0u64,view.main)){write_source_region(sink,0u64,view.main,0);first=false;}
        usize start=view.main;
        usize index=0u64;
        while(index<view.tails.length){
            let row=unsafe_position<NativeTailRegion>(unsafe_address(address_bits(view.tails.data)+index*size_of<NativeTailRegion>()));
            if(image_range_overlaps(range,start,row.end)){
                if(!first){ascii(sink,",");}
                write_source_region(sink,start,row.end,u32(row.kind)+1);first=false;
            }
            start=row.end;index+=1u64;
        }
        ascii(sink,"]");
    }
    ascii(sink,",\"function_abi\":");origin(context,sink,range,ImageOriginKind::Abi);
    ascii(sink,",\"operation_ranges\":");origin(context,sink,range,ImageOriginKind::Operations);
    ascii(sink,"}");
}

extern "C" u32 write_native_stage_report(ImageStage stage,ImageRange range,ArtifactSink sink,ImageEmit output) on cpu
    requires nonzero(sink.append) requires nonzero(output.leaf) {
    if(stage.kind==ImageStageKind::Element){
        ascii(sink,"{\"kind\":\"element\",\"main\":");
        if(output.leaf(output.context,ImageLeaf::Native,stage.first,range,sink)==0){return 0;}
        ascii(sink,",\"continuation\":");
        if(stage.continuation==ImageContinuation::None){ascii(sink,"null");}
        else if(stage.continuation==ImageContinuation::Scan){
            ascii(sink,"{\"kind\":\"scan\",\"source\":");decimal(sink,stage.source);
            ascii(sink,",\"target\":");decimal(sink,stage.target);ascii(sink,",\"prefix\":");
            if(output.leaf(output.context,ImageLeaf::Native,stage.second,range,sink)==0){return 0;}
            ascii(sink,",\"apply\":");
            if(output.leaf(output.context,ImageLeaf::Native,stage.third,range,sink)==0){return 0;}
            ascii(sink,"}");
        }else{
            ascii(sink,"{\"kind\":");
            if(stage.continuation==ImageContinuation::ReductionTail){ascii(sink,"\"reduction_tail\"");}
            else if(stage.continuation==ImageContinuation::ScanAdd){ascii(sink,"\"scan_add\"");}
            else if(stage.continuation==ImageContinuation::CompactScatter){ascii(sink,"\"compact_scatter\"");}
            else{ascii(sink,"\"segmented_finish\"");}
            ascii(sink,",\"code\":");
            if(output.leaf(output.context,ImageLeaf::Native,stage.second,range,sink)==0){return 0;}
            ascii(sink,"}");
        }
        if(stage.values!=0){
            ascii(sink,",\"result\":{\"kind\":\"values\",\"words\":");decimal(sink,stage.words);ascii(sink,"}}");
        }else{ascii(sink,",\"result\":{\"kind\":\"none\"}}");}
    }else{
        ascii(sink,"{\"kind\":\"sort\",\"source\":");decimal(sink,stage.source);
        ascii(sink,",\"target\":");decimal(sink,stage.target);
        ascii(sink,",\"initialize\":[");usize index=0u64;
        while(index<stage.initialize.length){
            if(index!=0u64){ascii(sink,",");}
            let code=unsafe_address(address_bits(stage.initialize.data)+index*stage.stride);
            if(output.leaf(output.context,ImageLeaf::Native,code,range,sink)==0){return 0;}
            index+=1u64;
        }
        ascii(sink,"],\"histogram\":");
        if(output.leaf(output.context,ImageLeaf::Native,stage.first,range,sink)==0){return 0;}
        ascii(sink,",\"scatter\":");
        if(output.leaf(output.context,ImageLeaf::Native,stage.second,range,sink)==0){return 0;}
        ascii(sink,",\"gather\":");
        if(output.leaf(output.context,ImageLeaf::Native,stage.third,range,sink)==0){return 0;}
        ascii(sink,"}");
    }
    return 1;
}

extern "C" u32 write_native_program_report(ImageProgram image,ImageRange range,ArtifactSink sink,address context,
    cfn<ImagePart,address,ImageProgramPart,usize> read,ImageEmit output) on cpu
    requires nonzero(sink.append) requires nonzero(read) requires nonzero(output.leaf) {
    if(range.selected!=0){ascii(sink,"{\"kind\":\"native_program_source_ranges\",\"program\":");}
    else{ascii(sink,"{\"kind\":\"native_program_image\",\"program\":");}
    json_string(sink,image.name);
    ascii(sink,",\"address_basis\":\"each_image_relative\",\"stages\":[");
    usize index=0u64;
    while(index<image.stages){
        if(index!=0u64){ascii(sink,",");}
        let part=read(context,ImageProgramPart::Stage,index);
        if(output.leaf(output.context,ImageLeaf::Stage,part.item,range,sink)==0){return 0;}
        index+=1u64;
    }
    ascii(sink,"],\"functions\":[");index=0u64;
    while(index<image.functions){
        if(index!=0u64){ascii(sink,",");}
        let part=read(context,ImageProgramPart::Function,index);
        ascii(sink,"{\"name\":");json_string(sink,part.name);ascii(sink,",\"code\":");
        if(output.leaf(output.context,ImageLeaf::Native,part.item,range,sink)==0){return 0;}
        ascii(sink,"}");index+=1u64;
    }
    ascii(sink,"],\"module_code\":");
    if(image.module_code==address()){ascii(sink,"null");}
    else if(range.selected!=0){ascii(sink,"{\"address_basis\":\"section_relative\",\"status\":\"not_collected\"}");}
    else if(output.leaf(output.context,ImageLeaf::Module,image.module_code,range,sink)==0){return 0;}
    ascii(sink,",\"resource_images\":[");index=0u64;
    while(index<image.resources){
        if(index!=0u64){ascii(sink,",");}
        let part=read(context,ImageProgramPart::Resource,index);
        ascii(sink,"{\"index\":");decimal(sink,index);
        if(part.kind==ImageLeaf::GpuResource){
            ascii(sink,",\"target\":\"gpu\",\"code\":");
            if(range.selected!=0){ascii(sink,"{\"status\":\"not_supported\"}");}
            else if(output.leaf(output.context,part.kind,part.item,range,sink)==0){return 0;}
        }else{
            ascii(sink,",\"target\":\"cpu\",\"code\":");
            if(output.leaf(output.context,part.kind,part.item,range,sink)==0){return 0;}
        }
        ascii(sink,"}");index+=1u64;
    }
    ascii(sink,"]");
    if(range.selected!=0){
        ascii(sink,",\"source_range\":{");report_bounds(sink,range.start,range.end);
        ascii(sink,",\"range_unit\":\"byte\",\"range_kind\":\"half_open\"}");
    }
    ascii(sink,"}");return 1;
}

struct RuntimeFunctionSpan {usize section;usize start;usize end;usize record;};
extern "C" void qsort(address data,usize count,usize width,cfn<i32,address,address> compare) on cpu from "ucrtbase.dll";

extern "C" i32 compare_runtime_functions(address left,address right) on cpu {
    let a=unsafe_position<RuntimeFunctionSpan>(left);
    let b=unsafe_position<RuntimeFunctionSpan>(right);
    if(a.section!=b.section){return a.section<b.section ? i32(-1) : i32(1);}
    if(a.start!=b.start){return a.start<b.start ? i32(-1) : i32(1);}
    if(a.end!=b.end){return a.end<b.end ? i32(-1) : i32(1);}
    return a.record==b.record ? i32(0) : a.record<b.record ? i32(-1) : i32(1);
}

EncodedBytes image_slice(EncodedBytes bytes,usize start,usize end) on cpu {
    return EncodedBytes(unsafe_address(address_bits(bytes.data)+start),end-start);
}

bool is_pdata(EncodedBytes name) on cpu {
    if(name.length!=6u64){return false;}
    array<u8,6> wanted=".pdata";
    usize index=0u64;
    while(index<6u64){
        if(unsafe_position<u8>(unsafe_address(address_bits(name.data)+index))!=wanted[u32(index)]){return false;}
        index+=1u64;
    }
    return true;
}

u32 image_addend(address data) on cpu {
    let base=address_bits(data);
    return u32(unsafe_position<u8>(data)) |
        (u32(unsafe_position<u8>(unsafe_address(base+1u64)))<<8) |
        (u32(unsafe_position<u8>(unsafe_address(base+2u64)))<<16) |
        (u32(unsafe_position<u8>(unsafe_address(base+3u64)))<<24);
}

enum PdataPosition:u32 {None=0;Unsupported=1;Imported=2;Resolved=3;};
struct PdataAddress {ModuleImageResult status;PdataPosition position;u32 addend;usize relocation;usize section;usize value;};

PdataAddress pdata_address(ImageSection section,usize at,usize sections,ModuleImageHost host) on cpu
    requires nonzero(host.section) requires nonzero(host.relocation) {
    let addend=image_addend(unsafe_address(address_bits(section.bytes.data)+at));
    PdataAddress result=PdataAddress(ModuleImageResult::Ready,PdataPosition::None,addend,0u64,0u64,0u64);
    usize selected=section.relocations;
    usize index=0u64;
    while(index<section.relocations){
        if(host.relocation(section.section,index).offset==at){
            if(selected!=section.relocations){result.status=ModuleImageResult::MultipleRelocations;return result;}
            selected=index;
        }
        index+=1u64;
    }
    if(selected==section.relocations){return result;}
    result.relocation=selected;
    let row=host.relocation(section.section,selected);
    if(row.kind!=3){result.position=PdataPosition::Unsupported;}
    else if(row.imported!=0){result.position=PdataPosition::Imported;}
    else{
        if(row.section>=sections){result.status=ModuleImageResult::TargetSection;return result;}
        let target=host.section(host.context,row.section);
        let value=(u64(row.value)+u64(addend))&0xffffffffu64;
        if(value>target.bytes.length){result.status=ModuleImageResult::TargetOffset;return result;}
        result.position=PdataPosition::Resolved;
        result.section=row.section;result.value=value;
    }
    return result;
}

void write_pdata_address(ArtifactSink sink,PdataAddress field) on cpu requires nonzero(sink.append) {
    ascii(sink,"{\"addend\":");decimal(sink,u64(field.addend));ascii(sink,",\"status\":");
    if(field.position==PdataPosition::None){ascii(sink,"\"no_relocation\",\"relocation_index\":null");}
    else{
        if(field.position==PdataPosition::Unsupported){ascii(sink,"\"relocation_type_not_supported\"");}
        else if(field.position==PdataPosition::Imported){ascii(sink,"\"target_not_section_relative\"");}
        else{ascii(sink,"\"resolved\"");}
        ascii(sink,",\"relocation_index\":");decimal(sink,field.relocation);
    }
    ascii(sink,",\"position\":");
    if(field.position==PdataPosition::Resolved){
        ascii(sink,"{\"section_index\":");decimal(sink,field.section);
        ascii(sink,",\"offset_bytes\":");decimal(sink,field.value);ascii(sink,"}");
    }else{ascii(sink,"null");}
    ascii(sink,"}");
}

ModuleImageResult write_function_tables(usize sections,ArtifactSink sink,ModuleImageHost host,inout Buffer work) on cpu
    requires nonzero(sink.append) requires nonzero(host.section) requires nonzero(host.relocation) {
    usize record=0u64;
    usize section_index=0u64;
    while(section_index<sections){
        let section=host.section(host.context,section_index);
        if(is_pdata(section.name)){
            if(section.bytes.length%12u64!=0u64){return ModuleImageResult::RecordWidth;}
            usize at=0u64;
            while(at<section.bytes.length){
                let begin=pdata_address(section,at,sections,host);
                if(begin.status!=ModuleImageResult::Ready){return begin.status;}
                let end=pdata_address(section,at+4u64,sections,host);
                if(end.status!=ModuleImageResult::Ready){return end.status;}
                let unwind=pdata_address(section,at+8u64,sections,host);
                if(unwind.status!=ModuleImageResult::Ready){return unwind.status;}
                if(record!=0u64){ascii(sink,",");}
                ascii(sink,"{\"section_index\":");decimal(sink,section_index);
                ascii(sink,",\"offset_bytes\":");decimal(sink,at);
                ascii(sink,",\"record_bytes\":");json_hex(sink,image_slice(section.bytes,at,at+12u64));
                ascii(sink,",\"status\":");
                if(begin.position==PdataPosition::Resolved && end.position==PdataPosition::Resolved){
                    if(begin.section!=end.section){ascii(sink,"\"cross_section_range\"");}
                    else{
                        if(begin.value>end.value){return ModuleImageResult::Reversed;}
                        let span=RuntimeFunctionSpan(begin.section,begin.value,end.value,record);
                        append_encoded(address_of(work),address_of(span),size_of<RuntimeFunctionSpan>());
                        if(work.failed){return ModuleImageResult::NoMemory;}
                        ascii(sink,"\"resolved\"");
                    }
                }else{ascii(sink,"\"unresolved\"");}
                ascii(sink,",\"begin\":");write_pdata_address(sink,begin);
                ascii(sink,",\"end\":");write_pdata_address(sink,end);
                ascii(sink,",\"unwind\":");write_pdata_address(sink,unwind);ascii(sink,"}");
                at+=12u64;record+=1u64;
            }
        }
        section_index+=1u64;
    }
    return ModuleImageResult::Ready;
}

bool write_module_region(ArtifactSink sink,ModuleImageHost host,ImageSection section,
    usize section_index,usize start,usize end,bool function,usize record) on cpu
    requires nonzero(sink.append) requires nonzero(host.decode) {
    if(function){ascii(sink,"{\"kind\":\"runtime_function\",\"offset_bytes\":");}
    else{ascii(sink,"{\"kind\":\"unclassified\",\"offset_bytes\":");}
    decimal(sink,start);
    ascii(sink,",\"length_bytes\":");decimal(sink,end-start);
    let bytes=image_slice(section.bytes,start,end);
    ascii(sink,",\"bytes\":");json_hex(sink,bytes);ascii(sink,",\"instructions\":");
    if(function){
        if(host.decode(host.context,section_index,start,end,sink)==0){return false;}
        ascii(sink,",\"function_table_index\":");decimal(sink,record);
    }else{ascii(sink,"null");}
    ascii(sink,"}");return true;
}

void write_module_relocation(ArtifactSink sink,ImageRelocation row) on cpu requires nonzero(sink.append) {
    ascii(sink,"{\"offset_bytes\":");decimal(sink,row.offset);
    ascii(sink,",\"type\":");decimal(sink,u64(row.kind));ascii(sink,",\"target\":");
    if(row.imported!=0){
        ascii(sink,"{\"kind\":\"import\",\"library\":");json_string(sink,row.library);
        ascii(sink,",\"symbol\":");json_string(sink,row.symbol);
    }else{
        ascii(sink,"{\"kind\":\"section\",\"section_index\":");decimal(sink,row.section);
        ascii(sink,",\"offset_bytes\":");decimal(sink,u64(row.value));
    }
    ascii(sink,"}}");
}

ModuleImageResult write_module_sections(usize sections,ArtifactSink sink,ModuleImageHost host,Buffer spans) on cpu
    requires nonzero(sink.append) requires nonzero(host.section) requires nonzero(host.relocation)
    requires nonzero(host.decode) {
    let count=spans.length/size_of<RuntimeFunctionSpan>();
    if(count>1u64){qsort(spans.data,count,size_of<RuntimeFunctionSpan>(),c_function(compare_runtime_functions));}
    usize at=0u64;
    usize index=0u64;
    while(index<sections){
        let section=host.section(host.context,index);
        if(index!=0u64){ascii(sink,",");}
        ascii(sink,"{\"section_index\":");decimal(sink,index);
        ascii(sink,",\"name\":");json_string(sink,section.name);
        ascii(sink,",\"flags\":");decimal(sink,u64(section.flags));
        ascii(sink,",\"byte_length\":");decimal(sink,section.bytes.length);
        ascii(sink,",\"bytes\":");json_hex(sink,section.bytes);
        ascii(sink,",\"regions\":[");bool first=true;usize end=0u64;
        while(at<count){
            let span=unsafe_position<RuntimeFunctionSpan>(unsafe_address(address_bits(spans.data)+at*size_of<RuntimeFunctionSpan>()));
            if(span.section!=index){break;}
            if(span.start>end){
                if(!first){ascii(sink,",");}
                write_module_region(sink,host,section,index,end,span.start,false,0u64);first=false;
            }
            if(!first){ascii(sink,",");}
            if(!write_module_region(sink,host,section,index,span.start,span.end,true,span.record)){return ModuleImageResult::Decode;}
            first=false;end=max(end,span.end);at+=1u64;
        }
        if(end<section.bytes.length){
            if(!first){ascii(sink,",");}
            write_module_region(sink,host,section,index,end,section.bytes.length,false,0u64);
        }
        ascii(sink,"],\"relocations\":[");usize row=0u64;
        while(row<section.relocations){
            if(row!=0u64){ascii(sink,",");}
            write_module_relocation(sink,host.relocation(section.section,row));
            row+=1u64;
        }
        ascii(sink,"]}");index+=1u64;
    }
    return ModuleImageResult::Ready;
}

extern "C" ModuleImageResult write_module_image_report(usize sections,ArtifactSink sink,ModuleImageHost host) on cpu
    requires nonzero(sink.append) requires nonzero(host.section) requires nonzero(host.relocation)
    requires nonzero(host.symbol) requires nonzero(host.decode) {
    Buffer spans=Buffer(address(),0u64,0u64,false);
    ascii(sink,"{\"address_basis\":\"section_relative\",\"function_tables\":[");
    let status=write_function_tables(sections,sink,host,spans);
    if(status!=ModuleImageResult::Ready){release_artifact_bytes(spans.data);return status;}
    ascii(sink,"],\"sections\":[");
    let written=write_module_sections(sections,sink,host,spans);
    release_artifact_bytes(spans.data);
    if(written!=ModuleImageResult::Ready){return written;}
    ascii(sink,"],\"symbols\":[");bool first=true;
    ImageSymbol symbol=host.symbol(host.context);
    while(symbol.present!=0){
        if(!first){ascii(sink,",");}
        ascii(sink,"{\"name\":");json_string(sink,symbol.name);
        ascii(sink,",\"section_index\":");decimal(sink,symbol.section);
        ascii(sink,",\"offset_bytes\":");decimal(sink,u64(symbol.value));ascii(sink,"}");first=false;
        symbol=host.symbol(host.context);
    }
    ascii(sink,"]}");return ModuleImageResult::Ready;
}
