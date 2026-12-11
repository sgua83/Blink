module bootstrap.operator_diagnostics;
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

void write_u64(inout MessageWriter out, u64 value) on cpu {
    array<u8, 20> digits;
    address base = address_of(digits[0]);
    u64 at = 20u64;
    u64 remaining = value;
    while (at == 20u64 || remaining != 0u64) {
        at -= 1u64;
        unsafe_position<u8>(unsafe_address(address_bits(base) + at)) = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
    }
    write_bytes(out, unsafe_address(address_bits(base) + at), 20u64 - at);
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

void emit_mismatch(address context, cfn<void,address,u32,NameBytes> emit, NameBytes expected, NameBytes actual) on cpu
    requires nonzero(emit) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "类型不匹配：需要 ");
    write_name(out, expected);
    write_text(out, "，实际为 ");
    write_name(out, actual);
    emit_buffer(context, emit, 124, out);
}

void emit_prefix_name<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8, N> prefix, NameBytes name) on cpu
    requires nonzero(emit) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, prefix);
    write_name(out, name);
    emit_buffer(context, emit, code, out);
}

void emit_name_suffix<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, NameBytes name, read array<u8, N> suffix) on cpu
    requires nonzero(emit) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_name(out, name);
    write_text(out, suffix);
    emit_buffer(context, emit, code, out);
}

void emit_core_basic(u32 status, NameBytes first, NameBytes second, NameBytes third, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 124) { emit_mismatch(context, emit, first, second); return; }
    if (status == 146) { emit_static(context, emit, 146, "数值一元运算需要数值类型"); return; }
    if (status == 148) { emit_static(context, emit, 148, "不同数值类型必须显式转换"); return; }
    if (status == 149) { emit_static(context, emit, 149, "向量维度不匹配"); return; }
    if (status == 150) { emit_static(context, emit, 150, "bool 只支持逻辑或相等运算"); return; }
    if (status == 151) { emit_static(context, emit, 151, "位运算与取余需要整数"); return; }
    if (status == 177) { emit_static(context, emit, 177, "当前类型不支持该一元运算"); return; }
    if (status == 178) { emit_prefix_name(context, emit, 178, "未知二元运算 ", third); return; }
}

void emit_core_extra(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 268) { emit_static(context, emit, 268, "编号枚举只直接比较同类型值；数值运算先显式取得声明的整数表示"); return; }
    if (status == 269) { emit_static(context, emit, 269, "结果值的运算先通过 match 或 try 取得对应载荷"); return; }
    if (status == 1471) { emit_static(context, emit, 147, "C函数地址只比较同签名的完整身份，不参与数值运算或次序比较"); return; }
    if (status == 1472) { emit_static(context, emit, 147, "address只比较完整地址身份；数值运算须显式取得address_bits"); return; }
    if (status == 1473) { emit_static(context, emit, 147, "不透明身份只支持完整身份的相等或不等比较"); return; }
    if (status == 1474) { emit_static(context, emit, 147, "结构体和资源视图不能作为数值进行运算"); return; }
    if (status == 2371) { emit_static(context, emit, 237, "矩阵运算需要相容矩阵、f32 标量或匹配列数的 float 向量"); return; }
    if (status == 2372) { emit_static(context, emit, 237, "左侧需要 f32 标量或匹配行数的 float 向量，且只支持乘法"); return; }
    if (status == 2373) { emit_static(context, emit, 237, "矩阵维度或运算不相容；乘法使用行列内积"); return; }
}

void emit_geometry(u32 status, NameBytes first, NameBytes second, u64 value, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) {
        u32 builtin = u32(value >> 32u64);
        if (builtin == 1) { emit_static(context, emit, 153, "dot 需要两个向量"); return; }
        if (builtin == 4) { emit_static(context, emit, 153, "cross 需要两个 float3"); return; }
        emit_static(context, emit, 153, "length／normalize 需要一个向量");
        return;
    }
    if (status == 2) { emit_mismatch(context, emit, first, second); return; }
    if (status == 3) { emit_static(context, emit, 154, "dot 需要 float 向量"); return; }
    if (status == 4) { emit_static(context, emit, 154, "需要 float 向量"); return; }
    if (status == 5) {
        array<u8, 6> float3 = "float3";
        NameBytes actual = (value & 0xffffffffu64) == 0u64 ? first : second;
        emit_mismatch(context, emit, NameBytes(address_of(float3[0]), 6u64), actual);
        return;
    }
}

