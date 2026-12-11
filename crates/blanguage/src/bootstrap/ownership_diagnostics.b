module bootstrap.ownership_diagnostics;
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

void write_u64(inout MessageWriter out, u64 value) on cpu {
    array<u8, 24> digits;
    u32 pos = 24;
    u64 current = value;
    if (current == 0u64) {
        pos = 23;
        digits[23] = u8(48);
    } else {
        while (current != 0u64 && pos > 0) {
            pos -= 1;
            digits[pos] = u8(48u64 + (current % 10u64));
            current = current / 10u64;
        }
    }
    write_bytes(out, unsafe_address(address_bits(address_of(digits[0])) + u64(pos)), u64(24 - pos));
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

void emit_owned_value_error(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 224, "普通值与拥有资源不能互换，结果交接需要相同载荷与所有权类型"); return; }
    if (status == 1) { emit_static(context, emit, 224, "read聚合需要拥有记录、数组或变体"); return; }
    if (status == 2) { emit_static(context, emit, 227, "只读借用需要已初始化且未移动的全部活动资源"); return; }
    if (status == 3) { emit_static(context, emit, 224, "read需要实际普通值或拥有聚合"); return; }
    if (status == 4) { emit_static(context, emit, 141, "拥有值字段不存在"); return; }
    if (status == 5) { emit_static(context, emit, 141, "read字段需要实际记录或普通值"); return; }
    if (status == 6) { emit_static(context, emit, 224, "read下标需要实际数组或存储"); return; }
    if (status == 7) { emit_static(context, emit, 224, "聚合只读下标需要固定拥有数组"); return; }
    if (status == 8) { emit_static(context, emit, 137, "拥有数组下标有效性无法静态证明"); return; }
    if (status == 9) { emit_static(context, emit, 227, "资源字段仍被游标或位置借用，不能移动拥有值"); return; }
    if (status == 10) { emit_static(context, emit, 227, "拥有值存在未初始化或已移动的资源字段"); return; }
    if (status == 11) { emit_static(context, emit, 224, "拥有结果属于普通CPU应用资源组织"); return; }
    if (status == 12) { emit_static(context, emit, 224, "拥有变体属于普通CPU应用资源组织"); return; }
    if (status == 13) { emit_static(context, emit, 269, "void分支没有载荷"); return; }
    if (status == 14) { emit_static(context, emit, 269, "结果分支需要一个载荷"); return; }
    if (status == 15) { emit_static(context, emit, 228, "结果分支需要载荷"); return; }
    if (status == 16) { emit_static(context, emit, 224, "任务只能从start_task取得"); return; }
    if (status == 17) { emit_static(context, emit, 224, "拥有包装的资源载荷须用into_inner移出，不能部分移动其字段"); return; }
    if (status == 18) { emit_static(context, emit, 269, "try需要一个结果表达式"); return; }
    if (status == 19) { emit_static(context, emit, 269, "try需要结果"); return; }
    if (status == 20) { emit_static(context, emit, 269, "try所在函数必须返回结果"); return; }
    if (status == 21) { emit_static(context, emit, 269, "match需要变体值"); return; }
    if (status == 22) { emit_static(context, emit, 269, "match需要带载荷变体或result值"); return; }
    if (status == 23) { emit_static(context, emit, 224, "dataset借用需要实际资源或拥有数据的临时值"); return; }
    if (status == 24) { emit_prefix_name(context, emit, 125, "重复局部变量或覆盖参数 ", name); return; }
    if (status == 25) { emit_static(context, emit, 228, "void分支没有可绑定值"); return; }
    if (status == 26) { emit_static(context, emit, 125, "重复局部绑定"); return; }
    if (status == 27) { emit_static(context, emit, 269, "带载荷变体通过声明的分支构造"); return; }
    if (status == 28) { emit_static(context, emit, 224, "拥有资源的记录由普通CPU应用函数组织"); return; }
    if (status == 29) { emit_static(context, emit, 157, "记录构造需要按声明顺序提供每个字段"); return; }
    if (status == 30) { emit_static(context, emit, 228, "记录字段需要值或拥有资源"); return; }
    if (status == 31) { emit_static(context, emit, 157, "拥有数组构造需要逐项交付全部元素，不能复制一个拥有值填充"); return; }
    if (status == 32) { emit_static(context, emit, 224, "独占临时参数需要实际拥有值或dataset"); return; }
    if (status == 33) { emit_static(context, emit, 227, "read聚合不能提升为独占借用"); return; }
    if (status == 34) { emit_static(context, emit, 227, "inout聚合需要全部活动拥有资源"); return; }
    if (status == 35) { emit_static(context, emit, 227, "dataset的元素仍被游标或位置借用，不能移动拥有值"); return; }
    if (status == 36) { emit_static(context, emit, 227, "借用资源不能从拥有位置移动"); return; }
    if (status == 37) { emit_static(context, emit, 227, "拥有位置仍有未初始化或已经移动的资源"); return; }
    if (status == 38) { emit_static(context, emit, 224, "拥有内容只支持整份移动赋值"); return; }
    emit_static(context, emit, 228, "拥有赋值需要实际值或资源");
}

