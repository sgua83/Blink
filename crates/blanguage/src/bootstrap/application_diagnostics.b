module bootstrap.application_diagnostics;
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

void emit_entry_io_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 262, "应用入口需要无参数的 u32／i32 普通函数，显式 on cpu；返回值是进程退出码"); return; }
    if (status == 2) { emit_static(context, emit, 266, "动态数据与 CPU／GPU program 调用属于普通 CPU 应用主流程"); return; }
    if (status == 3) { emit_static(context, emit, 260, "println 是 CPU 标准输出操作，要求显式 on cpu"); return; }
    if (status == 4) { emit_static(context, emit, 261, "println 需要一个整数、f32、f64 或 bool 标量"); return; }
    emit_static(context, emit, 261, "println 接受整数、浮点或 bool 标量");
}

void emit_task_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 224, "任务启动和等待属于普通CPU函数"); return; }
    if (status == 2) { emit_static(context, emit, 157, "wait_task需要一个实际拥有任务"); return; }
    if (status == 3) { emit_static(context, emit, 224, "wait_task需要一个实际拥有任务"); return; }
    if (status == 4) { emit_static(context, emit, 157, "start_task需要静态普通CPU函数、拥有参数记录和借用位置"); return; }
    if (status == 5) { emit_static(context, emit, 157, "找不到实际工作函数"); return; }
    if (status == 6) { emit_static(context, emit, 224, "工作必须使用普通CPU值参数或read、write、inout位置"); return; }
    if (status == 7) { emit_static(context, emit, 157, "按值参数放入拥有记录，借用位置按声明顺序提供"); return; }
    if (status == 8) { emit_static(context, emit, 162, "任务拥有参数记录只包含实际按值参数"); return; }
    if (status == 9) { emit_static(context, emit, 224, "任务位置尚不能交接该拥有值或Frame资源"); return; }
    if (status == 10) { emit_static(context, emit, 224, "任务参数布局过大"); return; }
    if (status == 11) { emit_static(context, emit, 224, "任务完成布局过大"); return; }
    if (status == 12) { emit_static(context, emit, 224, "任务错误载荷布局过大"); return; }
    emit_static(context, emit, 224, "任务结果布局过大");
}

void emit_dataset_lifecycle_error(u32 status, NameBytes name, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 227, "dataset 的元素仍被当前游标或位置借用，不能结束父存储"); return; }
    if (status == 2) { emit_static(context, emit, 227, "完整dataset交接需要全部活动拥有元素；移出位置须先补回"); return; }
    if (status == 3) { emit_static(context, emit, 142, "读取或 inout 借用了尚未完整初始化的 dataset；write 输出须先完整写入所需元素与字段"); return; }
    if (status == 4) { emit_static(context, emit, 227, "dataset 尚未初始化或所有权已经移动，原绑定不能访问或再次转移"); return; }
    if (status == 5) { emit_static(context, emit, 227, "dataset 在当前表达式中已移动，先前借用或元素位置不能继续消费"); return; }
    if (status == 6) { emit_static(context, emit, 227, "dataset 的元素仍被当前游标或位置借用，不能交接或覆盖整份所有权"); return; }
    if (status == 7) { emit_static(context, emit, 167, "dataset 实际长度未满足声明的固定形状"); return; }
    if (status == 8) { emit_static(context, emit, 124, "dataset 赋值交接整份拥有资源，不支持数值复合运算"); return; }
    if (status == 9) { emit_static(context, emit, 227, "借用的 dataset 不能替换其资源所有者"); return; }
    if (status == 10) { emit_static(context, emit, 224, "dataset 资源需要同类型拥有值，不能由普通值或聚合整体替代"); return; }
    if (status == 11) { emit_static(context, emit, 224, "dataset 移动需要应用拥有的实际资源"); return; }
    if (status == 12) { emit_static(context, emit, 227, "借用的 dataset 不能移动或作为拥有资源返回"); return; }
    if (status == 13) { emit_static(context, emit, 227, "dataset的元素仍被游标或位置借用，不能移动拥有值"); return; }
    if (status == 14) { emit_static(context, emit, 266, "resize(data,length,fill) 消费拥有的 CPU dataset，以同型值初始化新增位置"); return; }
    if (status == 15) { emit_static(context, emit, 224, "resize 需要一份拥有的 dataset"); return; }
    if (status == 16) { emit_static(context, emit, 227, "dataset 借用不拥有调整存储长度的权利"); return; }
    if (status == 17) { emit_static(context, emit, 224, "resize 填充值不能复制 view 借用图"); return; }
    if (status == 18) { emit_static(context, emit, 224, "拥有填充值只能移动到已证明不回绕且恰好新增的一项，不能广播复制或截短拥有元素"); return; }
    if (status == 19) { emit_static(context, emit, 266, "take_last(data,output)消费非空CPU dataset并交出唯一尾值"); return; }
    if (status == 20) { emit_static(context, emit, 224, "take_last需要一份拥有的dataset"); return; }
    if (status == 21) { emit_static(context, emit, 227, "dataset借用不能交出尾元素或缩短存储"); return; }
    if (status == 22) { emit_static(context, emit, 137, "take_last需要由原长度条件证明输入非空"); return; }
    if (status == 23) { emit_static(context, emit, 227, "take_last输出需要同元素类型的可写位置"); return; }
    if (status == 24) { emit_static(context, emit, 266, "dataset<T>(length) 需要元素类型和一个 u32 长度"); return; }
    if (status == 25) { emit_static(context, emit, 266, "dataset<T> 需要元素类型"); return; }
    if (status == 26) { emit_static(context, emit, 232, "资源包装不能直接嵌套；子资源通过记录字段表达"); return; }
    if (status == 27) { emit_static(context, emit, 266, "dataset 的元素是普通值，不是另一份 dataset 或 tile 所有权"); return; }
    if (status == 28) { emit_static(context, emit, 266, "dataset<T,N> 的 N 需要静态 u32 形状"); return; }
    if (status == 29) { emit_static(context, emit, 224, "资源或view元素的非空dataset构造需要静态生成函数逐个交付实际值"); return; }
    if (status == 30) { emit_static(context, emit, 266, "固定形状 dataset 的创建长度必须与声明的 const 形状相同"); return; }
    if (status == 31) { emit_static(context, emit, 224, "dataset生成函数需要明确静态函数引用"); return; }
    if (status == 32) { emit_prefix_name(context, emit, 158, "未知生成函数 ", name); return; }
    if (status == 33) { emit_static(context, emit, 224, "dataset生成函数接收一个按值u32下标并返回一个元素，使用普通on cpu函数"); return; }
    emit_static(context, emit, 224, "dataset生成函数必须交付一个实际元素");
}

