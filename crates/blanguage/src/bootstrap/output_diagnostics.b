module bootstrap.output_diagnostics;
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

void write_scalar_name(inout MessageWriter out, u32 scalar) on cpu {
    if (scalar == 0) { write_text(out, "f32"); return; }
    if (scalar == 1) { write_text(out, "u32"); return; }
    if (scalar == 2) { write_text(out, "i32"); return; }
    if (scalar == 3) { write_text(out, "bool"); return; }
    if (scalar == 4) { write_text(out, "u64"); return; }
    if (scalar == 5) { write_text(out, "i64"); return; }
    if (scalar == 6) { write_text(out, "f64"); return; }
    if (scalar == 7) { write_text(out, "u8"); return; }
    if (scalar == 8) { write_text(out, "i8"); return; }
    if (scalar == 9) { write_text(out, "u16"); return; }
    write_text(out, "i16");
}

void emit_condition_fail(u32 kind, NameBytes text, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (kind == 1) { emit_prefix_name(context, emit, 225, "输出条件没有编译期常量 ", text); return; }
    if (kind == 2) { emit_static(context, emit, 225, "公开输出条件的模块常量必须在接口中可见"); return; }
    if (kind == 3) { emit_static(context, emit, 225, "输出条件使用声明的变体名称"); return; }
    if (kind == 4) { emit_static(context, emit, 152, "整数除数的每个分量都必须是非零常量或在当前作用域已证明非零的值"); return; }
    u32 offset = kind - 100;
    u32 scalar = offset % 16;
    u32 op = offset / 16;
    if (op == 1 || op == 2) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "非法 ");
        write_scalar_name(out, scalar);
        write_text(out, " 常量 ");
        write_name(out, text);
        emit_buffer(context, emit, op == 1 ? 123 : 121, out);
        return;
    }
    if (op == 3) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "浮点常量超出有限 ");
        write_scalar_name(out, scalar);
        write_text(out, " 范围");
        emit_buffer(context, emit, 122, out);
        return;
    }
    emit_static(context, emit, 180, "负整数字面量超出其有符号类型范围");
}

void emit_path_error(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 225, "输出条件的字段选择来自输入或 returned 的声明布局"); return; }
    if (status == 2) { emit_static(context, emit, 225, "输出条件只引用按值输入快照、资源长度和实际 returned"); return; }
    if (status == 3) { emit_prefix_name(context, emit, 225, "输出条件没有输入或编译期常量 ", name); return; }
    if (status == 4) { emit_static(context, emit, 225, "公开输出条件的模块常量必须在接口中可见"); return; }
    if (status == 5) { emit_static(context, emit, 225, "输出条件使用声明的返回变体名称"); return; }
    if (status == 6) { emit_static(context, emit, 225, "输出条件的字段来自输入或returned"); return; }
    if (status == 7) { emit_static(context, emit, 225, "无返回值的函数没有returned输入"); return; }
    if (status == 8) { emit_prefix_name(context, emit, 225, "输出条件没有输入", name); return; }
    if (status == 9) { emit_static(context, emit, 225, "输出条件只引用按值输入快照、资源长度和实际returned"); return; }
}

void emit_validation_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 225, "initialized 是普通函数的 ensures 输出合同"); return; }
    if (status == 2) { emit_static(context, emit, 225, "输出条件必须产生bool值"); return; }
    if (status == 3) { emit_static(context, emit, 224, "任务条件输出所引用的实际输入快照未交接"); return; }
    if (status == 4) { emit_static(context, emit, 225, "range端点必须完全编译期求值，且为选中分量同类型的数值标量"); return; }
    if (status == 5) { emit_static(context, emit, 225, "cfn合同使用requires nonzero、ensures initialized及ensures memory"); return; }
    if (status == 6) { emit_static(context, emit, 225, "initialized需要实际write／inout参数或字段"); return; }
    if (status == 7) { emit_static(context, emit, 229, "条件dataset输出没有可交接的原初始化所有者"); return; }
}

void emit_written_error(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_prefix_name(context, emit, 229, "返回前没有完整初始化独占参数 ", name); return; }
    if (status == 2) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "返回前没有归还独占参数 ");
        write_name(out, name);
        write_text(out, " 的全部活动拥有资源");
        emit_buffer(context, emit, 229, out);
        return;
    }
    if (status == 3) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "返回分支没有满足 ");
        write_name(out, name);
        write_text(out, " 的条件输出初始化合同");
        emit_buffer(context, emit, 229, out);
        return;
    }
    if (status == 4) { emit_static(context, emit, 229, "返回分支没有满足dataset字段的条件初始化合同"); return; }
    if (status == 5) { emit_static(context, emit, 229, "条件输出分支没有实际拥有所声明的资源"); return; }
    if (status == 6) { emit_static(context, emit, 229, "未交付分支仍拥有输出资源；按实际返回关系交付，或由原所有者释放"); return; }
    if (status == 7) { emit_static(context, emit, 229, "条件输出分支没有实际构造用户拥有值"); return; }
    if (status == 8) { emit_static(context, emit, 229, "未交付分支仍拥有用户资源；按实际返回关系交付或由原所有者释放"); return; }
}

extern "C" void format_output_diagnostic(
    u32 domain, u32 status, NameBytes name,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit) {
    if (domain == 0) { emit_condition_fail(status, name, context, emit); return; }
    if (domain == 1) { emit_path_error(status, name, context, emit); return; }
    if (domain == 2) { emit_validation_error(status, context, emit); return; }
    if (domain == 3) { emit_written_error(status, name, context, emit); return; }
}
