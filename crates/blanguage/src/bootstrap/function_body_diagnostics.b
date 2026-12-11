module bootstrap.function_body_diagnostics;
import bootstrap.names;
import bootstrap.stage_diagnostics;
import bootstrap.check_surface_diagnostics;
import bootstrap.flow_view_diagnostics;
import bootstrap.ownership_diagnostics;
import blink.windows.native_rows;

void emit_static<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8,N> text) on cpu
    requires nonzero(emit) {
    emit(context, code, NameBytes(address_of(text[0]), u64(N)));
}

void emit_wrapped<const P:u32, const S:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code,
    read array<u8,P> prefix, NameBytes middle, read array<u8,S> suffix) on cpu
    requires nonzero(emit) {
    usize total = u64(P) + middle.length + u64(S);
    address buffer = alloc_bytes(total);
    if (buffer == address()) { abort_memory(); }
    copy_bytes(buffer, address_of(prefix[0]), u64(P));
    if (middle.length != 0u64) {
        copy_bytes(unsafe_address(address_bits(buffer) + u64(P)), middle.bytes, middle.length);
    }
    copy_bytes(unsafe_address(address_bits(buffer) + u64(P) + middle.length), address_of(suffix[0]), u64(S));
    emit(context, code, NameBytes(buffer, total));
    free_bytes(buffer);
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

void emit_suffix<const S:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code,
    NameBytes head, read array<u8,S> suffix) on cpu
    requires nonzero(emit) {
    usize total = head.length + u64(S);
    address buffer = alloc_bytes(total);
    if (buffer == address()) { abort_memory(); }
    if (head.length != 0u64) {
        copy_bytes(buffer, head.bytes, head.length);
    }
    copy_bytes(unsafe_address(address_bits(buffer) + head.length), address_of(suffix[0]), u64(S));
    emit(context, code, NameBytes(buffer, total));
    free_bytes(buffer);
}

