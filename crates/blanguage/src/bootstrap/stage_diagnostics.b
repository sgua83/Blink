module bootstrap.stage_diagnostics;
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

void emit_pair<const P:u32, const M:u32, const S:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code,
    read array<u8,P> prefix, NameBytes first, read array<u8,M> middle, NameBytes second, read array<u8,S> suffix) on cpu
    requires nonzero(emit) {
    usize total = u64(P) + first.length + u64(M) + second.length + u64(S);
    address buffer = alloc_bytes(total);
    if (buffer == address()) { abort_memory(); }
    u64 at = 0u64;
    if (P != 0) { copy_bytes(buffer, address_of(prefix[0]), u64(P)); at += u64(P); }
    if (first.length != 0u64) { copy_bytes(unsafe_address(address_bits(buffer) + at), first.bytes, first.length); at += first.length; }
    copy_bytes(unsafe_address(address_bits(buffer) + at), address_of(middle[0]), u64(M)); at += u64(M);
    if (second.length != 0u64) { copy_bytes(unsafe_address(address_bits(buffer) + at), second.bytes, second.length); at += second.length; }
    if (S != 0) { copy_bytes(unsafe_address(address_bits(buffer) + at), address_of(suffix[0]), u64(S)); }
    emit(context, code, NameBytes(buffer, total));
    free_bytes(buffer);
}

void emit_between<const M:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code,
    NameBytes first, read array<u8,M> middle, NameBytes second) on cpu
    requires nonzero(emit) {
    usize total = first.length + u64(M) + second.length;
    address buffer = alloc_bytes(total);
    if (buffer == address()) { abort_memory(); }
    u64 at = 0u64;
    if (first.length != 0u64) { copy_bytes(buffer, first.bytes, first.length); at += first.length; }
    copy_bytes(unsafe_address(address_bits(buffer) + at), address_of(middle[0]), u64(M)); at += u64(M);
    if (second.length != 0u64) { copy_bytes(unsafe_address(address_bits(buffer) + at), second.bytes, second.length); }
    emit(context, code, NameBytes(buffer, total));
    free_bytes(buffer);
}

void emit_prefixed_pair<const P:u32, const M:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code,
    read array<u8,P> prefix, NameBytes first, read array<u8,M> middle, NameBytes second) on cpu
    requires nonzero(emit) {
    usize total = u64(P) + first.length + u64(M) + second.length;
    address buffer = alloc_bytes(total);
    if (buffer == address()) { abort_memory(); }
    u64 at = 0u64;
    copy_bytes(buffer, address_of(prefix[0]), u64(P)); at += u64(P);
    if (first.length != 0u64) { copy_bytes(unsafe_address(address_bits(buffer) + at), first.bytes, first.length); at += first.length; }
    copy_bytes(unsafe_address(address_bits(buffer) + at), address_of(middle[0]), u64(M)); at += u64(M);
    if (second.length != 0u64) { copy_bytes(unsafe_address(address_bits(buffer) + at), second.bytes, second.length); }
    emit(context, code, NameBytes(buffer, total));
    free_bytes(buffer);
}

