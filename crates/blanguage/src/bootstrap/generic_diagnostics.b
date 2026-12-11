module bootstrap.generic_diagnostics;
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

void write_u32(inout MessageWriter out, u32 value) on cpu {
    array<u8, 12> digits;
    address base = address_of(digits[0]);
    u64 at = 12u64;
    u32 remaining = value;
    while (at == 12u64 || remaining != 0) {
        at -= 1u64;
        unsafe_position<u8>(unsafe_address(address_bits(base) + at)) = u8(48 + remaining % 10);
        remaining /= 10;
    }
    write_bytes(out, unsafe_address(address_bits(base) + at), 12u64 - at);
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

void emit_problem_a(u32 status, NameBytes name, NameBytes first_text, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 235, "泛型实参必须完整给出，或只给全部 const 实参并推导类型"); return; }
    if (status == 1) { emit_static(context, emit, 231, "此泛型位置需要普通值类型"); return; }
    if (status == 2) { emit_static(context, emit, 231, "类型实参不能直接是资源包装"); return; }
    if (status == 3) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "类型 ");
        write_name(out, first_text);
        write_text(out, " 不属于参数 ");
        write_name(out, name);
        write_text(out, " 的允许集合");
        emit_buffer(context, emit, 231, out);
        return;
    }
    if (status == 4) { emit_static(context, emit, 231, "资源句柄不能用于普通值类型参数推导"); return; }
    if (status == 5) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "无法推导类型参数 ");
        write_name(out, name);
        write_text(out, "，请显式指定全部类型实参");
        emit_buffer(context, emit, 231, out);
        return;
    }
    if (status == 6) { emit_static(context, emit, 235, "const 实参需要 u32 编译期表达式"); return; }
    if (status == 7) { emit_static(context, emit, 235, "const 参数的重复静态推导不一致"); return; }
}

void emit_problem_b(u32 status, NameBytes name, NameBytes first_text, NameBytes second_text, u32 first_value, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 8) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "const 参数 ");
        write_name(out, name);
        write_text(out, " 无法从静态形状或名义类型推导，请显式指定");
        emit_buffer(context, emit, 235, out);
        return;
    }
    if (status == 9) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "const 实参 ");
        write_u32(out, first_value);
        write_text(out, " 不属于 ");
        write_name(out, name);
        write_text(out, " 的允许值域");
        emit_buffer(context, emit, 235, out);
        return;
    }
    if (status == 10) { emit_static(context, emit, 231, "view 类型参数需要不可变 view 实参或位置"); return; }
    if (status == 11) { emit_static(context, emit, 232, "类型参数已代表完整类型，不能再附加实参"); return; }
    if (status == 12) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "类型 ");
        write_name(out, second_text);
        write_text(out, " 不满足参数 ");
        write_name(out, name);
        write_text(out, " 的普通值类型或有限集合约束");
        emit_buffer(context, emit, 231, out);
        return;
    }
    if (status == 13) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "类型不匹配：需要 ");
        write_name(out, first_text);
        write_text(out, "，实际为 ");
        write_name(out, second_text);
        emit_buffer(context, emit, 124, out);
        return;
    }
    if (status == 14) { emit_static(context, emit, 263, "cfn类型推导需要相同函数签名种类"); return; }
    if (status == 15) { emit_static(context, emit, 263, "cfn类型推导需要相同参数数量"); return; }
}

void emit_problem_c(u32 status, NameBytes name, NameBytes second_text, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 16) { emit_static(context, emit, 263, "cfn签名只接受类型"); return; }
    if (status == 17) { emit_static(context, emit, 124, "cfn参数访问方式不匹配"); return; }
    if (status == 18) { emit_static(context, emit, 263, "cfn位置参数使用read<T>／write<T>／inout<T>"); return; }
    if (status == 19) { emit_static(context, emit, 269, "结果类型推导需要相同结果种类"); return; }
    if (status == 20) { emit_static(context, emit, 269, "结果实参需要类型"); return; }
    if (status == 21) { emit_static(context, emit, 238, "array 类型推导需要相同数组种类"); return; }
    if (status == 22) { emit_static(context, emit, 238, "array 首参数需要值类型"); return; }
    if (status == 23) { emit_static(context, emit, 238, "array 需要元素类型和固定长度"); return; }
    if (status == 24) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "不能从 ");
        write_name(out, second_text);
        write_text(out, " 推导记录 ");
        write_name(out, name);
        write_text(out, " 的类型参数");
        emit_buffer(context, emit, 232, out);
        return;
    }
    if (status == 25) { emit_static(context, emit, 232, "记录类型位置需要类型实参"); return; }
}