void emit_ownership_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 185, "持久dataset的view载荷不可写或独占借出；数值字段按原权限修改"); return; }
    if (status == 1) { emit_static(context, emit, 227, "独占借用位置不能包含重复分量"); return; }
    if (status == 2) { emit_static(context, emit, 227, "read聚合的元数据与普通字段不能写入或取得独占借用"); return; }
    if (status == 3) { emit_static(context, emit, 227, "write／inout 需要当前独占元素或可变局部位置，不能借用只读或原子共享位置"); return; }
    emit_static(context, emit, 142, "读取或 inout 借用了尚未初始化的位置；先完整写入所需分量");
}

void emit_residency_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 266, "输入资源在同一接口条件下同时要求CPU和GPU存储"); return; }
    if (status == 1) { emit_static(context, emit, 266, "实际资源来源不满足本次条件CPU／GPU位置要求"); return; }
    if (status == 2) { emit_static(context, emit, 266, "循环实际相等位置要求与资源存储位置不一致"); return; }
    emit_static(context, emit, 266, "循环真实回边没有在该路径归还入口相同的CPU／GPU存储位置");
}

void emit_bounds_effects_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 225, "range选择同类型数值标量或向量分量"); return; }
    if (status == 1) { emit_static(context, emit, 225, "range浮点端点不能是NaN"); return; }
    if (status == 2) { emit_static(context, emit, 225, "range闭区间下端点不能大于上端点"); return; }
    if (status == 3) { emit_static(context, emit, 263, "不能从原声明与词法来源取得间接调用签名"); return; }
    emit_static(context, emit, 263, "间接调用目标需要cfn原生C签名值");
}

extern "C" void format_ownership_diagnostic(
    u32 domain, u32 status, NameBytes name,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit) {
    if (domain == 0) { emit_owned_value_error(status, name, context, emit); return; }
    if (domain == 1) { emit_ownership_error(status, context, emit); return; }
    if (domain == 2) { emit_residency_error(status, context, emit); return; }
    emit_bounds_effects_error(status, context, emit);
}

extern "C" void format_residency_parameter_diagnostic(
    NameBytes function_name, u64 parameter_index, NameBytes path_text, u32 gpu,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "函数 ");
    write_bytes(out, function_name.bytes, function_name.length);
    write_text(out, " 的第 ");
    write_u64(out, parameter_index);
    write_text(out, " 个资源参数（资源路径 ");
    write_bytes(out, path_text.bytes, path_text.length);
    write_text(out, "）不满足实际生效条件下的");
    if (gpu != 0) { write_text(out, "GPU"); } else { write_text(out, "CPU"); }
    write_text(out, "存储要求");
    emit(context, 266, NameBytes(out.data, out.length));
    free_bytes(out.data);
}
