module bootstrap.check_surface_diagnostics;
import bootstrap.names;
import blink.windows.native_rows;

void emit_static<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8,N> text) on cpu
    requires nonzero(emit) {
    emit(context, code, NameBytes(address_of(text[0]), u64(N)));
}

void emit_prefix<const P:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code,
    read array<u8,P> prefix, NameBytes tail) on cpu
    requires nonzero(emit) {
    usize total = u64(P) + tail.length;
    address buffer = alloc_bytes(total);
    if (buffer == address()) { abort_memory(); }
    copy_bytes(buffer, address_of(prefix[0]), u64(P));
    if (tail.length != 0u64) {
        copy_bytes(unsafe_address(address_bits(buffer) + u64(P)), tail.bytes, tail.length);
    }
    emit(context, code, NameBytes(buffer, total));
    free_bytes(buffer);
}

void format_external_diagnostic(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 214, "原子位置只能转借给atomic参数"); return; }
    if (status == 1) { emit_static(context, emit, 264, "外部引用需要 CPU 普通值的实际存储"); return; }
    if (status == 2) { emit_static(context, emit, 264, "C ABI 借用需要按参数布局连续、顺序匹配且对齐的真实存储；符号位置需由 requires contiguous 指明这一前提"); return; }
    if (status == 3) { emit_static(context, emit, 265, "原生C函数地址只能在CPU位置调用"); return; }
    if (status == 4) { emit_static(context, emit, 263, "间接调用目标需要cfn原生C签名值"); return; }
    if (status == 5) { emit_static(context, emit, 137, "调用cfn需要已证明的非零目标；使用同签名空值比较或requires nonzero"); return; }
    if (status == 6) { emit_static(context, emit, 265, "C ABI调用只能在CPU位置执行"); return; }
    if (status == 7) { emit_static(context, emit, 263, "C ABI实参只接收普通值及实际位置"); return; }
    if (status == 8) { emit_static(context, emit, 264, "原生借用需要CPU普通值的实际位置"); return; }
    if (status == 9) { emit_static(context, emit, 264, "C ABI借用需要CPU普通值的实际位置"); return; }
    if (status == 10) { emit_static(context, emit, 153, "c_function需要一个明确的C ABI函数引用"); return; }
    if (status == 11) { emit_static(context, emit, 153, "c_function需要C ABI函数名及具体类型／const实参"); return; }
    if (status == 12) { emit_prefix(context, emit, 158, "未知函数 ", name); return; }
    if (status == 13) { emit_static(context, emit, 263, "c_function需要明确的extern C声明或定义，不自动改变普通B函数ABI"); return; }
    emit_static(context, emit, 265, "c_function在普通CPU应用或模块中取得C函数符号地址");
}

void format_return_diagnostic(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 224, "拥有结果不能按普通值复制；使用绑定、match、try或拥有参数交接"); return; }
    if (status == 1) { emit_static(context, emit, 224, "拥有的 dataset 需要资源声明或资源返回位置，不能当作普通值"); return; }
    if (status == 2) { emit_static(context, emit, 130, "return 只能结束当前普通函数，不能退出 parallel 实例"); return; }
    if (status == 3) { emit_static(context, emit, 228, "void 函数不能返回普通值"); return; }
    if (status == 4) { emit_static(context, emit, 228, "有返回值函数不能使用 return;"); return; }
    if (status == 5) { emit_static(context, emit, 228, "never 函数不能正常返回"); return; }
    if (status == 6) { emit_static(context, emit, 228, "返回需要值或拥有资源"); return; }
    if (status == 7) { emit_static(context, emit, 224, "返回需要实际拥有的dataset"); return; }
    if (status == 8) { emit_static(context, emit, 229, "返回前没有初始化本次dataset借用的输出分量"); return; }
    if (status == 9) { emit_prefix(context, emit, 229, "返回前没有完整初始化独占 dataset 参数 ", name); return; }
    if (status == 10) { emit_static(context, emit, 224, "拥有结果由普通CPU函数返回；并行元素与通用拥有聚合尚未实现"); return; }
    if (status == 11) { emit_static(context, emit, 208, "cooperative 提前返回的整块收敛语义尚未实现；协作函数保持末尾返回"); return; }
    if (status == 12) { emit_static(context, emit, 133, "never 函数存在可以正常结束的路径"); return; }
    if (status == 13) { emit_static(context, emit, 132, "函数存在未返回普通值的继续路径"); return; }
    if (status == 14) { emit_static(context, emit, 133, "函数存在未返回普通值的继续路径"); return; }
    emit_static(context, emit, 228, "选择式需要值");
}