void emit_construct_a(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 154, "cfn构造只接受空值或同签名函数值；原生地址解释须显式unsafe_function"); return; }
    if (status == 2) { emit_static(context, emit, 154, "C函数地址不能转换为数值或其他身份；地址解释须显式function_address"); return; }
    if (status == 3) { emit_static(context, emit, 154, "address构造只接受空值或同型地址；整数解释须显式unsafe_address"); return; }
    if (status == 4) { emit_static(context, emit, 154, "address不能隐式转换为数值；位模式须显式address_bits"); return; }
    if (status == 5) { emit_static(context, emit, 154, "handle构造只接受空值或同类型身份；外部身份解释须显式unsafe_handle"); return; }
    if (status == 6) { emit_static(context, emit, 154, "不透明handle不能转换为数值或公开其载荷"); return; }
    if (status == 7) { emit_static(context, emit, 269, "结果值须先通过 match 或 try 取得对应载荷"); return; }
}

void emit_construct_b(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 8) { emit_static(context, emit, 268, "枚举值只直接取回其声明的整数表示；其他数值转换在该整数上显式进行"); return; }
    if (status == 9) { emit_static(context, emit, 238, "数组不能转换成数值标量／向量；先取得数组元素"); return; }
    if (status == 10) { emit_static(context, emit, 237, "矩阵不能转换成数值标量／向量；先取得行字段"); return; }
    if (status == 11) { emit_static(context, emit, 185, "view 不能转换成数值或重解释设备地址"); return; }
    if (status == 12) { emit_static(context, emit, 237, "矩阵构造接收数值分量或相同类型矩阵"); return; }
    if (status == 13) { emit_static(context, emit, 157, "类型构造的分量数不匹配"); return; }
    if (status == 14) { emit_static(context, emit, 157, "矩阵构造需要全部行优先分量，或一个对角标量"); return; }
}

void emit_bitcast(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_name_suffix(context, emit, 153, name, " 需要一个参数"); return; }
    if (status == 2) { emit_name_suffix(context, emit, 154, name, " 需要对应位宽的数值标量；32位也接受向量"); return; }
}

void emit_math(u32 status, NameBytes name, u64 value, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_name(out, name);
        write_text(out, " 需要 ");
        write_u64(out, value);
        write_text(out, " 个参数");
        emit_buffer(context, emit, 153, out);
        return;
    }
    if (status == 2) { emit_name_suffix(context, emit, 154, name, " 需要相同浮点类型；f32 向量须维度相容"); return; }
    if (status == 3) { emit_prefix_name(context, emit, 179, "未知数学运算 ", name); return; }
}

void emit_subgroup(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 195, "subgroup 协作需要显式 on gpu，不能作为 CPU／通用 compute 语义"); return; }
    if (status == 2) { emit_static(context, emit, 196, "subgroup 操作参数数量不符"); return; }
    if (status == 3) { emit_static(context, emit, 197, "subgroup 数值协作需要数值标量／向量，广播与 shuffle 也支持 bool；不能传记录或资源 view"); return; }
    if (status == 4) { emit_static(context, emit, 197, "subgroup 按位协作只接受整数标量或向量"); return; }
}

void emit_atomic_a(u32 status, NameBytes name, u64 value, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 217, "atomic_store(目标, 值, 内存序) 需要三个参数"); return; }
    if (status == 2) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_name(out, name);
        write_text(out, " 需要 ");
        write_u64(out, value);
        write_text(out, " 个参数，最后显式提供内存序；比较交换提供成功与失败两种序");
        emit_buffer(context, emit, 217, out);
        return;
    }
    if (status == 3) { emit_static(context, emit, 216, "原子内存序需要显式 relaxed、acquire、release 或 acq_rel"); return; }
    if (status == 4) { emit_static(context, emit, 216, "atomic_store 的内存序只能是 relaxed 或 release"); return; }
    if (status == 5) { emit_static(context, emit, 216, "atomic_load 的内存序只能是 relaxed 或 acquire"); return; }
}

