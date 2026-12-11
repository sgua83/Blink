module bootstrap.prefix_diagnostics;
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

void emit_static<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8, N> message) on cpu
    requires nonzero(emit) {
    emit(context, code, NameBytes(address_of(message[0]), u64(N)));
}

void emit_prefix_name<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8, N> prefix, NameBytes name) on cpu
    requires nonzero(emit) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, prefix);
    write_bytes(out, name.bytes, name.length);
    emit(context, code, NameBytes(out.data, out.length));
    free_bytes(out.data);
}

void emit_bind_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 192, "前缀域约束需要命名 dataset 参数"); return; }
    if (status == 2) { emit_static(context, emit, 173, "未知集合运算数据集"); return; }
    if (status == 3) { emit_static(context, emit, 174, "未知集合运算字段"); return; }
    if (status == 4) { emit_static(context, emit, 175, "集合运算字段需要 U32"); return; }
    if (status == 5) { emit_static(context, emit, 192, "前缀域约束需要独立形状 1 资源中的 u32 计数字段"); return; }
    if (status == 6) { emit_static(context, emit, 192, "requires prefix 的计数参数需要 read 或 inout 能力"); return; }
    if (status == 7) { emit_static(context, emit, 225, "整域接口接受prefix域约束及same_length长度前提；值约束用于普通／cooperative函数"); return; }
    emit_static(context, emit, 193, "ensures prefix 未由本函数当前生产证明或有效输入能力支持");
}

void emit_element_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 2) { emit_static(context, emit, 225, "整域字段值条件声明实际输入前提；输出由完整真实写入推导"); return; }
    if (status == 3) { emit_static(context, emit, 225, "整域字段值条件需要实际dataset共同元素的[*]字段选择"); return; }
    if (status == 4) { emit_static(context, emit, 225, "整域字段值条件需要实际dataset共同元素源"); return; }
    if (status == 5) { emit_static(context, emit, 225, "共同输入字段需要普通read或inout访问"); return; }
    if (status == 7) { emit_static(context, emit, 225, "index字段需要u32标量或向量分量"); return; }
    emit_static(context, emit, 225, "整域index需要独立dataset目标");
}

void emit_stage_error(u32 status, NameBytes extra, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 191, "prefix 计数缺少当前类型作用域中的生产证明或接口能力，或已被其他阶段改写"); return; }
    if (status == 1) { emit_static(context, emit, 226, "整域调用前尚未证明共同字段的数值／目标索引前提"); return; }
    if (status == 2) { emit_static(context, emit, 194, "集合前缀域需要 dataset 和计数字段"); return; }
    if (status == 3) { emit_static(context, emit, 194, "集合前缀域需要命名 dataset"); return; }
    if (status == 4) { emit_prefix_name(context, emit, 175, "集合运算字段需要 ", extra); return; }
    if (status == 5) { emit_static(context, emit, 172, "集合输入需要 dataset.field 或 prefix(dataset,count.field).field"); return; }
    emit_static(context, emit, 172, "集合运算参数必须是命名数据集字段");
}

void emit_operation_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 185, "append不能写出持久view载荷；原引用图须保持"); return; }
    if (status == 2) { emit_static(context, emit, 221, "append 输出／计数不能与本阶段普通独占元素或 tile 输入域重叠"); return; }
    if (status == 3) { emit_static(context, emit, 222, "同一并行阶段的 append 输出与计数必须一对一配对"); return; }
    if (status == 4) { emit_static(context, emit, 220, "clear_prefix(输出, 计数字段) 需要两个参数"); return; }
    if (status == 5) { emit_static(context, emit, 190, "集合输入／输出需要命名 dataset"); return; }
    if (status == 6) { emit_static(context, emit, 221, "clear_prefix 需要独立的普通可写输出和形状 1 的 u32 计数字段"); return; }
    if (status == 7) { emit_static(context, emit, 220, "append(输出, 计数字段, 完整记录值) 需要三个参数"); return; }
    if (status == 8) { emit_static(context, emit, 221, "append 输出需要命名 dataset"); return; }
    emit_static(context, emit, 221, "append 需要普通独占元素／tile 输入域之外的可写输出及独立 inout 形状 1 资源中的 u32 计数字段；两者不能别名");
}

extern "C" void format_prefix_diagnostic(
    u32 domain, u32 status, NameBytes extra,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit) {
    if (domain == 0) { emit_bind_error(status, context, emit); return; }
    if (domain == 1) { emit_element_error(status, context, emit); return; }
    if (domain == 2) { emit_stage_error(status, extra, context, emit); return; }
    emit_operation_error(status, context, emit);
}
