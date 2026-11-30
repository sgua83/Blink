module installer_entry;
import blink.windows.environment;
import blink.windows.error;
import blink.windows.path_core;
import blink.windows.process;
import blink.windows.process_core;
import bootstrap.host_sdk;
import installer_files;
import installer_install;
import installer_payload;
import installer_windows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output,address input,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" void ExitProcess(u32 status) on cpu from "KERNEL32.dll";
extern "C" i32 MultiByteToWideChar(u32 page,u32 flags,address input,i32 bytes,address output,i32 capacity) on cpu
    from "KERNEL32.dll";
extern "C" u32 FormatMessageW(u32 flags,address source,u32 code,u32 language,
    write address output,u32 capacity,address arguments) on cpu
    ensures initialized(output,returned!=0) from "KERNEL32.dll";
extern "C" handle LocalFree(handle memory) on cpu from "KERNEL32.dll";

address offset(address data,u64 bytes) on cpu { return unsafe_address(address_bits(data)+bytes); }
u16 wide_at(UnitSpan text,u64 index) on cpu { return unsafe_position<u16>(offset(text.data,index*2u64)); }

UnitSpan command_argument(address units,address ranges,u32 index) on cpu {
    ArgumentRange arg=unsafe_position<ArgumentRange>(offset(ranges,u64(index)*size_of<ArgumentRange>()));
    return UnitSpan(offset(units,u64(arg.start)*2u64),u64(arg.length));
}

bool argument_equals<const N:u32>(UnitSpan arg,read array<u8,N> option) on cpu {
    if (arg.length!=u64(N)) { return false; }
    for (index in 0..N) { if (wide_at(arg,u64(index))!=u16(option[index])) { return false; } }
    return true;
}

address terminate(UnitSpan span) on cpu {
    address output=HeapAlloc(GetProcessHeap(),0,(span.length+1u64)*2u64);
    if (output!=address()) {
        if (span.length!=0u64) { RtlMoveMemory(output,span.data,span.length*2u64); }
        unsafe_position<u16>(offset(output,span.length*2u64))=u16(0);
    }
    return output;
}

void emit<const N:u32>(handle stream,read array<u8,N> text) on cpu {
    installer_write_text(stream,PayloadBytes(address_of(text[0]),u64(N)));
}

u64 text_bytes<const N:u32>(read array<u8,N> text) on cpu { return u64(N); }

void emit_number(handle stream,u64 value) on cpu {
    array<u8,20> digits=array<u8,20>(u8(0));
    address data=address_of(digits[0]);
    u64 first=20u64;
    u64 left=value;
    while (true) {
        first-=1u64;
        unsafe_position<u8>(offset(data,first))=u8(48u64+left%10u64);
        left/=10u64;
        if (left==0u64) { break; }
    }
    installer_write_text(stream,PayloadBytes(offset(data,first),20u64-first));
}

void emit_path(handle stream,UnitSpan path) on cpu {
    PayloadBytes display=package_path_text(path);
    installer_write_text(stream,display);
    release_payload(display);
}

void dialog_text(PayloadBytes a,PayloadBytes b,PayloadBytes c,bool error) on cpu {
    let parts=array<PayloadBytes,3>(a,b,c);
    u64 size=a.length+b.length+c.length+1u64;
    address target=HeapAlloc(GetProcessHeap(),0,size*2u64);
    if (target==address()) { return; }
    u64 used=0u64;
    for (index in 0..3) {
        PayloadBytes part=parts[index];
        if (part.length!=0u64) {
            i32 written=MultiByteToWideChar(65001,8,part.data,i32(part.length),offset(target,used*2u64),i32(size-used));
            used+=u64(written);
        }
    }
    unsafe_position<u16>(offset(target,used*2u64))=u16(0);
    installer_message(target,u32(error));
    release_host_wide(target);
}

u32 failed(PayloadBytes detail,bool popup) on cpu {
    handle stream=GetStdHandle(STD_ERROR_HANDLE);
    emit(stream,"Blink installation failed: ");
    installer_write_text(stream,detail);
    emit(stream,"\n");
    if (popup) {
        let prefix="Blink 安装失败：";
        dialog_text(PayloadBytes(address_of(prefix[0]),text_bytes(prefix)),detail,PayloadBytes(address(),0u64),true);
    }
    return 1;
}

u32 fail_text<const N:u32>(read array<u8,N> message,bool popup) on cpu {
    return failed(PayloadBytes(address_of(message[0]),u64(N)),popup);
}

