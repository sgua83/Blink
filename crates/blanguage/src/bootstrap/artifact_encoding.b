module bootstrap.artifact_encoding;
import bootstrap.spirv_observation;
import blink.text_core;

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

extern "C" Encoding encode_spirv(address words,u64 count) on cpu {
    Buffer summary = Buffer(address(),0u64,0u64,false);
    Buffer instructions = Buffer(address(),0u64,0u64,false);
    Buffer diagnostic = Buffer(address(),0u64,0u64,false);
    let append = c_function(append_encoded);
    Host host = Host(address_of(summary),address_of(instructions),address_of(diagnostic),append);
    ReadOutcome decoded = read_module(Words(words,count),host);

    if (decoded.valid && !instructions.failed) {
        finish(host.summary,Text(instructions.data,instructions.length),append);
    }
    release_artifact_bytes(instructions.data);

    if (summary.failed || instructions.failed || diagnostic.failed) {
        release_artifact_bytes(summary.data);
        release_artifact_bytes(diagnostic.data);
        return Encoding(EncodedBytes(address(),0u64),0xffffffffffffffffu64,EncodeStatus::NoMemory);
    }
    if (decoded.valid) {
        release_artifact_bytes(diagnostic.data);
        return Encoding(EncodedBytes(summary.data,summary.length),decoded.word_offset,EncodeStatus::Ready);
    }
    release_artifact_bytes(summary.data);
    return Encoding(EncodedBytes(diagnostic.data,diagnostic.length),decoded.word_offset,EncodeStatus::FormatError);
}

void ascii<const N:u32>(ArtifactSink sink,read array<u8,N> bytes) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(bytes[0]),u64(N));
}

void decimal(ArtifactSink sink,u64 value) on cpu requires nonzero(sink.append) {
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

void json_string(ArtifactSink sink,EncodedBytes value) on cpu requires nonzero(sink.append) {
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

void json_hex(ArtifactSink sink,EncodedBytes bytes) on cpu requires nonzero(sink.append) {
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