void format_tile_diagnostic(u32 status, NameBytes name, NameBytes extra, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 206, "需要输入／发布的 tile 或其字段借用"); return; }
    if (status == 1) { emit_static(context, emit, 198, "使用 let name = tile_input(dataset 或字段, 正整数宽度)"); return; }
    if (status == 2) { emit_static(context, emit, 125, "tile 输入名称不能覆盖现有绑定"); return; }
    if (status == 3) { emit_static(context, emit, 200, "tile 输入需要普通可读值，不能捕获 write／atomic 数据或资源 view"); return; }
    if (status == 4) { emit_static(context, emit, 200, "tile 源容量不能小于阶段域容量"); return; }
    if (status == 5) { emit_static(context, emit, 203, "使用协作根块的 let name = tile_publish／tile_atomic(值[, 正整数宽度])"); return; }
    if (status == 6) { emit_static(context, emit, 209, "cooperative 函数继承借用块范围，发布不能指定固定宽度"); return; }
    if (status == 7) { emit_static(context, emit, 209, "省略发布宽度需要既有 tile 范围"); return; }
    if (status == 8) { emit_static(context, emit, 204, "tile 发布需要普通值，不能发布资源 view 或能力句柄"); return; }
    if (status == 9) { emit_static(context, emit, 199, "tile 宽度需要编译期正 u32 值"); return; }
    if (status == 10) { emit_static(context, emit, 199, "一个阶段的 tile 必须使用相同的非零 u32 宽度"); return; }
    if (status == 11) { emit_static(context, emit, 205, "tile 集合运算需要协作根块的 let／值类型声明及一个 tile 参数"); return; }
    if (status == 12) { emit_static(context, emit, 214, "atomic tile 需要先显式原子读取并发布不可变值，再参与集合运算"); return; }
    if (status == 13) { emit_static(context, emit, 206, "tile 集合运算需要数值标量／向量或其字段，按位操作只接受整数；不接受 bool、记录或资源"); return; }
    if (status == 14) { emit_static(context, emit, 219, "tile_barrier() 需要既有 tile 范围，只能位于 parallel／cooperative 根块"); return; }
    if (status == 15) { emit_static(context, emit, 207, "program 的 tile 必须具有实际来源与具体逻辑块宽度"); return; }
    if (status == 16) { emit_static(context, emit, 201, "tile 索引需要本块有界游标、lane、有效长度条件或在所有尾块内有效的常量"); return; }
    if (status == 17) { emit_between(context, emit, 141, name, " 没有字段 ", extra); return; }
    if (status == 18) { emit_static(context, emit, 269, "结果载荷通过 match 或 try 使用，不公开原始判别字／载荷字段"); return; }
    if (status == 19) { emit_static(context, emit, 185, "view 只公开只读 length，不公开设备地址分量"); return; }
    if (status == 23) { emit_prefix(context, emit, 139, "未知字段 ", extra); return; }
    if (status == 24) { emit_static(context, emit, 140, "向量分量越界"); return; }
    if (status == 25) { emit_static(context, emit, 266, "算法对象接口以借用数据与普通统一值交付结果；普通函数的独立调用／资源 ABI 产物尚未实现"); return; }
    if (status == 26) { emit_pair(context, emit, 103, "程序参数占 ", name, " 字节，超过本次编译配置的 ", extra, " 字节参数上限；此处未查询实际设备能力"); return; }
    if (status == 27) { emit_static(context, emit, 270, "跨对象域使用原生模块或应用入口编译；单个内核映像不包含其他模块的实现"); return; }
    if (status == 28) { emit_static(context, emit, 105, "计算程序递归调用没有静态阶段边界"); return; }
    emit_static(context, emit, 270, "已编译整域入口没有可展开的实现体；CPU应用或CPU包装函数沿原生入口调用，域内部的已编译域组合尚未实现");
}

void format_numeric_diagnostic(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 169, "归约需要源数值字段和输出字段"); return; }
    if (status == 1) { emit_static(context, emit, 169, "扫描需要源字段和输出字段；分段扫描还需要源记录的 bool 段起点字段"); return; }
    if (status == 2) { emit_static(context, emit, 169, "分段归约需要源数值、同源 bool 段头、目标数值和 u32 计数字段"); return; }
    if (status == 3) { emit_static(context, emit, 175, "归约需要相同类型的数值标量／向量字段；按位归约只接受整数"); return; }
    if (status == 4) { emit_static(context, emit, 175, "扫描需要同类型数值标量／向量字段；按位算子只接受整数"); return; }
    if (status == 5) { emit_static(context, emit, 175, "分段归约需要同类型数值标量／向量；按位算子只接受整数"); return; }
    if (status == 6) { emit_static(context, emit, 170, "分段起点必须来自同一可读输入记录，和源值共享元素域"); return; }
    if (status == 7) { emit_static(context, emit, 170, "归约需要可读输入和可写输出，实际字段不能重叠或改写输入域计数"); return; }
    if (status == 8) { emit_static(context, emit, 170, "扫描需要可读输入和可写输出，目标不能覆盖源值、段头或输入域计数"); return; }
    if (status == 9) { emit_static(context, emit, 170, "分段归约需要同域可读数值与段头、非重叠可写目标及独立输出计数"); return; }
    if (status == 10) { emit_static(context, emit, 171, "归约输出形状必须为 1"); return; }
    if (status == 11) { emit_static(context, emit, 171, "分段归约计数必须为形状 1 的 u32 计数字段"); return; }
    if (status == 12) { emit_static(context, emit, 186, "扫描输出形状必须满足输入域容量"); return; }
    emit_static(context, emit, 188, "分段归约目标容量必须容纳最坏情况下的全部输入段");
}