u32 fail_system(u32 code,bool popup) on cpu {
    address wide=address();
    u32 units=FormatMessageW(0x1300,address(),code,0,wide,0,address());
    if (units!=0) {
        UnitSpan text=UnitSpan(wide,u64(units));
        while (text.length!=0u64 && (wide_at(text,text.length-1u64)==u16(10) || wide_at(text,text.length-1u64)==u16(13))) {
            text.length-=1u64;
        }
        PayloadBytes message=package_path_text(text);
        LocalFree(unsafe_handle(address_bits(wide)));
        u32 status=failed(message,popup);
        release_payload(message);
        return status;
    }
    handle stream=GetStdHandle(STD_ERROR_HANDLE);
    emit(stream,"Blink installation failed: Windows error ");
    emit_number(stream,u64(code));
    emit(stream,"\n");
    if (popup) {
        let text="Blink 安装失败：Windows 系统调用失败";
        dialog_text(PayloadBytes(address_of(text[0]),text_bytes(text)),PayloadBytes(address(),0u64),PayloadBytes(address(),0u64),true);
    }
    return 1;
}

u32 install_failure(InstallResult result,bool popup) on cpu {
    if (result.error==InstallError::System) { return fail_system(result.code,popup); }
    if (result.error==InstallError::VersionMissing) { return fail_text("安装包缺少VERSION",popup); }
    if (result.error==InstallError::VersionText) { return fail_text("VERSION不是UTF-8",popup); }
    if (result.error==InstallError::VersionMismatch) { return fail_text("安装内容与安装程序版本不符",popup); }
    if (result.error==InstallError::RootMissing) { return fail_text("缺少ProgramFiles安装根",popup); }
    if (result.error==InstallError::RecordMissing) { return fail_text("安装包缺少release.json",popup); }
    if (result.error==InstallError::Record) {
        if (result.code==1) { return fail_text("安装记录不是UTF-8",popup); }
        if (result.code==2) { return fail_text("安装记录缺少文件清单",popup); }
        if (result.code==3) { return fail_text("安装记录files无值",popup); }
        if (result.code==4) { return fail_text("安装记录files不是数组",popup); }
        if (result.code==5) { return fail_text("安装文件清单不是字符串",popup); }
        if (result.code==6) { return fail_text("安装文件名未结束",popup); }
        if (result.code==7) { return fail_text("安装文件名转义无效",popup); }
        if (result.code==8) { return fail_text("安装文件名Unicode无效",popup); }
        if (result.code==9) { return fail_text("安装文件必须位于Blink目录内",popup); }
        if (result.code==10) { return fail_text("安装文件数组未结束",popup); }
        if (result.code==11) { return fail_text("安装记录内存分配失败",popup); }
        if (result.code==12) { return fail_text("安装记录缺少Git身份",popup); }
        return fail_text("安装记录Git身份无值",popup);
    }
    if (result.error==InstallError::Output) { return fail_text("无法完成安装文件或工具输出的读写",popup); }
    if (result.error==InstallError::ToolText) { return fail_text("工具版本输出不是UTF-8",popup); }
    if (result.error==InstallError::ToolVersion) {
        if (result.tool==0) { return fail_text("bc未报告发行版本@VERSION@",popup); }
        if (result.tool==1) { return fail_text("blink未报告发行版本@VERSION@",popup); }
        return fail_text("brun未报告发行版本@VERSION@",popup);
    }
    if (result.code==2) { return fail_text("机器PATH不是Windows字符串",popup); }
    if (result.code==3) { return fail_text("机器PATH不是合法UTF-16",popup); }
    if (result.code==4) { return fail_text("安装路径不是Unicode",popup); }
    if (result.code==5) { return fail_text("机器PATH长度超过Windows注册表字段范围",popup); }
    return fail_text("机器PATH配置失败",popup);
}

UnitSpan installation_root() on cpu {
    let variable=array<u16,13>(u16(80),u16(114),u16(111),u16(103),u16(114),u16(97),u16(109),
        u16(70),u16(105),u16(108),u16(101),u16(115),u16(0));
    u32 capacity=GetEnvironmentVariableW(address_of(variable[0]),address(),0);
    if (capacity==0) { return UnitSpan(address(),0u64); }
    address base=HeapAlloc(GetProcessHeap(),0,u64(capacity)*2u64);
    if (base==address()) { return UnitSpan(address(),0u64); }
    u32 units=GetEnvironmentVariableW(address_of(variable[0]),base,capacity);
    let name=array<u16,5>(u16(66),u16(108),u16(105),u16(110),u16(107));
    UnitSpan root=UnitSpan(address(),0u64);
    if (units<capacity) { root=join_tool_path(UnitSpan(base,u64(units)),UnitSpan(address_of(name[0]),5u64)); }
    release_host_wide(base);
    return root;
}

void success_dialog(UnitSpan root,PayloadBytes version,bool already) on cpu {
    let prefix="Blink ";
    if (already) {
        let tail=" 已安装，系统PATH已配置。";
        dialog_text(PayloadBytes(address_of(prefix[0]),text_bytes(prefix)),version,
            PayloadBytes(address_of(tail[0]),text_bytes(tail)),false);
        return;
    }
    let start="Blink @VERSION@ 已安装到 ";
    let tail="。\n已配置系统 PATH，新终端可直接运行 bc、blink、brun。";
    PayloadBytes display=package_path_text(root);
    dialog_text(PayloadBytes(address_of(start[0]),text_bytes(start)),display,
        PayloadBytes(address_of(tail[0]),text_bytes(tail)),false);
    release_payload(display);
}

