module bootstrap.contract_diagnostics;
import blink.windows.native_rows;

struct MessageWriter { address data; u64 length; u64 capacity; };

void write_bytes(inout MessageWriter out, address bytes, u64 count) on cpu {
    if (count == 0u64) { return; }
    u64 needed = out.length + count;
    if (needed > out.capacity) {
        u64 capacity = out.capacity == 0u64 ? 128u64 : out.capacity * 2u64;
        while (capacity < needed) { capacity *= 2u64; }
        out.data = realloc_bytes(out.data, capacity);
        out.capacity = capacity;
    }
    copy_bytes(unsafe_address(address_bits(out.data) + out.length), bytes, count);
    out.length = needed;
}

void write_text<const N:u32>(inout MessageWriter out, read array<u8, N> value) on cpu {
    write_bytes(out, address_of(value[0]), u64(N));
}

void write_name(inout MessageWriter out, NameBytes value) on cpu {
    write_bytes(out, value.bytes, value.length);
}

void emit_static<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8, N> message) on cpu
    requires nonzero(emit) {
    emit(context, code, NameBytes(address_of(message[0]), u64(N)));
}

void emit_buffer(address context, cfn<void,address,u32,NameBytes> emit, u32 code, inout MessageWriter out) on cpu
    requires nonzero(emit) {
    emit(context, code, NameBytes(out.data, out.length));
    free_bytes(out.data);
}

void emit_prefix_name<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8, N> prefix, NameBytes name) on cpu
    requires nonzero(emit) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, prefix);
    write_name(out, name);
    emit_buffer(context, emit, code, out);
}

void emit_prefix_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 192, "前缀域约束需要命名dataset参数"); return; }
    if (status == 1) { emit_static(context, emit, 192, "前缀域约束需要独立形状1资源中的u32计数字段"); return; }
    emit_static(context, emit, 192, "requires prefix需要可读独立形状1资源中的u32计数字段");
}

void emit_validation_error(u32 status, NameBytes first, NameBytes second, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 225, "same_length声明输入dataset的requires前提"); return; }
    if (status == 2) { emit_static(context, emit, 225, "same_length需要两个dataset形参"); return; }
    if (status == 3) { emit_static(context, emit, 225, "值约束需要按值参数或其字段；不能读取原子位置或数据集元素"); return; }
    if (status == 4) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "约束字段 ");
        write_name(out, first);
        write_text(out, "：");
        write_name(out, second);
        emit_buffer(context, emit, 225, out);
        return;
    }
    if (status == 5) { emit_prefix_name(context, emit, 225, "共同元素资源路径需要实际dataset字段：", first); return; }
    if (status == 6) { emit_static(context, emit, 225, "共同元素合同需要实际输入参数"); return; }
    if (status == 7) { emit_static(context, emit, 225, "[*]需要实际CPU dataset输入及其共同元素模型"); return; }
    if (status == 8) { emit_static(context, emit, 225, "[*]需要实际dataset字段"); return; }
    if (status == 9) { emit_static(context, emit, 225, "[*]需要所选共同元素中的实际dataset字段"); return; }
    if (status == 10) { emit_static(context, emit, 225, "共同元素约束需要读取实际普通CPU dataset输入"); return; }
    if (status == 11) { emit_static(context, emit, 225, "共同元素约束需要实际dataset参数"); return; }
    if (status == 12) { emit_static(context, emit, 225, "[*]需要实际CPU dataset存储及其共同元素模型"); return; }
    if (status == 13) { emit_static(context, emit, 225, "约束需要所选共同元素的实际值或字段"); return; }
    if (status == 14) { emit_static(context, emit, 225, "nonzero 需要整数标量／向量或cfn函数地址的按值参数／字段"); return; }
    if (status == 15) { emit_static(context, emit, 225, "nonzero需要实际按值输入或其字段"); return; }
    if (status == 16) { emit_static(context, emit, 225, "资源约束需要 dataset、tile 或不可变 view 参数／字段"); return; }
    if (status == 17) { emit_static(context, emit, 225, "普通／cooperative 函数当前只接受 requires 值约束，不接受 ensures"); return; }
    if (status == 18) { emit_static(context, emit, 225, "memory只用于外部C声明或cfn，普通B正文沿实际访问推导"); return; }
    if (status == 19) { emit_static(context, emit, 225, "index 需要 u32 标量或向量的按值参数／字段"); return; }
    if (status == 20) { emit_static(context, emit, 225, "共同元素index的值与资源需要同一dataset元素作用域"); return; }
    if (status == 21) { emit_static(context, emit, 225, "contiguous需要write／inout普通位置参数或其字段"); return; }
    if (status == 22) { emit_static(context, emit, 225, "contiguous需要实际的位置借用"); return; }
    if (status == 23) { emit_static(context, emit, 225, "cleanup需要读取实际普通CPU输入"); return; }
    if (status == 24) { emit_static(context, emit, 225, "cleanup字段投影需要实际记录模型"); return; }
    if (status == 25) { emit_static(context, emit, 225, "cleanup需要实际按值输入或dataset共同元素"); return; }
    if (status == 26) { emit_static(context, emit, 225, "cleanup的[*]选择实际dataset共同元素"); return; }
    if (status == 27) { emit_static(context, emit, 225, "cleanup需要实际拥有字段"); return; }
    if (status == 28) { emit_static(context, emit, 225, "cleanup字段需要实际输入布局"); return; }
    emit_static(context, emit, 225, "cleanup需要实际字段或[*]路径");
}

extern "C" void format_contract_diagnostic(
    u32 domain, u32 status, NameBytes first, NameBytes second,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit) {
    if (domain == 0) { emit_prefix_error(status, context, emit); return; }
    if (domain == 1) { emit_validation_error(status, first, second, context, emit); return; }
    emit_prefix_name(context, emit, 226, "调用前尚未证明 ", first);
}