void format_input_diagnostic(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 224, "拥有结果属于CPU资源组织，不能成为program的普通存储或uniform"); return; }
    if (status == 1) { emit_static(context, emit, 185, "含view的整域根需要read／inout dataset；write／atomic或uniform不能构造引用图"); return; }
    if (status == 2) { emit_static(context, emit, 182, "acceleration 必须是 GPU program 的 read 资源"); return; }
    if (status == 3) { emit_static(context, emit, 101, "dataset 必须声明 read、write、inout 或 atomic"); return; }
    if (status == 4) { emit_static(context, emit, 102, "标量参数按值传递；访问权限只用于 dataset"); return; }
    if (status == 5) { emit_static(context, emit, 239, "纹理资源数组长度必须为正"); return; }
    if (status == 6) { emit_static(context, emit, 239, "纹理需要 read 权限，GPU 的 write 纹理需要明确格式的单张 texture2d"); return; }
    if (status == 7) { emit_static(context, emit, 239, "纹理借用必须使用实际资源的访问权限"); return; }
    if (status == 8) { emit_static(context, emit, 239, "纹理维度、格式或资源数组形状与借用参数不一致"); return; }
    if (status == 9) { emit_static(context, emit, 239, "纹理下标需要资源数组"); return; }
    if (status == 10) { emit_static(context, emit, 137, "纹理下标有效性无法静态证明；使用数组 length 或有界条件"); return; }
    if (status == 11) { emit_static(context, emit, 239, "unsafe_read(纹理数组, u32 下标) 需要两个参数"); return; }
    if (status == 12) { emit_static(context, emit, 239, "需要已有的 texture2d／texture3d 资源名称"); return; }
    if (status == 13) { emit_static(context, emit, 239, "texture_store 只能在 GPU program 的 parallel 内使用"); return; }
    if (status == 14) { emit_static(context, emit, 239, "texture_sample(texture, float2／float3 坐标, f32 lod) 需要三个参数"); return; }
    if (status == 15) { emit_static(context, emit, 239, "texture_store(write texture2d, float4) 需要两个参数"); return; }
    if (status == 16) { emit_static(context, emit, 239, "texture_store 需要 write texture2d"); return; }
    if (status == 17) { emit_static(context, emit, 239, "采样需要单张纹理；用下标选择资源数组元素"); return; }
    emit_static(context, emit, 239, "texture_sample 需要 read 纹理");
}

void format_owned_call_diagnostic(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 141, "dataset字段不存在"); return; }
    if (status == 1) { emit_static(context, emit, 141, "dataset只公开只读length"); return; }
    if (status == 2) { emit_static(context, emit, 269, "变体载荷通过match使用"); return; }
    if (status == 3) { emit_static(context, emit, 239, "纹理资源数组只公开只读 length"); return; }
    if (status == 4) { emit_static(context, emit, 141, "tile 只公开只读 length 与 lane"); return; }
    if (status == 5) { emit_static(context, emit, 185, "view 只公开只读 length，不公开设备地址分量"); return; }
    if (status == 6) { emit_static(context, emit, 141, "拥有值字段不存在"); return; }
    if (status == 7) { emit_static(context, emit, 224, "拥有包装的资源载荷须用into_inner移出，不能部分移动其字段"); return; }
    if (status == 8) { emit_static(context, emit, 228, "字段访问需要值"); return; }
    if (status == 9) { emit_static(context, emit, 224, "拥有数组元素需要实际拥有数组值"); return; }
    if (status == 10) { emit_static(context, emit, 227, "用户拥有值已经移动或尚未初始化，不能访问其载荷"); return; }
    if (status == 11) { emit_static(context, emit, 224, "释放函数使用静态函数名称，其类型从载荷推导"); return; }
    if (status == 12) { emit_static(context, emit, 157, "own(value,F)需要实际载荷和静态释放函数"); return; }
    if (status == 13) { emit_static(context, emit, 224, "用户拥有值由普通CPU应用组织"); return; }
    if (status == 14) { emit_static(context, emit, 157, "into_inner需要一个实际拥有包装"); return; }
    if (status == 15) { emit_static(context, emit, 224, "into_inner需要实际用户拥有包装"); return; }
    if (status == 16) { emit_static(context, emit, 224, "into_inner只解除用户拥有包装"); return; }
    if (status == 17) { emit_static(context, emit, 183, "acceleration 借用需要已有资源名称"); return; }
    if (status == 18) { emit_static(context, emit, 224, "dataset 值参数需要拥有的数据集"); return; }
    if (status == 19) { emit_static(context, emit, 228, "函数实参需要值或拥有资源"); return; }
    if (status == 20) { emit_static(context, emit, 162, "函数参数数量不匹配"); return; }
    if (status == 21) { emit_static(context, emit, 224, "拥有聚合通过普通CPU函数按值交接或read／write／inout借用；其他访问与执行目标尚未实现"); return; }
    if (status == 22) { emit_static(context, emit, 207, "tile 借用只能包含普通值，不能包含资源 view"); return; }
    if (status == 23) { emit_static(context, emit, 223, "原子借用参数不能包含资源 view"); return; }
    emit_static(context, emit, 227, "同一次调用的独占借用不能重叠，也不能与同一存储的只读或原子借用重叠");
}

extern "C" void format_surface_diagnostic(
    u32 domain, u32 status, NameBytes name, address context,
    cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (domain == 7) { format_external_diagnostic(status, name, context, emit); return; }
    if (domain == 8) { format_return_diagnostic(status, name, context, emit); return; }
    if (domain == 9) { format_input_diagnostic(status, context, emit); return; }
    format_owned_call_diagnostic(status, context, emit);
}