void emit_access_transfer_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 137, "dataset 索引需要由本资源的长度条件或有界游标证明"); return; }
    if (status == 2) { emit_static(context, emit, 142, "读取了尚未完整初始化的数据集字段"); return; }
    if (status == 3) { emit_static(context, emit, 143, "赋值位置包含重复分量"); return; }
    if (status == 4) { emit_static(context, emit, 266, "CPU 访问需要 CPU 存储；先显式 download，条件分支也须统一存储位置"); return; }
    if (status == 5) { emit_static(context, emit, 266, "upload／download 需要一个拥有的 dataset 名称"); return; }
    if (status == 6) { emit_static(context, emit, 266, "upload／download 需要应用拥有的 dataset"); return; }
    if (status == 7) { emit_static(context, emit, 227, "只有资源所有者可以转移 CPU／GPU 存储，函数借用不能转移"); return; }
    emit_static(context, emit, 266, "存储位置与传输方向不一致；条件分支须分别完成显式传输");
}

void emit_domain_call_error(u32 status, address context, cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit) {
    if (status == 1) { emit_static(context, emit, 227, "dataset借用的访问模式不能转换为被调参数权限"); return; }
    if (status == 2) { emit_static(context, emit, 266, "实际存储与调用位置不一致；先显式 upload／download"); return; }
    if (status == 3) { emit_static(context, emit, 226, "整域调用前未证明same_length数据集长度关系"); return; }
    if (status == 4) { emit_static(context, emit, 167, "调用方没有交付函数需要的数据形状"); return; }
    if (status == 5) { emit_static(context, emit, 266, "函数声明的目标能力与本次调用位置不一致"); return; }
    if (status == 6) { emit_static(context, emit, 224, "整域调用需要当前应用持有的实际 dataset"); return; }
    if (status == 7) { emit_static(context, emit, 239, "整域纹理参数需要实际只读纹理资源"); return; }
    if (status == 8) { emit_static(context, emit, 266, "当前整域统一参数需要普通值"); return; }
    if (status == 9) { emit_static(context, emit, 226, "整域调用前尚未证明共同字段输入前提"); return; }
    emit_static(context, emit, 131, "并行域由主流程或整域函数发起；元素实例中的嵌套域尚未实现");
}

extern "C" void format_application_diagnostic(
    u32 domain, u32 status, NameBytes name,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit) {
    if (domain == 0) { emit_entry_io_error(status, context, emit); return; }
    if (domain == 1) { emit_task_error(status, context, emit); return; }
    if (domain == 2) { emit_dataset_lifecycle_error(status, name, context, emit); return; }
    if (domain == 3) { emit_access_transfer_error(status, context, emit); return; }
    emit_domain_call_error(status, context, emit);
}