void format_record_diagnostic(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 169, "compact 需要输入、bool 谓词字段、输出和 u32 单值计数字段"); return; }
    if (status == 1) { emit_static(context, emit, 169, "stable_sort_by_key 需要按优先级排列的数值源键字段和输出 dataset"); return; }
    if (status == 2) { emit_static(context, emit, 169, "descending 需要一个排序键字段"); return; }
    if (status == 3) { emit_static(context, emit, 185, "compact不能复制持久view载荷；原引用图须保持"); return; }
    if (status == 4) { emit_static(context, emit, 185, "排序不能复制持久view载荷；原引用图须保持"); return; }
    if (status == 5) { emit_static(context, emit, 170, "compact 需要不可变输入／谓词，输出与计数不得与读资源或彼此别名"); return; }
    if (status == 6) { emit_static(context, emit, 170, "排序键必须来自同一 read 输入和同一有效域"); return; }
    if (status == 7) { emit_static(context, emit, 175, "排序键需要数值字段；bool、记录、数组和资源不能作为键"); return; }
    if (status == 8) { emit_static(context, emit, 170, "排序需要独立 read 输入和可写输出，输出不得改写输入域计数"); return; }
    if (status == 9) { emit_static(context, emit, 189, "compact 输入／输出的记录类型必须相同"); return; }
    if (status == 10) { emit_static(context, emit, 189, "排序输入／输出的完整记录类型必须相同"); return; }
    if (status == 11) { emit_static(context, emit, 171, "compact 计数输出必须为形状 1 的 u32 计数字段"); return; }
    if (status == 12) { emit_static(context, emit, 187, "compact 的输入与谓词形状必须相同"); return; }
    if (status == 13) { emit_static(context, emit, 188, "compact 输出容量必须容纳全部输入"); return; }
    emit_static(context, emit, 188, "排序输出容量必须容纳完整输入域");
}

