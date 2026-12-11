module bootstrap.flow_view_diagnostics;
import blink.windows.native_rows;

void emit_static<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8,N> text) on cpu
    requires nonzero(emit) {
    emit(context, code, NameBytes(address_of(text[0]), u64(N)));
}

void emit_prefix<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8,N> prefix, NameBytes name) on cpu
    requires nonzero(emit) {
    u64 total = u64(N) + name.length;
    address buffer = alloc_bytes(total);
    copy_bytes(buffer, address_of(prefix[0]), u64(N));
    if (name.length != 0u64) {
        copy_bytes(unsafe_address(address_bits(buffer) + u64(N)), name.bytes, name.length);
    }
    emit(context, code, NameBytes(buffer, total));
    free_bytes(buffer);
}

void emit_pair<const A:u32, const B:u32>(
    address context, cfn<void,address,u32,NameBytes> emit, u32 code,
    read array<u8,A> prefix, NameBytes first, read array<u8,B> middle, NameBytes second) on cpu
    requires nonzero(emit) {
    u64 total = u64(A) + first.length + u64(B) + second.length;
    address buffer = alloc_bytes(total);
    u64 at = 0u64;
    copy_bytes(buffer, address_of(prefix[0]), u64(A));
    at += u64(A);
    if (first.length != 0u64) {
        copy_bytes(unsafe_address(address_bits(buffer) + at), first.bytes, first.length);
        at += first.length;
    }
    copy_bytes(unsafe_address(address_bits(buffer) + at), address_of(middle[0]), u64(B));
    at += u64(B);
    if (second.length != 0u64) {
        copy_bytes(unsafe_address(address_bits(buffer) + at), second.bytes, second.length);
    }
    emit(context, code, NameBytes(buffer, total));
    free_bytes(buffer);
}

void format_flow_diagnostic(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 227, "循环继续前须保有入口的结果所有权，不能在回边重复消费"); return; }
    if (status == 1) { emit_static(context, emit, 227, "循环继续前须保有入口的 dataset 所有权，不能在回边重复消费"); return; }
    if (status == 2) { emit_static(context, emit, 266, "循环回边尚未能合流结果载荷的分支与CPU／GPU存储位置；需要相同的资源生命周期"); return; }
    if (status == 3) { emit_static(context, emit, 266, "循环继续前须归还入口及其拥有子资源相同的 CPU／GPU 存储位置；在循环内完成配对的显式传输"); return; }
    if (status == 4) { emit_static(context, emit, 125, "循环变量不能覆盖已有绑定"); return; }
    if (status == 5) { emit_static(context, emit, 128, "只读顺序遍历需要 read／inout 或 atomic 数据集；atomic 游标仍须显式原子访问"); return; }
    if (status == 6) { emit_static(context, emit, 127, "顺序遍历需要 dataset、tile 或不可变 view"); return; }
    if (status == 7) { emit_prefix(context, emit, 125, "重复局部变量或覆盖参数 ", name); return; }
    if (status == 8) { emit_static(context, emit, 228, "局部绑定需要值或拥有资源"); return; }
    if (status == 9) { emit_static(context, emit, 129, "break 只能用于局部顺序循环"); return; }
    if (status == 10) { emit_static(context, emit, 129, "continue 只能用于局部顺序循环"); return; }
    if (status == 11) { emit_static(context, emit, 164, "seek 需要当前有界 for 游标"); return; }
    emit_static(context, emit, 165, "seek 只能推进当前最内层游标");
}

void format_view_diagnostic(u32 status, NameBytes name, NameBytes extra, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 271, "view的实际借用来源尚未形成合同"); return; }
    if (status == 1) { emit_static(context, emit, 152, "整数除数的每个分量都必须是非零常量或在当前作用域已证明非零的值"); return; }
    if (status == 2) { emit_static(context, emit, 263, "地址解释的布局与原自有位置不同"); return; }
    if (status == 3) { emit_static(context, emit, 214, "外部原子位置不能改变已知 Blink 位置的访问权"); return; }
    if (status == 4) { emit_static(context, emit, 227, "自有地址不能升级原只读位置的写权限"); return; }
    if (status == 5) { emit_static(context, emit, 142, "地址读取或inout需要原位置已经初始化"); return; }
    if (status == 6) { emit_static(context, emit, 227, "地址不能返回或输出当前函数的局部存储"); return; }
    if (status == 7) { emit_static(context, emit, 227, "访问与运行中任务持有的位置权限冲突"); return; }
    if (status == 8) { emit_static(context, emit, 227, "dataset仍被实际view消费者借用，不能写入、移动、传输或释放"); return; }
    if (status == 9) { emit_static(context, emit, 227, "返回view不能借用当前函数将释放的dataset"); return; }
    if (status == 10) { emit_static(context, emit, 271, "view返回的实际借用来源尚未形成合同"); return; }
    if (status == 11) { emit_static(context, emit, 271, "CPU应用以view<T>(dataset或view[,start,end])借用现有存储"); return; }
    if (status == 12) { emit_static(context, emit, 271, "view<T>需要元素类型"); return; }
    if (status == 13) { emit_static(context, emit, 214, "原子dataset不能转换为普通只读view"); return; }
    if (status == 14) { emit_pair(context, emit, 124, "类型不匹配：需要 ", name, "，实际为 ", extra); return; }
    if (status == 15) { emit_static(context, emit, 137, "view区间需要证明start<=end<=原长度"); return; }
    if (status == 16) { emit_static(context, emit, 136, "索引需要 dataset、tile 或不可变 view"); return; }
    if (status == 17) { emit_static(context, emit, 137, "view 索引有效性无法静态证明；使用该引用值的长度条件或有界游标"); return; }
    emit_static(context, emit, 142, "读取或返回前没有完整初始化原位置的所需分量");
}

void format_address_diagnostic(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 0) { emit_static(context, emit, 264, "address_of需要CPU普通值的实际连续位置"); return; }
    if (status == 1) { emit_static(context, emit, 265, "address_of只取得本进程CPU位置"); return; }
    if (status == 2) { emit_static(context, emit, 153, "address_of需要一个实际位置"); return; }
    if (status == 3) { emit_static(context, emit, 263, "address_of需要非空普通值位置，资源通过原拥有者或借用接口交接"); return; }
    if (status == 4) { emit_static(context, emit, 265, "unsafe_position只解释本进程CPU地址"); return; }
    if (status == 5) { emit_static(context, emit, 153, "unsafe_position<T>需要一个明确普通类型和一个address实参"); return; }
    if (status == 6) { emit_static(context, emit, 215, "外部原子位置需要 atomic<T> 中的一个明确标量类型"); return; }
    if (status == 7) { emit_static(context, emit, 224, "外部地址位置不能创建Blink拥有资源"); return; }
    emit_static(context, emit, 263, "外部地址位置需要非空普通值布局，不能解释Blink资源引用");
}

extern "C" void format_flow_view_diagnostic(
    u32 domain, u32 status, NameBytes name, NameBytes extra, address context,
    cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (domain == 11) { format_flow_diagnostic(status, name, context, emit); return; }
    if (domain == 12) { format_view_diagnostic(status, name, extra, context, emit); return; }
    format_address_diagnostic(status, context, emit);
}