void format_body_place(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 224, "任务完成布局过大"); return; }
    if (status == 1) { emit_static(context, emit, 221, "append 的共享输出／计数不能在同一阶段作为普通共享输入读取"); return; }
    if (status == 2) { emit_wrapped(context, emit, 166, "同一 parallel 阶段不能共享读取并写入 ", name, " 的其他元素中的重叠位置"); return; }
    if (status == 3) { emit_static(context, emit, 163, "phase 需要整域同步位置，不能位于元素实例中"); return; }
    if (status == 4) { emit_static(context, emit, 228, "此处需要普通值，void 调用没有返回值"); return; }
    if (status == 5) { emit_static(context, emit, 138, "表达式不是可赋值位置"); return; }
    if (status == 6) { emit_static(context, emit, 224, "拥有资源需要移动、字段借用或match交接，不能按普通值复制"); return; }
    if (status == 7) { emit_static(context, emit, 214, "原子借用只能通过显式原子操作读取"); return; }
    if (status == 8) { emit_static(context, emit, 214, "atomic tile 元素只能通过显式原子操作读取"); return; }
    if (status == 9) { emit_static(context, emit, 214, "atomic 数据集元素只能通过显式原子操作读取"); return; }
    if (status == 10) { emit_static(context, emit, 214, "atomic 数组元素只能通过显式原子操作读取"); return; }
    if (status == 11) { emit_static(context, emit, 185, "持久dataset的view载荷不可写或独占借出；数值字段按原权限修改"); return; }
    if (status == 12) { emit_static(context, emit, 214, "原子借用只能通过显式原子操作修改"); return; }
    if (status == 13) { emit_static(context, emit, 214, "atomic tile 元素只能通过显式原子操作修改"); return; }
    if (status == 14) { emit_static(context, emit, 214, "atomic 数据集元素只能通过显式原子操作修改"); return; }
    if (status == 15) { emit_static(context, emit, 214, "atomic 数组元素只能通过显式原子操作修改"); return; }
    if (status == 16) { emit_static(context, emit, 144, "按值参数或不可变局部值不可写"); return; }
    if (status == 17) { emit_static(context, emit, 185, "view 的元素不可写"); return; }
    if (status == 18) { emit_static(context, emit, 202, "tile 值不可写；只修改当前独占的全局元素"); return; }
    if (status == 19) { emit_wrapped(context, emit, 144, "没有 ", name, " 当前元素的独占修改权"); return; }
    if (status == 20) { emit_static(context, emit, 143, "赋值位置包含重复分量"); return; }
    if (status == 21) { emit_static(context, emit, 236, "静态函数引用只能作为集合算法参数或 bind 的首参数，不能作为普通值"); return; }
    if (status == 22) { emit_static(context, emit, 208, "cooperate 调用只能作为协作根块的局部声明"); return; }
    if (status == 23) { emit_static(context, emit, 265, "unsafe_function只解释本进程CPU函数地址"); return; }
    if (status == 24) { emit_static(context, emit, 153, "unsafe_function<cfn<...>>需要明确签名和一个address实参"); return; }
    if (status == 25) { emit_static(context, emit, 263, "unsafe_function需要cfn原生C签名"); return; }
    if (status == 26) { emit_static(context, emit, 269, "Ok／Err 需要 result<T,E> 上下文或两个显式类型实参"); return; }
    if (status == 27) { emit_static(context, emit, 205, "tile 集合运算只能作为 parallel 根块的局部变量声明"); return; }
    if (status == 28) { emit_static(context, emit, 203, "tile_publish 只能作为 parallel 根块的 let 发布声明"); return; }
    if (status == 29) { emit_static(context, emit, 198, "tile_input 只能作为 parallel 开头的 let 输入声明，不能创建普通值或在控制流中构造"); return; }
    if (status == 30) { emit_static(context, emit, 155, "index() 只能在当前 program 的 parallel 域中使用"); return; }
    if (status == 31) { emit_suffix(context, emit, 156, name, " 的作用域／能力语义尚未实现，当前编译器明确拒绝"); return; }
    if (status == 32) { emit_static(context, emit, 218, "atomic_store 是语句，没有可绑定的返回值"); return; }
    if (status == 33) { emit_static(context, emit, 218, "tile_barrier 是语句，没有可绑定的返回值"); return; }
    if (status == 34) { emit_prefix(context, emit, 158, "未知或未导出的函数或能力 ", name); return; }
    if (status == 35) { emit_static(context, emit, 265, "function_address只取得本进程CPU函数地址"); return; }
    if (status == 36) { emit_static(context, emit, 265, "CPU本地地址只能在on cpu位置解释或取得位模式"); return; }
    if (status == 37) { emit_static(context, emit, 153, "function_address需要一个cfn实参"); return; }
    if (status == 38) { emit_static(context, emit, 153, "unsafe_handle需要一个usize实参"); return; }
    if (status == 39) { emit_suffix(context, emit, 153, name, "需要一个实参"); return; }
    if (status == 40) { emit_static(context, emit, 153, "clamp 需要三个参数"); return; }
    if (status == 41) { emit_static(context, emit, 263, "function_address需要cfn原生C签名值"); return; }
    if (status == 42) { emit_static(context, emit, 185, "view 元数据不可修改或按分量访问"); return; }
    if (status == 43) { emit_static(context, emit, 137, "索引有效性无法静态证明；使用有界游标、同域 index()、有效长度条件或形状约束"); return; }
    if (status == 44) { emit_static(context, emit, 221, "append 的共享输出／计数不能在同一阶段借为普通独占元素"); return; }
    if (status == 45) { emit_suffix(context, emit, 134, name, " 不是可赋值的元素或局部变量"); return; }
    if (status == 46) { emit_static(context, emit, 183, "光线查询需要 acceleration、origin、minimum、direction、maximum，以及可选的 bool 或 cull_none／cull_back／cull_front"); return; }
    if (status == 47) { emit_static(context, emit, 183, "光线查询需要命名 acceleration 资源"); return; }
    if (status == 48) { emit_static(context, emit, 183, "光线查询需要 read acceleration 资源"); return; }
    if (status == 49) { emit_static(context, emit, 181, "unsafe_read 需要 read 数据集与 u32 索引；调用者负责外部索引有效性"); return; }
    if (status == 50) { emit_static(context, emit, 181, "unsafe_read 需要 read 或本阶段共享只读的 inout 数据集"); return; }
    if (status == 51) { emit_static(context, emit, 181, "unsafe_read 需要 read dataset 或不可变 view"); return; }
    if (status == 52) { emit_static(context, emit, 168, "ordinal 需要一个有界游标"); return; }
    if (status == 53) { emit_static(context, emit, 168, "ordinal 需要命名游标"); return; }
    if (status == 54) { emit_static(context, emit, 168, "ordinal 只能用于元素游标"); return; }
    if (status == 55) { emit_prefix(context, emit, 145, "未知值 ", name); return; }
    if (status == 56) { emit_static(context, emit, 137, "固定值下标有效性无法静态证明；使用常量下标、有界循环或实际长度条件"); return; }
    emit_static(context, emit, 137, "固定值下标有效性无法静态证明");
}

