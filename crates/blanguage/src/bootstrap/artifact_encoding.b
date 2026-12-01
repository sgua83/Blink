module bootstrap.artifact_encoding;
import bootstrap.spirv_observation;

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

void ascii<const N:u32>(inout Buffer output,read array<u8,N> bytes) on cpu {
    append_encoded(address_of(output),address_of(bytes[0]),u64(N));
}

void decimal(inout Buffer output,u64 value) on cpu {
    array<u8,20> digits;
    u64 base = address_bits(address_of(digits[0]));
    u64 first = 20u64;
    u64 remaining = value;
    while (first == 20u64 || remaining != 0u64) {
        first -= 1u64;
        unsafe_position<u8>(unsafe_address(base + first)) = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
    }
    append_encoded(address_of(output),unsafe_address(base + first),20u64 - first);
}

u8 hex_digit(u8 value) on cpu {
    return value < 10 ? value + 48 : value + 87;
}

void escape_symbol_byte(inout Buffer output,u8 value) on cpu {
    if (value == 34) { ascii(output,"\\\""); }
    else if (value == 92) { ascii(output,"\\\\"); }
    else if (value == 10) { ascii(output,"\\n"); }
    else if (value == 13) { ascii(output,"\\r"); }
    else if (value == 9) { ascii(output,"\\t"); }
    else if (value == 0) { ascii(output,"\\0"); }
    else {
        ascii(output,"\\u{");
        array<u8,2> digits = array<u8,2>(hex_digit(value >> 4),hex_digit(value & 15));
        u64 start = value < 16 ? 1u64 : 0u64;
        append_encoded(address_of(output),unsafe_address(address_bits(address_of(digits[0])) + start),2u64 - start);
        ascii(output,"}");
    }
}

void symbol_name(inout Buffer output,EncodedBytes value) on cpu {
    // The compiler's identifiers and C link strings use their original ASCII names.
    ascii(output,"\"");
    u64 base = address_bits(value.data);
    u64 first = 0u64;
    u64 index = 0u64;
    while (index < value.length) {
        u8 byte = unsafe_position<u8>(unsafe_address(base + index));
        if (byte < 32 || byte == 127 || byte == 34 || byte == 92) {
            append_encoded(address_of(output),unsafe_address(base + first),index - first);
            escape_symbol_byte(output,byte);
            first = index + 1u64;
        }
        index += 1u64;
    }
    append_encoded(address_of(output),unsafe_address(base + first),value.length - first);
    ascii(output,"\"");
}

void print_scalar(inout Buffer output,u32 scalar) on cpu {
    if (scalar == 0) { ascii(output,"F32"); }
    else if (scalar == 1) { ascii(output,"U32"); }
    else if (scalar == 2) { ascii(output,"I32"); }
    else if (scalar == 3) { ascii(output,"Bool"); }
    else if (scalar == 4) { ascii(output,"U64"); }
    else if (scalar == 5) { ascii(output,"I64"); }
    else if (scalar == 6) { ascii(output,"F64"); }
    else if (scalar == 7) { ascii(output,"U8"); }
    else if (scalar == 8) { ascii(output,"I8"); }
    else if (scalar == 9) { ascii(output,"U16"); }
    else { ascii(output,"I16"); }
}

extern "C" RelocationText encode_relocations(address source,u64 count,cfn<RelocationRow,address,u64> row) on cpu
    requires nonzero(row) {
    Buffer output = Buffer(address(),0u64,0u64,false);
    u64 index = 0u64;
    while (index < count && !output.failed) {
        RelocationRow value = row(source,index);
        decimal(output,value.offset);
        if (value.kind == RelocationKind::Print) {
            ascii(output," Print(");
            print_scalar(output,value.scalar);
            ascii(output,")\n");
        } else if (value.kind == RelocationKind::External) {
            ascii(output," External { library: ");
            symbol_name(output,value.first);
            ascii(output,", symbol: ");
            symbol_name(output,value.second);
            ascii(output," }\n");
        } else {
            ascii(output," Function(");
            symbol_name(output,value.first);
            ascii(output,")\n");
        }
        index += 1u64;
    }
    if (output.failed) {
        release_artifact_bytes(output.data);
        return RelocationText(EncodedBytes(address(),0u64),1);
    }
    return RelocationText(EncodedBytes(output.data,output.length),0);
}