void emit_problem_d(u32 status, NameBytes name, u32 first_value, u32 second_value, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 26) { emit_static(context, emit, 235, "dataset 的重复长度推导不一致"); return; }
    if (status == 27) { emit_static(context, emit, 263, "cfn const推导需要同类函数签名"); return; }
    if (status == 28) { emit_static(context, emit, 263, "cfn const推导需要相同参数数量"); return; }
    if (status == 29) { emit_static(context, emit, 269, "结果 const 推导需要相同结果种类"); return; }
    if (status == 30) { emit_static(context, emit, 238, "array 值推导需要相同数组种类"); return; }
    if (status == 31) { emit_static(context, emit, 235, "array 的重复长度推导不一致"); return; }
    if (status == 32) { emit_static(context, emit, 232, "无法从不同名义记录推导 const 参数"); return; }
    if (status == 33) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "const 参数 ");
        write_name(out, name);
        write_text(out, " 的名义实参不一致：");
        write_u32(out, first_value);
        write_text(out, " 与 ");
        write_u32(out, second_value);
        emit_buffer(context, emit, 235, out);
        return;
    }
    if (status == 34) { emit_prefix_name(context, emit, 31, "未知或不明确的记录类型 ", name); return; }
    if (status == 35) { emit_prefix_name(context, emit, 31, "未知记录 ", name); return; }
}

void emit_named_set(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_prefix_name(context, emit, 233, "未知或不明确的类型集合 ", name); return; }
    if (status == 1) { emit_static(context, emit, 233, "类型集合至少需要一个具体成员类型"); return; }
    if (status == 2) { emit_prefix_name(context, emit, 233, "类型集合与记录约束递归引用 ", name); return; }
    if (status == 3) { emit_static(context, emit, 233, "类型集合成员必须是普通值类型，不能直接是资源包装"); return; }
}

void emit_use_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 232, "类型参数已代表完整具体类型，不能再附加类型实参"); return; }
    if (status == 2) { emit_static(context, emit, 232, "资源包装的元素需要普通存储类型，不能再次包装资源"); return; }
    if (status == 3) { emit_static(context, emit, 232, "类型参数已代表完整类型，不能再附加实参"); return; }
    if (status == 4) { emit_static(context, emit, 235, "const 参数不是可调用函数"); return; }
    if (status == 5) { emit_static(context, emit, 235, "局部绑定不能覆盖本函数的 const 参数"); return; }
}

void emit_parameter_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 231, "类型参数不能覆盖内置类型或当前声明名"); return; }
    if (status == 2) { emit_static(context, emit, 235, "const 参数至少需要一个允许的 u32 值"); return; }
    if (status == 3) { emit_static(context, emit, 235, "const 参数不能覆盖内置名称、当前声明名或普通参数"); return; }
}

extern "C" void format_generic_diagnostic(
    u32 domain, u32 status, NameBytes name, NameBytes first_text, NameBytes second_text,
    u32 first_value, u32 second_value, address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit) {
    if (domain == 0) {
        if (status <= 7) { emit_problem_a(status, name, first_text, context, emit); return; }
        if (status <= 15) { emit_problem_b(status, name, first_text, second_text, first_value, context, emit); return; }
        if (status <= 25) { emit_problem_c(status, name, second_text, context, emit); return; }
        emit_problem_d(status, name, first_value, second_value, context, emit);
        return;
    }
    if (domain == 1) { emit_named_set(status, name, context, emit); return; }
    if (domain == 2) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_text(out, "const 参数 ");
        write_name(out, name);
        write_text(out, "=0 不满足 requires nonzero(");
        write_name(out, name);
        write_text(out, ")");
        emit_buffer(context, emit, 226, out);
        return;
    }
    if (domain == 3) { emit_use_error(status, context, emit); return; }
    if (domain == 4) { emit_parameter_error(status, context, emit); return; }
}