void emit_atomic_b(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 6) { emit_static(context, emit, 216, "比较交换失败序不得带 release，也不得强于成功序"); return; }
    if (status == 7) { emit_prefix_name(context, emit, 158, "未知原子操作 ", name); return; }
    if (status == 8) { emit_static(context, emit, 215, "原子位置只支持 u32/i32/u64/i64 标量"); return; }
    if (status == 9) { emit_static(context, emit, 215, "原子目标只支持 u32/i32/u64/i64 标量字段"); return; }
    if (status == 10) { emit_static(context, emit, 214, "原子借用需要显式 atomic dataset／tile 字段或已有原子参数"); return; }
}

void emit_matrix_intrinsic(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 153, "矩阵内建需要一个矩阵参数"); return; }
    if (status == 2) { emit_static(context, emit, 237, "矩阵内建需要 floatRxC 矩阵"); return; }
    if (status == 3) { emit_static(context, emit, 237, "行列式和逆矩阵需要方阵"); return; }
}

void emit_results_a(u32 status, NameBytes first, NameBytes second, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) {
        MessageWriter out = MessageWriter(address(), 0u64, 0u64);
        write_name(out, first);
        write_text(out, "没有变体分支");
        write_name(out, second);
        emit_buffer(context, emit, 269, out);
        return;
    }
    if (status == 2) { emit_static(context, emit, 269, "void 结果分支不接受载荷"); return; }
    if (status == 3) { emit_static(context, emit, 269, "结果分支需要一个匹配类型的载荷"); return; }
    if (status == 4) { emit_static(context, emit, 269, "match需要带载荷变体或result值"); return; }
    if (status == 5) { emit_static(context, emit, 269, "同一变体分支不能重复"); return; }
    if (status == 6) { emit_static(context, emit, 269, "有载荷分支需要名称或_模式"); return; }
    if (status == 7) { emit_static(context, emit, 269, "无载荷分支没有可绑定的数据"); return; }
}

void emit_results_b(u32 status, u64 value, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 8) { emit_static(context, emit, 269, "match必须处理声明的全部变体分支"); return; }
    if (status == 9) { emit_static(context, emit, 141, "dataset 字段不存在"); return; }
    if (status == 10) { emit_static(context, emit, 200, "需要命名 dataset 或其字段"); return; }
    if (status == 11) { emit_static(context, emit, 224, "拥有资源的记录通过移动构造，不能复制为普通值"); return; }
    if (status == 12) { emit_static(context, emit, 269, "结果通过 Ok／Err 构造，不能直接构造原始存储"); return; }
    if (status == 13) { emit_static(context, emit, 268, "编号枚举构造需要一个同类型值或其声明的整数表示"); return; }
    if (status == 14) {
        if (value == 0u64) { emit_static(context, emit, 157, "记录构造需要按声明顺序提供每个字段"); return; }
        emit_static(context, emit, 157, "array 构造需要全部元素，或一个填充值");
        return;
    }
}

extern "C" void format_operator_diagnostic(
    u32 domain, u32 status, NameBytes first, NameBytes second, NameBytes third, u64 value,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit) {
    if (domain == 0) {
        if (status < 200) { emit_core_basic(status, first, second, third, context, emit); return; }
        emit_core_extra(status, context, emit);
        return;
    }
    if (domain == 1) { emit_geometry(status, first, second, value, context, emit); return; }
    if (domain == 2) {
        if (status <= 7) { emit_construct_a(status, context, emit); return; }
        emit_construct_b(status, context, emit);
        return;
    }
    if (domain == 3) { emit_bitcast(status, first, context, emit); return; }
    if (domain == 4) { emit_math(status, first, value, context, emit); return; }
    if (domain == 5) { emit_subgroup(status, context, emit); return; }
    if (domain == 6) {
        if (status <= 5) { emit_atomic_a(status, first, value, context, emit); return; }
        emit_atomic_b(status, first, context, emit);
        return;
    }
    if (domain == 7) { emit_matrix_intrinsic(status, context, emit); return; }
    if (domain == 8) {
        if (status <= 7) { emit_results_a(status, first, second, context, emit); return; }
        emit_results_b(status, value, context, emit);
        return;
    }
}