void format_body_invocation(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_suffix(context, emit, 153, name, "<T>()需要一个明确类型且不接收值实参"); return; }
    if (status == 1) { emit_prefix(context, emit, 158, "未知或未导出的泛型函数 ", name); return; }
    if (status == 2) { emit_static(context, emit, 269, "Ok／Err 需要已声明的 result<T,E> 上下文，或显式给出两个类型实参"); return; }
    if (status == 3) { emit_static(context, emit, 224, "任务只能从start_task取得"); return; }
    if (status == 4) { emit_wrapped(context, emit, 158, "函数名称 ", name, " 有多个可见声明，须使用模块限定名"); return; }
    if (status == 5) { emit_static(context, emit, 266, "target 调用由 CPU 主流程发起，元素实例与协作成员不能选择发起位置"); return; }
    if (status == 6) { emit_static(context, emit, 266, "target 包围一次实际函数调用，例如 target(gpu, step(data))"); return; }
    if (status == 7) { emit_prefix(context, emit, 158, "未知或未导出的函数 ", name); return; }
    if (status == 8) { emit_static(context, emit, 266, "当前 GPU target 消费整域函数；普通值调用的跨目标返回通道尚未实现"); return; }
    if (status == 9) { emit_static(context, emit, 161, "已编译普通CPU模块调用需要CPU执行目标"); return; }
    if (status == 10) { emit_static(context, emit, 159, "整域执行需要发起位置，不能由元素实例或协作成员发起"); return; }
    if (status == 11) { emit_static(context, emit, 208, "cooperative 函数需要显式 cooperate 根块调用"); return; }
    if (status == 12) { emit_static(context, emit, 234, "const 通过名称读取，不能作为函数调用"); return; }
    if (status == 13) { emit_static(context, emit, 208, "cooperate 需要 parallel 或 cooperative 函数的根块声明，不能位于分支／循环或普通值函数中"); return; }
    if (status == 14) { emit_prefix(context, emit, 158, "未知协作函数 ", name); return; }
    if (status == 15) { emit_static(context, emit, 208, "cooperate 只能调用声明为 cooperative 的函数"); return; }
    if (status == 16) { emit_static(context, emit, 162, "cooperate 参数数量不匹配"); return; }
    if (status == 17) { emit_static(context, emit, 161, "函数设备能力与当前程序不相容"); return; }
    if (status == 18) { emit_static(context, emit, 160, "当前设备函数不允许递归调用"); return; }
    if (status == 19) { emit_static(context, emit, 183, "read acceleration 参数需要加速结构资源"); return; }
    if (status == 20) { emit_static(context, emit, 239, "只读纹理参数需要相同维度的纹理资源"); return; }
    if (status == 21) { emit_static(context, emit, 224, "并行实例的dataset借用需要对应的实际来源权限"); return; }
    if (status == 22) { emit_static(context, emit, 167, "调用方没有声明函数需要的数据形状"); return; }
    if (status == 23) { emit_static(context, emit, 214, "tile 实参与参数必须具有相同的只读／atomic 访问权限"); return; }
    if (status == 24) { emit_static(context, emit, 207, "函数参数需要匹配的值、数据集、独占／原子位置或 tile 借用"); return; }
    if (status == 25) { emit_static(context, emit, 239, "纹理资源与只读纹理参数的维度／形状／格式不匹配"); return; }
    if (status == 26) { emit_static(context, emit, 182, "加速资源的类型或访问权限不匹配"); return; }
    if (status == 27) { emit_static(context, emit, 115, "数据集类型不匹配"); return; }
    if (status == 28) { emit_static(context, emit, 167, "调用方没有声明子程序需要的数据形状"); return; }
    if (status == 29) { emit_static(context, emit, 116, "子程序请求了调用方没有的数据访问权限"); return; }
    if (status == 30) { emit_static(context, emit, 117, "标量参数类型不匹配"); return; }
    if (status == 31) { emit_static(context, emit, 118, "同一数据集通过多个参数别名进入可写子程序"); return; }
    if (status == 32) { emit_static(context, emit, 110, "program 顶层只能调用计算程序或声明 parallel 阶段"); return; }
    if (status == 33) { emit_static(context, emit, 111, "计算程序参数数量不匹配"); return; }
    if (status == 34) { emit_static(context, emit, 112, "程序与子程序的设备目标不兼容"); return; }
    if (status == 35) { emit_prefix(context, emit, 270, "缺少已编译整域入口合同 ", name); return; }
    if (status == 36) { emit_wrapped(context, emit, 270, "入口 ", name, " 不是整域合同"); return; }
    if (status == 37) { emit_static(context, emit, 226, "整域调用前未证明same_length数据集长度关系"); return; }
    emit_static(context, emit, 192, "前缀域约束需要独立形状 1 资源中的 u32 计数字段");
}