u32 install_image(UnitSpan self,bool quiet) on cpu {
    PayloadBuffer input=read_installer_file(self.data,self.length);
    if (input.error!=PayloadError::None) { return fail_system(input.os_error,!quiet); }
    OpenPayload package=open_payload(input.bytes);
    release_payload(input.bytes);
    if (package.content.error!=PayloadError::None) {
        if (package.content.error==PayloadError::Trailer) { return fail_text("安装程序没有Blink安装内容",!quiet); }
        return fail_text("安装载荷无效",!quiet);
    }
    UnitSpan root=installation_root();
    let built_version="@VERSION@";
    PayloadBytes version=PayloadBytes(address_of(built_version[0]),text_bytes(built_version));
    InstallResult install=install_release(package.content.bytes,package.entries,root,version);
    release_payload(package.content.bytes);
    if (install.error!=InstallError::None) {
        if (root.data!=address()) { release_host_wide(root.data); }
        return install_failure(install,!quiet);
    }
    handle output=GetStdHandle(STD_OUTPUT_HANDLE);
    if (install.already) { emit(output,"ALREADY_INSTALLED "); }
    else { emit(output,"INSTALLED "); }
    installer_write_text(output,version);
    emit(output," ");
    emit_path(output,root);
    emit(output,"\n");
    u32 result=0;
    if (!quiet) {
        InstallerStatus refresh=installer_refresh_environment();
        if (refresh.error!=InstallerError::None) { result=fail_system(refresh.code,true); }
        else {
            emit(output,"ENVIRONMENT_REFRESHED\n");
            success_dialog(root,version,install.already);
        }
    }
    release_host_wide(root.data);
    return result;
}

u32 install_self(bool quiet) on cpu {
    InstallerElevation can_install=installer_elevation();
    if (can_install.status.error!=InstallerError::None) { return fail_system(can_install.status.code,!quiet); }
    if (can_install.elevated==0 && quiet) { return fail_text("静默安装需要由现有管理员入口启动",false); }
    UnitSpan self=package_module_name();
    if (self.data==address()) { return fail_text("无法定位安装程序",!quiet); }
    u32 result=0;
    if (can_install.elevated!=0) { result=install_image(self,quiet); }
    else {
        InstallerStatus elevated=installer_elevate(self.data);
        if (elevated.error!=InstallerError::None) { result=fail_system(elevated.code,true); }
    }
    release_host_wide(self.data);
    return result;
}

u32 run(address units,address ranges,u32 count) on cpu {
    if (count==1) { return install_self(false); }
    UnitSpan option=command_argument(units,ranges,1);
    handle output=GetStdHandle(STD_OUTPUT_HANDLE);
    if (count==2 && argument_equals(option,"--version")) {
        emit(output,"Blink installer @VERSION@\n");
        return 0;
    }
    if (count==2 && argument_equals(option,"--refresh-environment")) {
        InstallerStatus refresh=installer_refresh_environment();
        if (refresh.error!=InstallerError::None) { return fail_system(refresh.code,false); }
        emit(output,"ENVIRONMENT_REFRESHED\n");
        return 0;
    }
    if (count==2 && argument_equals(option,"--quiet")) { return install_self(true); }
    if (count==4 && argument_equals(option,"--pack")) {
        UnitSpan root=command_argument(units,ranges,2);
        UnitSpan destination=command_argument(units,ranges,3);
        address output_path=terminate(destination);
        if (output_path==address()) { return fail_system(8,false); }
        PackResult pack=pack_directory(root,output_path,destination.length);
        release_host_wide(output_path);
        if (pack.error!=0) { return fail_system(pack.error,false); }
        emit(output,"PACKED ");
        emit_path(output,destination);
        emit(output," files=");
        emit_number(output,u64(pack.files));
        emit(output," bytes=");
        emit_number(output,pack.bytes);
        emit(output,"\n");
        return 0;
    }
    return fail_text("使用：双击安装，或 --quiet 静默安装",false);
}

extern "C" void entry() on cpu {
    CommandLineSpan command=blink_process_command_line();
    CommandLineSizes sizes=blink_process_arguments_size(command);
    handle heap=GetProcessHeap();
    address units=HeapAlloc(heap,0,u64(sizes.units)*2u64);
    address ranges=HeapAlloc(heap,0,u64(sizes.arguments)*size_of<ArgumentRange>());
    u32 result=1;
    if (units!=address() && ranges!=address()) {
        blink_process_arguments_write(command,sizes,units,ranges);
        result=run(units,ranges,sizes.arguments);
    }
    if (units!=address()) { release_host_wide(units); }
    if (ranges!=address()) { release_host_wide(ranges); }
    ExitProcess(result);
}
