module bootstrap.native_function_diagnostics;
import blink.windows.native_rows;

void emit_static<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8, N> message) on cpu
    requires nonzero(emit) {
    emit(context, code, NameBytes(address_of(message[0]), u64(N)));
}

void emit_prefixed<const N:u32>(address context, cfn<void,address,u32,NameBytes> emit, u32 code, read array<u8, N> prefix, NameBytes detail) on cpu
    requires nonzero(emit) {
    u64 total = u64(N) + detail.length;
    address buffer = alloc_bytes(total == 0u64 ? 1u64 : total);
    if (N != 0) { copy_bytes(buffer, address_of(prefix[0]), u64(N)); }
    if (detail.length != 0u64) { copy_bytes(unsafe_address(address_bits(buffer) + u64(N)), detail.bytes, detail.length); }
    emit(context, code, NameBytes(buffer, total));
    free_bytes(buffer);
}

extern "C" void format_native_function_diagnostic(
    NativeDiagnostic kind, NameBytes detail,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit) {
    if (kind == NativeDiagnostic::MissingCompiledInstance) {
        emit_prefixed(context, emit, 270, "已编译模块没有原生实例 ", detail);
        return;
    }
    if (kind == NativeDiagnostic::InvalidContractInterface) {
        emit_prefixed(context, emit, 270, "模块函数接口错误：", detail);
        return;
    }
    if (kind == NativeDiagnostic::GpuTargetInCpuCall) {
        emit_static(context, emit, 161, "普通 CPU 调用不能改变函数声明的实际目标");
        return;
    }
    if (kind == NativeDiagnostic::MissingDatasetShape) {
        emit_static(context, emit, 167, "调用方没有声明函数需要的数据形状");
        return;
    }
    if (kind == NativeDiagnostic::InvalidTextureArgument) {
        emit_static(context, emit, 239, "只读纹理参数需要相同维度的纹理资源");
        return;
    }
    if (kind == NativeDiagnostic::TaskPositionBorrowed) {
        emit_static(context, emit, 227, "独占任务交接前须结束dataset元素的位置借用");
        return;
    }
    if (kind == NativeDiagnostic::InvalidCpuDatasetBorrowAccess) {
        emit_static(context, emit, 224, "CPU范围的dataset借用需要对应的实际来源权限");
        return;
    }
    if (kind == NativeDiagnostic::InvalidCpuDatasetAccess) {
        emit_static(context, emit, 224, "CPU dataset借用需要read／write／inout／atomic");
        return;
    }
    if (kind == NativeDiagnostic::IncompatibleDatasetBorrowMode) {
        emit_static(context, emit, 227, "dataset借用的访问模式不能转换为被调参数权限");
        return;
    }
    if (kind == NativeDiagnostic::OwnedArgumentUnavailable) {
        emit_static(context, emit, 227, "按值参数需要实际拥有全部活动资源");
        return;
    }
    if (kind == NativeDiagnostic::InvalidNativeCallArgument) {
        emit_static(context, emit, 207, "普通 CPU 调用需要匹配的实际值、拥有资源或独占位置");
        return;
    }
    if (kind == NativeDiagnostic::UnsupportedConditionalResidency) {
        emit_static(context, emit, 270, "CPU范围尚不能交接该已编译函数所需的条件存储位置");
        return;
    }
    if (kind == NativeDiagnostic::TaskCompletionLayoutTooLarge) {
        emit_static(context, emit, 224, "任务完成布局过大");
        return;
    }
    if (kind == NativeDiagnostic::LocalAddressEscape) {
        emit_static(context, emit, 227, "地址不能返回或输出当前函数的局部存储");
        return;
    }
    if (kind == NativeDiagnostic::MissingResidencyContract) {
        emit_prefixed(context, emit, 270, "已编译模块没有位置合同定义 ", detail);
        return;
    }
    if (kind == NativeDiagnostic::CAbiRequiresFrame) {
        emit_static(context, emit, 263, "C入口的实际调用闭包需要Frame；C ABI不能隐式取得执行上下文");
        return;
    }
    if (kind == NativeDiagnostic::NonCpuRangeRequiresFrame) {
        emit_static(context, emit, 263, "该范围产物尚未交接真实Frame及同源资源定义");
        return;
    }
    if (kind == NativeDiagnostic::MissingPublicExport) {
        emit_prefixed(context, emit, 270, "没有本模块公开导出 ", detail);
        return;
    }
    if (kind == NativeDiagnostic::NonCpuNativeModuleEntry) {
        emit_static(context, emit, 270, "此普通原生模块入口需要CPU适用的普通函数");
        return;
    }
    if (kind == NativeDiagnostic::MissingDomainContract) {
        emit_static(context, emit, 270, "模块入口缺少整域合同");
        return;
    }
    if (kind == NativeDiagnostic::UnsupportedDomainResources) {
        emit_static(context, emit, 270, "B应用的独立整域入口尚未交接纹理或加速结构；原生宿主算法接口继续使用已有产物");
        return;
    }
    emit_static(context, emit, 270, "该Frame入口尚未交接此资源种类");
}