void format_body_constant(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 114, "阶段派生参数必须可完全编译期求值；运行期或逐元素表达式放在 parallel 中"); return; }
    if (status == 1) { emit_static(context, emit, 268, "变体编号必须是可完全编译期求值的底层整数"); return; }
    if (status == 2) { emit_prefix(context, emit, 160, "编译期表达式与类型递归依赖 ", name); return; }
    if (status == 3) { emit_static(context, emit, 234, "const 需要普通值类型，不能持有资源或 void"); return; }
    if (status == 4) { emit_static(context, emit, 224, "拥有结果由普通CPU函数返回；并行元素与通用拥有聚合尚未实现"); return; }
    if (status == 5) { emit_static(context, emit, 228, "返回需要值或拥有资源"); return; }
    if (status == 6) { emit_static(context, emit, 234, "const 初始化尚不能完全在编译期求值；不允许资源、运行期运算或控制流"); return; }
    if (status == 7) { emit_prefix(context, emit, 160, "编译期值与类型递归依赖 ", name); return; }
    if (status == 8) { emit_static(context, emit, 136, "此类型不能按固定值下标读取"); return; }
    if (status == 9) { emit_prefix(context, emit, 15, "未知或不明确的编译期 const ", name); return; }
    if (status == 10) { emit_static(context, emit, 15, "形状或 const 实参必须为 u32 标量"); return; }
    if (status == 11) { emit_static(context, emit, 234, "形状或const实参必须完全在编译期求值，不能包含运行期运算或副作用"); return; }
    if (status == 12) { emit_static(context, emit, 224, "拥有资源的记录由普通CPU应用函数组织"); return; }
    if (status == 13) { emit_static(context, emit, 269, "Ok／Err需要两个明确类型实参"); return; }
    if (status == 14) { emit_static(context, emit, 269, "Ok／Err需要已声明的result上下文或两个明确类型实参"); return; }
    if (status == 15) { emit_wrapped(context, emit, 158, "函数名称", name, "有多个可见声明，须使用模块限定名"); return; }
    if (status == 16) { emit_static(context, emit, 111, "函数实参数量与声明不匹配"); return; }
    if (status == 17) { emit_prefix(context, emit, 158, "未知或未导出的泛型函数", name); return; }
    if (status == 18) { emit_static(context, emit, 153, "c_function需要一个明确的C ABI函数引用"); return; }
    if (status == 19) { emit_static(context, emit, 153, "c_function需要C ABI函数名及具体类型／const实参"); return; }
    emit_static(context, emit, 168, "ordinal只能用于元素游标");
}

extern "C" void format_body_diagnostic(
    u32 domain, u32 status, NameBytes name, NameBytes extra, address context,
    cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (domain == 0) { format_body_place(status, name, context, emit); return; }
    if (domain == 1) { format_body_invocation(status, name, context, emit); return; }
    if (domain == 2) { format_body_constant(status, name, context, emit); return; }
    if (domain < 7) { format_stage_diagnostic(domain, status, name, extra, context, emit); return; }
    if (domain < 11) { format_surface_diagnostic(domain, status, name, context, emit); return; }
    if (domain < 14) { format_flow_view_diagnostic(domain, status, name, extra, context, emit); return; }
    format_ownership_diagnostic(domain - 14, status, name, context, emit);
}