void format_collective_diagnostic(u32 status, NameBytes name, NameBytes extra, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 169, "自定义集合需要源字段、目标字段、单位元和合并函数；分段形式在源值后提供同源 bool 段头，分段归约在目标后提供输出计数，映射形式在单位元前提供投影函数"); return; }
    if (status == 1) { emit_static(context, emit, 170, "分段起点必须来自同一可读输入记录，和源值共享元素域"); return; }
    if (status == 2) { emit_static(context, emit, 175, "无投影的集合需要相同普通值类型，聚合值不能持有资源引用"); return; }
    if (status == 3) { emit_static(context, emit, 170, "集合需要可读输入和可写输出，目标不能覆盖源值、段头或输入域计数"); return; }
    if (status == 4) { emit_static(context, emit, 170, "分段归约需要独立的可写目标与输出计数，不能改写输入域计数"); return; }
    if (status == 5) { emit_static(context, emit, 171, "分段归约计数必须为形状 1 的 u32 计数字段"); return; }
    if (status == 6) { emit_static(context, emit, 188, "扫描／分段归约输出容量必须容纳全部源元素"); return; }
    if (status == 7) { emit_static(context, emit, 171, "归约输出形状必须为 1"); return; }
    if (status == 8) { emit_static(context, emit, 263, "extern C 需要 on cpu 普通C签名，只接收普通值及 read／write／inout／atomic 位置；from导入是无正文的固定符号，B定义可实例化，输入可声明 requires nonzero，输出可声明 ensures initialized，不透明内存效果可声明 ensures memory"); return; }
    if (status == 9) { emit_static(context, emit, 224, "拥有的 dataset 返回属于普通 CPU 应用函数，借用与并行实例不转移资源所有权"); return; }
    if (status == 10) { emit_static(context, emit, 207, "cooperative 接口需要至少一个 tile<T> 借用来声明块范围"); return; }
    if (status == 11) { emit_static(context, emit, 224, "拥有聚合参数只支持普通CPU函数"); return; }
    if (status == 12) { emit_static(context, emit, 182, "acceleration 必须是 GPU 函数的 read 资源"); return; }
    if (status == 13) { emit_static(context, emit, 120, "普通函数dataset参数支持read／write／inout／atomic；仅CPU应用函数可按值取得所有权"); return; }
    if (status == 14) { emit_static(context, emit, 239, "texture2d／texture3d 必须是 read 借用参数"); return; }
    if (status == 15) { emit_static(context, emit, 207, "tile<T> 只能是 cooperative 的只读或 atomic 借用参数"); return; }
    if (status == 16) { emit_prefixed_pair(context, emit, 123, "非法 ", name, " 常量 ", extra); return; }
    if (status == 17) { emit_prefixed_pair(context, emit, 121, "非法 ", name, " 常量 ", extra); return; }
    if (status == 18) { emit_wrapped(context, emit, 122, "浮点常量超出有限 ", name, " 范围"); return; }
    if (status == 19) { emit_static(context, emit, 180, "负整数字面量超出其有符号类型范围"); return; }
    if (status == 20) { emit_static(context, emit, 190, "集合输入／输出需要命名 dataset"); return; }
    if (status == 21) { emit_static(context, emit, 212, "bind 需要静态值函数引用"); return; }
    if (status == 22) { emit_static(context, emit, 212, "集合需要静态函数引用，或 bind(静态函数引用, 统一值…)"); return; }
    if (status == 23) { emit_static(context, emit, 158, "未知或未导出的集合值函数"); return; }
    if (status == 24) { emit_static(context, emit, 212, "集合需要 compute 值函数：投影接收一个源值，单位元无元素参数，合并器接收两个结果值；bind 参数追加在元素参数之后"); return; }
    if (status == 25) { emit_static(context, emit, 213, "bind 只能捕获执行统一的普通值，不能捕获资源或读取数据集元素"); return; }
    if (status == 26) { emit_static(context, emit, 250, "where 稀疏域尚未定义 tile 邻接与发布语义"); return; }
    if (status == 27) { emit_static(context, emit, 119, "program 顶层表达阶段；局部控制流放在 parallel 内"); return; }
    if (status == 28) { emit_prefix(context, emit, 109, "未知计算程序 ", name); return; }
    if (status == 29) { emit_prefix(context, emit, 125, "重复局部变量或覆盖参数 ", name); return; }
    if (status == 30) { emit_prefix(context, emit, 125, "重复阶段 for 计数器或覆盖参数 ", name); return; }
    if (status == 31) { emit_static(context, emit, 251, "阶段 if 条件必须是编译期 bool；动态条件放在 parallel 或CPU主流程中"); return; }
    if (status == 32) { emit_static(context, emit, 251, "阶段 if 条件必须是编译期 bool"); return; }
    if (status == 33) { emit_static(context, emit, 251, "program 阶段 for 的范围必须是编译期 u32；动态循环放在 parallel 中"); return; }
    if (status == 34) { emit_suffix(context, emit, 106, name, " 不是数据集参数"); return; }
    if (status == 35) { emit_static(context, emit, 170, "where 谓词必须是只读 bool 字段，或当前 inout 独占域的 bool 字段"); return; }
    if (status == 36) { emit_static(context, emit, 187, "where 谓词容量不能小于原始域"); return; }
    if (status == 37) { emit_static(context, emit, 107, "迭代变量不能覆盖参数"); return; }
    if (status == 38) { emit_prefix(context, emit, 113, "未知参数或 const ", name); return; }
    if (status == 39) { emit_prefix(context, emit, 175, "集合运算字段需要 ", name); return; }
    if (status == 40) { emit_static(context, emit, 173, "未知集合运算数据集"); return; }
    if (status == 41) { emit_static(context, emit, 174, "未知集合运算字段"); return; }
    if (status == 42) { emit_static(context, emit, 172, "集合运算参数必须是 dataset.field"); return; }
    emit_static(context, emit, 172, "集合运算参数必须是命名数据集字段");
}

extern "C" void format_stage_diagnostic(
    u32 domain, u32 status, NameBytes name, NameBytes extra, address context,
    cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (domain == 3) { format_tile_diagnostic(status, name, extra, context, emit); return; }
    if (domain == 4) { format_numeric_diagnostic(status, context, emit); return; }
    if (domain == 5) { format_record_diagnostic(status, context, emit); return; }
    format_collective_diagnostic(status, name, extra, context, emit);
}
