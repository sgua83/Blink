module bootstrap.cli;
import bootstrap.artifact_buffer;
import bootstrap.spirv_reports;
import bootstrap.artifact_encoding;
import bootstrap.ast_storage;
import bootstrap.build_digest;
import bootstrap.export_output;
import bootstrap.host_file;
import bootstrap.spirv_file;
import bootstrap.program_description;
import blink.windows.coff;
import blink.windows.process_core;

extern "C" address malloc(u64 length) on cpu from "ucrtbase.dll";
extern "C" void free(address data) on cpu from "ucrtbase.dll";

enum LinkCommand:u32 {
    Link=0;
    Archive=1;
    HostArchive=2;
    StackReport=3;
    Help=4;
    Version=5;
};

enum LinkArgumentError:u32 {
    None=0;
    ProductConflict=1;
    MissingBudget=2;
    BudgetText=3;
    EmptyBudget=4;
    InvalidBudget=5;
    BudgetOverflow=6;
    MissingOutputOperand=7;
    BudgetWithoutReport=8;
    MissingOutput=9;
};

struct LinkCommandLine {
    LinkCommand command;
    LinkArgumentError error;
    u64 output_index;
    u64 budget;
    u64 has_budget;
};

struct LinkBudget {
    u64 bytes;
    LinkArgumentError error;
};

CliArgument argument_at(address arguments, u64 index) on cpu {
    return unsafe_position<CliArgument>(unsafe_address(address_bits(arguments) + index * size_of<CliArgument>()));
}

u8 argument_byte(CliArgument argument, u64 index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(argument.bytes) + index));
}

extern "C" void run_object_command(address command, address imports, u64 count,
    address context, ObjectCommandHost host) on cpu
    requires nonzero(host.import_interface) requires nonzero(host.diagnostic) requires nonzero(host.compile) {
    // Imports preceding a syntax error keep their original I/O order.
    u64 cursor = 0u64;
    while (cursor < count) {
        address item = unsafe_address(address_bits(imports) + cursor * size_of<u64>());
        if (host.import_interface(context, unsafe_position<u64>(item)) == 0) { return; }
        cursor += 1u64;
    }
    CompileCommandLine line = unsafe_position<CompileCommandLine>(command);
    if (line.error != CompileError::None) {
        host.diagnostic(context, line.error, line.error_index);
        return;
    }
    host.compile(context, command);
}

extern "C" void finish_object_command(address command, u64 arguments, address context,
    cfn<u32,address,u64,u64,u64> report, cfn<void,address> complete) on cpu
    requires nonzero(report) requires nonzero(complete) {
    CompileCommandLine line = unsafe_position<CompileCommandLine>(command);
    if (line.report_index != arguments
        && report(context, line.report_index, line.budget, line.has_budget) == 0) { return; }
    complete(context);
}

void export_byte(inout ExportSpan output, u8 value) on cpu {
    unsafe_position<u8>(unsafe_address(address_bits(output.data) + output.length)) = value;
    output.length += 1u64;
}

void export_ascii<const N:u32 in {4,5,6,7,8,9,10,13,14}>(inout ExportSpan output, read array<u8,N> text) on cpu {
    for (index in 0..N) { export_byte(output, text[index]); }
}

void export_text(inout ExportSpan output, ExportSpan text) on cpu {
    u64 index = 0u64;
    while (index < text.length) {
        export_byte(output, unsafe_position<u8>(unsafe_address(address_bits(text.data) + index)));
        index += 1u64;
    }
}

void export_number(inout ExportSpan output, u64 number) on cpu {
    u64 digits = 1u64;
    u64 remaining = number / 10u64;
    while (remaining != 0u64) {
        digits += 1u64;
        remaining /= 10u64;
    }
    u64 end = output.length + digits;
    u64 next = end;
    remaining = number;
    while (next > output.length) {
        next -= 1u64;
        unsafe_position<u8>(unsafe_address(address_bits(output.data) + next)) = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
    }
    output.length = end;
}

void export_stem(inout ExportSpan output, ExportSpan name, u64 ordinal) on cpu {
    CliArgument input = CliArgument(name.data, name.length, 1u64);
    u64 source = 0u64;
    while (source < name.length) {
        u8 byte = argument_byte(input, source);
        if (byte == 60) { break; }
        source += 1u64;
        if (byte == 58 && source < name.length && argument_byte(input, source) == 58) {
            source += 1u64;
            byte = u8(95);
        } else if (byte == 46) {
            byte = u8(95);
        }
        export_byte(output, byte);
    }
    if (source != name.length) {
        export_ascii(output, ".instance-");
        export_number(output, ordinal);
    }
}

ExportSpan export_stage_name(ExportSpan stem, u64 stage) on cpu {
    ExportSpan name = stem;
    export_byte(name, u8(46));
    export_number(name, stage);
    return name;
}

ExportSpan export_key_name(ExportSpan stem, u64 key) on cpu {
    ExportSpan name = stem;
    export_ascii(name, ".key-");
    export_number(name, key);
    return name;
}

bool write_export_bytes(ExportHost host,ExportSpan name,ExportSpan bytes) on cpu
    requires nonzero(host.io_error) {
    OutputIo result = write_export_output(host.directory,name.data,name.length,bytes.data,bytes.length);
    if (result.kind == 0) { return true; }
    host.io_error(host.context,result.kind,result.status);
    return false;
}

bool write_export_file(ExportHost host,ExportSpan name,ExportContent kind,ExportSpan data) on cpu
    requires nonzero(host.render) requires nonzero(host.io_error) {
    ExportPayload payload = host.render(host.context,kind,data);
    return payload.ready != 0 && write_export_bytes(host,name,payload.bytes);
}

bool export_shader(ExportHost host, ExportSpan stem, ExportSpan words) on cpu
    requires nonzero(host.spirv_error) requires nonzero(host.render) requires nonzero(host.io_error) {
    Encoding encoded = encode_spirv(words.data,words.length);
    bool written = false;
    if (encoded.status == EncodeStatus::Ready) {
        ExportSpan name = stem;
        export_ascii(name, ".spv");
        // The native Windows word span already has the on-disk byte order.
        ExportSpan binary = ExportSpan(words.data,words.length * 4u64);
        if (write_export_bytes(host,name,binary)) {
            export_ascii(name, ".json");
            ExportSpan json = ExportSpan(encoded.data,encoded.length);
            written = write_export_bytes(host,name,json);
        }
    } else if (encoded.status == EncodeStatus::FormatError) {
        host.spirv_error(host.context,encoded.word_offset,ExportSpan(encoded.data,encoded.length));
    } else {
        array<u8,36> reason = "cannot allocate SPIR-V export buffer";
        host.spirv_error(host.context,encoded.word_offset,ExportSpan(address_of(reason[0]),36u64));
    }
    release_artifact_bytes(encoded.data);
    return written;
}

bool export_named_shader<const N:u32 in {4,5,7,8,9,10,13,14}>(ExportHost host, ExportSpan stem, read array<u8,N> suffix, ExportSpan words) on cpu
    requires nonzero(host.spirv_error) requires nonzero(host.render) requires nonzero(host.io_error) {
    ExportSpan name = stem;
    export_ascii(name, suffix);
    return export_shader(host, name, words);
}

bool export_optional_shader<const N:u32 in {4,5,9,10,13,14}>(ExportHost host, ExportSpan stem, read array<u8,N> suffix, ExportSpan words) on cpu
    requires nonzero(host.spirv_error) requires nonzero(host.render) requires nonzero(host.io_error) {
    return address_bits(words.data) == 0u64 || export_named_shader(host, stem, suffix, words);
}

bool export_gpu_sort(ExportHost host, ExportSpan name, ExportSpan sort) on cpu
    requires nonzero(host.gpu_sort_shader) requires nonzero(host.spirv_error) requires nonzero(host.render) requires nonzero(host.io_error) {
    if (sort.length == 0u64) { return true; }
    if (!export_named_shader(host, name, ".scan", host.gpu_sort_shader(sort, 16u64))) { return false; }
    if (!export_named_shader(host, name, ".tail", host.gpu_sort_shader(sort, 17u64))) { return false; }
    if (!export_named_shader(host, name, ".add", host.gpu_sort_shader(sort, 18u64))) { return false; }
    if (!export_named_shader(host, name, ".gather", host.gpu_sort_shader(sort, 19u64))) { return false; }
    u64 index = 20u64;
    while (index < sort.length) {
        if (!export_shader(host, export_key_name(name, index - 20u64), host.gpu_sort_shader(sort, index))) { return false; }
        index += 1u64;
    }
    u64 pass = 0u64;
    while (pass < 8u64) {
        ExportSpan shift = export_stage_name(name, pass * 4u64);
        if (!export_named_shader(host, shift, ".histogram", host.gpu_sort_shader(sort, pass))) { return false; }
        if (!export_named_shader(host, shift, ".scatter", host.gpu_sort_shader(sort, 8u64 + pass))) { return false; }
        pass += 1u64;
    }
    return true;
}

bool export_gpu_image(ExportHost host, ExportSpan stem, address image, u64 count) on cpu
    requires nonzero(host.gpu_stage) requires nonzero(host.append_layout)
    requires nonzero(host.gpu_additional) requires nonzero(host.gpu_sort_shader)
    requires nonzero(host.spirv_error) requires nonzero(host.render) requires nonzero(host.io_error) {
    u64 index = 0u64;
    while (index < count) {
        ExportGpuStage stage = host.gpu_stage(image, index);
        describe_gpu_stage(ReportSink(host.context,host.append_layout),index,stage.shared_bytes);
        ExportSpan name = export_stage_name(stem, index);
        if (!export_shader(host, name, stage.main)) { return false; }
        if (!export_optional_shader(host, name, ".tail", stage.tail)) { return false; }
        if (!export_optional_shader(host, name, ".add", stage.scan_add)) { return false; }
        if (!export_optional_shader(host, name, ".dispatch", stage.dispatch)) { return false; }
        if (!export_optional_shader(host, name, ".selection", stage.selector)) { return false; }
        if (address_bits(stage.finish.data) != 0u64) {
            ExportSpan finish = name;
            export_byte(finish, u8(46));
            export_text(finish, stage.finish_name);
            if (!export_shader(host, finish, stage.finish)) { return false; }
        }

        ExportGpuAdditional extra = host.gpu_additional(image, index);
        if (!export_gpu_sort(host, name, extra.sort)) { return false; }
        if (!export_optional_shader(host, name, ".single-group", extra.segmented_single_group)) { return false; }
        if (!export_optional_shader(host, name, ".terminal-root", extra.terminal_root)) { return false; }
        if (!export_optional_shader(host, name, ".terminal-tail", extra.terminal_tail)) { return false; }
        index += 1u64;
    }
    return true;
}

bool export_native(ExportHost host, ExportSpan stem, address code, bool relocations) on cpu
    requires nonzero(host.render) requires nonzero(host.io_error) requires nonzero(host.relocations) requires nonzero(host.relocation) {
    ExportSpan data = ExportSpan(code, 0u64);
    ExportSpan name = stem;
    export_ascii(name, ".x64");
    if (!write_export_file(host, name, ExportContent::Native, data)) { return false; }
    export_ascii(name, ".json");
    if (!write_export_file(host, name, ExportContent::NativeJson, data)) { return false; }
    if (!relocations) { return true; }
    name.length = stem.length;
    export_ascii(name, ".reloc");
    ExportSpan rows = host.relocations(code);
    RelocationText encoded = encode_relocations(rows.data,rows.length,host.relocation);
    if (encoded.failed != 0) {
        host.io_error(host.context,2,8);
        return false;
    }
    bool written = write_export_bytes(host,name,ExportSpan(encoded.bytes.data,encoded.bytes.length));
    release_artifact_bytes(encoded.bytes.data);
    return written;
}

bool export_named_native<const N:u32 in {4,5,7,8,10}>(ExportHost host, ExportSpan stem, read array<u8,N> suffix,
    address code, bool relocations) on cpu requires nonzero(host.render) requires nonzero(host.io_error) requires nonzero(host.relocations) requires nonzero(host.relocation) {
    ExportSpan name = stem;
    export_ascii(name, suffix);
    return export_native(host, name, code, relocations);
}

bool export_cpu_sort(ExportHost host, ExportSpan name, ExportCpuStage stage) on cpu
    requires nonzero(host.cpu_initializer) requires nonzero(host.render) requires nonzero(host.io_error) requires nonzero(host.relocations) requires nonzero(host.relocation) {
    if (!export_native(host, name, host.cpu_initializer(stage.initialize, 0u64), true)) { return false; }
    u64 remaining = stage.initialize.length - 1u64;
    u64 key = 0u64;
    while (remaining != 0u64) {
        if (!export_native(host, export_key_name(name, key), host.cpu_initializer(stage.initialize, remaining), false)) { return false; }
        remaining -= 1u64;
        key += 1u64;
    }
    return export_named_native(host, name, ".histogram", stage.histogram, false)
        && export_named_native(host, name, ".scatter", stage.scatter, false)
        && export_named_native(host, name, ".gather", stage.gather, false);
}

bool export_cpu_element(ExportHost host, ExportSpan name, ExportCpuStage stage) on cpu
    requires nonzero(host.render) requires nonzero(host.io_error) requires nonzero(host.relocations) requires nonzero(host.relocation) {
    if (!export_native(host, name, stage.main, true)) { return false; }
    if (stage.continuation == ExportContinuation::ReductionTail) {
        return export_named_native(host, name, ".tail", stage.first, true);
    }
    if (stage.continuation == ExportContinuation::ScanAdd) {
        return export_named_native(host, name, ".add", stage.first, false);
    }
    if (stage.continuation == ExportContinuation::CompactScatter) {
        return export_named_native(host, name, ".scatter", stage.first, false);
    }
    if (stage.continuation == ExportContinuation::SegmentedFinish) {
        return export_named_native(host, name, ".finish", stage.first, false);
    }
    if (stage.continuation == ExportContinuation::Scan) {
        if (!export_named_native(host, name, ".prefix", stage.first, true)) { return false; }
        if (stage.custom_scan) { return export_named_native(host, name, ".add", stage.second, true); }
        return export_named_native(host, name, ".finish", stage.second, true);
    }
    return true;
}

bool export_cpu_image(ExportHost host, ExportSpan stem, address image, u64 count) on cpu
    requires nonzero(host.cpu_stage) requires nonzero(host.cpu_initializer) requires nonzero(host.render) requires nonzero(host.io_error) requires nonzero(host.relocations) requires nonzero(host.relocation) {
    u64 index = 0u64;
    while (index < count) {
        ExportCpuStage stage = host.cpu_stage(image, index);
        ExportSpan name = export_stage_name(stem, index);
        if (address_bits(stage.initialize.data) != 0u64) {
            if (!export_cpu_sort(host, name, stage)) { return false; }
        } else if (!export_cpu_element(host, name, stage)) {
            return false;
        }
        index += 1u64;
    }
    return true;
}

bool export_target(ExportHost host,ExportSpan stem,ExportTarget target) on cpu
    requires nonzero(host.open_image) requires nonzero(host.close_image)
    requires nonzero(host.gpu_stage) requires nonzero(host.append_layout)
    requires nonzero(host.gpu_additional) requires nonzero(host.gpu_sort_shader)
    requires nonzero(host.spirv_error) requires nonzero(host.render) requires nonzero(host.io_error)
    requires nonzero(host.cpu_stage) requires nonzero(host.cpu_initializer)
    requires nonzero(host.relocations) requires nonzero(host.relocation) {
    let image=host.open_image(host.context,target);
    if(image.data==address()){return false;}
    bool written=target==ExportTarget::Gpu
        ? export_gpu_image(host,stem,image.data,image.length)
        : export_cpu_image(host,stem,image.data,image.length);
    host.close_image(host.context);
    return written;
}

void export_selected(ExportTarget target,ExportSpan stem,ExportHost host) on cpu
    requires nonzero(host.open_image) requires nonzero(host.close_image)
    requires nonzero(host.gpu_stage) requires nonzero(host.append_layout)
    requires nonzero(host.gpu_additional) requires nonzero(host.gpu_sort_shader)
    requires nonzero(host.spirv_error) requires nonzero(host.render) requires nonzero(host.io_error)
    requires nonzero(host.cpu_stage) requires nonzero(host.cpu_initializer)
    requires nonzero(host.relocations) requires nonzero(host.relocation) {
    if(target!=ExportTarget::Cpu&&!export_target(host,stem,ExportTarget::Gpu)){return;}
    if(target!=ExportTarget::Gpu&&!export_target(host,stem,ExportTarget::Cpu)){return;}
    ExportSpan file=stem;
    ExportSpan empty=ExportSpan(address(),0u64);
    export_ascii(file,".layout");
    if(write_export_file(host,file,ExportContent::Layout,empty)){
        export_ascii(file,".json");
        write_export_file(host,file,ExportContent::LayoutJson,empty);
    }
}

extern "C" void export_program(ExportTarget target, ExportSpan name, u64 ordinal, ExportHost host) on cpu
    requires nonzero(host.open_image) requires nonzero(host.close_image)
    requires nonzero(host.gpu_stage) requires nonzero(host.append_layout)
    requires nonzero(host.gpu_additional) requires nonzero(host.gpu_sort_shader)
    requires nonzero(host.spirv_error) requires nonzero(host.render) requires nonzero(host.io_error)
    requires nonzero(host.cpu_stage) requires nonzero(host.cpu_initializer)
    requires nonzero(host.relocations) requires nonzero(host.relocation) {
    // The largest suffix contains three decimal u64s and fixed punctuation.
    address names=malloc(name.length+85u64);
    if(names==address()){host.io_error(host.context,1,8);return;}
    ExportSpan stem=ExportSpan(names,0u64);
    export_stem(stem,name,ordinal);
    export_selected(target,stem,host);
    free(names);
}

bool is_token<const N:u32 in {2,3,4,5,6,7,8,9,10,14,16,21}>(CliArgument argument, read array<u8,N> token) on cpu {
    if (argument.length != u64(N)) { return false; }
    u32 index = 0;
    while (index < N) {
        if (argument_byte(argument, u64(index)) != token[index]) { return false; }
        index += 1;
    }
    return true;
}

LinkCommand product(CliArgument argument) on cpu {
    if (is_token(argument, "--archive")) { return LinkCommand::Archive; }
    if (is_token(argument, "--host-archive")) { return LinkCommand::HostArchive; }
    if (is_token(argument, "--stack-report")) { return LinkCommand::StackReport; }
    return LinkCommand::Link;
}


LinkBudget parse_budget(CliArgument argument) on cpu {
    if (argument.text == 0u64) { return LinkBudget(0u64, LinkArgumentError::BudgetText); }
    ParsedNumber number = unsigned_number<10>(argument.bytes, 0u64, argument.length, 18446744073709551615u64);
    if (number.error == NumberError::Empty) { return LinkBudget(0u64, LinkArgumentError::EmptyBudget); }
    if (number.error == NumberError::Invalid) { return LinkBudget(0u64, LinkArgumentError::InvalidBudget); }
    if (number.error == NumberError::Overflow) { return LinkBudget(0u64, LinkArgumentError::BudgetOverflow); }
    return LinkBudget(number.value, LinkArgumentError::None);
}

LinkCommandLine parse_link_arguments(address arguments, u64 count, address context, cfn<void,address,u64> append_input) on cpu
    requires nonzero(append_input) {
    LinkCommandLine result = LinkCommandLine(LinkCommand::Link, LinkArgumentError::None, count, 0u64, 0u64);
    if (count == 0u64) {
        result.command = LinkCommand::Help;
        return result;
    }
    CliArgument first = argument_at(arguments, 0u64);
    if (count == 1u64 && is_token(first, "--version")) {
        result.command = LinkCommand::Version;
        return result;
    }
    if (is_token(first, "--help")) {
        result.command = LinkCommand::Help;
        return result;
    }

    u64 index = 0u64;
    while (index < count) {
        CliArgument argument = argument_at(arguments, index);
        LinkCommand requested = product(argument);
        if (requested != LinkCommand::Link) {
            if (result.command != LinkCommand::Link && result.command != requested) {
                result.error = LinkArgumentError::ProductConflict;
                return result;
            }
            result.command = requested;
        } else if (is_token(argument, "--stack-budget")) {
            index += 1u64;
            if (index == count) {
                result.error = LinkArgumentError::MissingBudget;
                return result;
            }
            LinkBudget budget = parse_budget(argument_at(arguments, index));
            if (budget.error != LinkArgumentError::None) {
                result.error = budget.error;
                return result;
            }
            result.budget = budget.bytes;
            result.has_budget = 1u64;
        } else if (is_token(argument, "-o")) {
            index += 1u64;
            if (index == count) {
                result.error = LinkArgumentError::MissingOutputOperand;
                return result;
            }
            result.output_index = index;
        } else {
            append_input(context, index);
        }
        index += 1u64;
    }
    if (result.has_budget != 0u64 && result.command != LinkCommand::StackReport) {
        result.error = LinkArgumentError::BudgetWithoutReport;
    } else if (result.output_index == count) {
        result.error = LinkArgumentError::MissingOutput;
    }
    return result;
}

void command_message<const N:u32>(address context, cfn<void,address,address,u64> emit, read array<u8,N> text) on cpu
    requires nonzero(emit) {
    emit(context, address_of(text[0]), u64(N));
}

void link_error(LinkArgumentError error, LinkCommandHost host) on cpu
    requires nonzero(host.diagnostic) {
    if (error == LinkArgumentError::ProductConflict) {
        command_message(host.context, host.diagnostic, "blink只能选择一种产物命令");
    }
    else if (error == LinkArgumentError::MissingBudget) {
        command_message(host.context, host.diagnostic, "--stack-budget缺少字节数");
    }
    else if (error == LinkArgumentError::BudgetText) {
        command_message(host.context, host.diagnostic, "--stack-budget需要十进制字节数");
    }
    else if (error == LinkArgumentError::EmptyBudget) {
        command_message(host.context, host.diagnostic, "cannot parse integer from empty string");
    }
    else if (error == LinkArgumentError::InvalidBudget) {
        command_message(host.context, host.diagnostic, "invalid digit found in string");
    }
    else if (error == LinkArgumentError::BudgetOverflow) {
        command_message(host.context, host.diagnostic, "number too large to fit in target type");
    }
    else if (error == LinkArgumentError::MissingOutputOperand) {
        command_message(host.context, host.diagnostic, "-o 缺少输出路径");
    }
    else if (error == LinkArgumentError::BudgetWithoutReport) {
        command_message(host.context, host.diagnostic, "--stack-budget只用于--stack-report命令");
    }
    else if (error == LinkArgumentError::MissingOutput) {
        command_message(host.context, host.diagnostic, "用法：blink <input.obj|library.lib>... -o <output.exe|output.dll>；B接口库使用 --archive，原生宿主库使用 --host-archive");
    }
}

void link_complete<const N:u32>(LinkCommandHost host, u64 output, read array<u8,N> label) on cpu
    requires nonzero(host.complete) {
    host.complete(host.context, output, address_of(label[0]), u64(N));
}

extern "C" void run_link_command(address arguments, u64 count, LinkCommandHost host) on cpu
    requires nonzero(host.append_input) requires nonzero(host.diagnostic) requires nonzero(host.help)
    requires nonzero(host.version) requires nonzero(host.link) requires nonzero(host.archive)
    requires nonzero(host.host_archive) requires nonzero(host.stack_report) requires nonzero(host.complete) {
    LinkCommandLine line = parse_link_arguments(arguments, count, host.context, host.append_input);
    if (line.error != LinkArgumentError::None) {
        link_error(line.error, host);
    } else if (line.command == LinkCommand::Help) {
        command_message(host.context, host.help, "Blink linker\nblink --version\nblink <input.obj|library.lib>... -o <output.exe|output.dll>\nblink --archive <module.obj|library.lib>... -o <library.lib>\nblink --host-archive <module.obj|library.lib>... -o <host.lib>\nblink --stack-report <application.obj|library.lib>... -o <report.txt> [--stack-budget bytes]\n");
    } else if (line.command == LinkCommand::Version) {
        host.version(host.context);
    } else if (line.command == LinkCommand::StackReport) {
        if (host.stack_report(host.context, line.output_index, line.budget, line.has_budget) != 0) {
            link_complete(host, line.output_index, "stack report");
        }
    } else if (line.command == LinkCommand::Archive) {
        if (host.archive(host.context, line.output_index) != 0) {
            link_complete(host, line.output_index, "archived");
        }
    } else if (line.command == LinkCommand::HostArchive) {
        if (host.host_archive(host.context, line.output_index) != 0) {
            link_complete(host, line.output_index, "host archived");
        }
    } else if (host.link(host.context, line.output_index) != 0) {
        link_complete(host, line.output_index, "linked");
    }
}

bool bind_runner_files(address arguments, u64 first, RunnerProgram shape, RunnerCommandHost host) on cpu
    requires nonzero(host.texture_elements) requires nonzero(host.bind) {
    u64 cursor = first;
    u64 dataset = 0u64;
    while (dataset < shape.datasets) {
        CliArgument argument = argument_at(arguments, cursor);
        RunnerInput input = RunnerInput::DataFile;
        if (argument.length != 0u64 && argument_byte(argument, 0u64) == 58) {
            input = RunnerInput::DataCount;
        }
        if (host.bind(host.context, input, dataset, 0u64, cursor) == 0) { return false; }
        cursor += 1u64;
        dataset += 1u64;
    }
    u64 texture = 0u64;
    while (texture < shape.textures) {
        u64 elements = host.texture_elements(host.context, texture);
        u64 element = 0u64;
        while (element < elements) {
            if (host.bind(host.context, RunnerInput::Texture, texture, element, cursor) == 0) { return false; }
            cursor += 1u64;
            element += 1u64;
        }
        texture += 1u64;
    }
    return true;
}

bool bind_runner_values(address arguments, u64 first, u64 count, u64 uniforms, RunnerCommandHost host) on cpu
    requires nonzero(host.diagnostic) requires nonzero(host.named_error)
    requires nonzero(host.uniform_elements) requires nonzero(host.bind) {
    u64 cursor = first;
    if (cursor < count) {
        if (!is_token(argument_at(arguments, cursor), "--")) {
            command_message(host.context, host.diagnostic, "值参数前需要 --");
            return false;
        }
        cursor += 1u64;
    }
    u64 uniform = 0u64;
    while (uniform < uniforms) {
        u64 components = host.uniform_elements(host.context, uniform);
        u64 component = 0u64;
        while (component < components) {
            if (cursor == count) {
                host.named_error(host.context, RunnerDiagnostic::MissingValue, uniform);
                return false;
            }
            if (argument_at(arguments, cursor).text == 0u64) {
                host.named_error(host.context, RunnerDiagnostic::NonTextValue, uniform);
                return false;
            }
            if (host.bind(host.context, RunnerInput::Value, uniform, component, cursor) == 0) { return false; }
            cursor += 1u64;
            component += 1u64;
        }
        uniform += 1u64;
    }
    if (cursor < count) {
        command_message(host.context, host.diagnostic, "多余的值参数");
        return false;
    }
    return true;
}

void execute_runner(u64 datasets, u64 path, bool gpu, u32 timestamps, RunnerCommandHost host) on cpu
    requires nonzero(host.keep_output) requires nonzero(host.begin)
    requires nonzero(host.run_cpu) requires nonzero(host.run_gpu)
    requires nonzero(host.make_output_dir) requires nonzero(host.write_output) requires nonzero(host.finish) {
    u64 result_count = 0u64;
    u64 dataset = 0u64;
    while (dataset < datasets) {
        if (host.keep_output(host.context, dataset) != 0) { result_count += 1u64; }
        dataset += 1u64;
    }
    host.begin(host.context);
    if (gpu) {
        if (host.run_gpu(host.context, timestamps) == 0) { return; }
    } else if (host.run_cpu(host.context) == 0) { return; }
    if (host.make_output_dir(host.context, path) == 0) { return; }
    u64 output = 0u64;
    while (output < result_count) {
        if (host.write_output(host.context, path, output) == 0) { return; }
        output += 1u64;
    }
    host.finish(host.context);
}

extern "C" void run_runner_command(address arguments, u64 count, RunnerCommandHost host) on cpu
    requires nonzero(host.diagnostic) requires nonzero(host.help) requires nonzero(host.version)
    requires nonzero(host.compile) requires nonzero(host.named_error)
    requires nonzero(host.texture_elements) requires nonzero(host.uniform_elements)
    requires nonzero(host.bind) requires nonzero(host.keep_output) requires nonzero(host.begin)
    requires nonzero(host.run_cpu) requires nonzero(host.run_gpu)
    requires nonzero(host.make_output_dir) requires nonzero(host.write_output) requires nonzero(host.finish) {
    u64 first = 0u64;
    u32 timestamps = 0;
    if (count != 0u64) {
        CliArgument initial = argument_at(arguments, 0u64);
        if (count == 1u64 && is_token(initial, "--version")) {
            host.version(host.context);
            return;
        }
        if (is_token(initial, "--gpu-timestamps")) {
            timestamps = 1;
            first = 1u64;
        }
    }
    if (first == count) {
        command_message(host.context, host.help, "Blink runner
brun --version
brun [--gpu-timestamps] <cpu|gpu> <module.b> <program> <module-root> <output-directory> <binding.bldata|:count>... [texture.bltex...] [-- value...]");
        return;
    }
    CliArgument backend = argument_at(arguments, first);
    bool gpu = is_token(backend, "gpu");
    if (!gpu && !is_token(backend, "cpu")) {
        command_message(host.context, host.diagnostic, "执行设备只能为 cpu 或 gpu");
        return;
    }
    if (!gpu && timestamps != 0) {
        command_message(host.context, host.diagnostic, "--gpu-timestamps只用于gpu执行");
        return;
    }
    u64 module_index = first + 1u64;
    u64 name = first + 2u64;
    u64 root = first + 3u64;
    u64 output = first + 4u64;
    if (count <= module_index) {
        command_message(host.context, host.diagnostic, "缺少 .b 模块");
        return;
    }
    if (count <= name) {
        command_message(host.context, host.diagnostic, "缺少 program 名称");
        return;
    }
    if (argument_at(arguments, name).text == 0u64) {
        command_message(host.context, host.diagnostic, "program 名称不是UTF-8文本");
        return;
    }
    if (count <= root) {
        command_message(host.context, host.diagnostic, "缺少模块根目录");
        return;
    }
    if (count <= output) {
        command_message(host.context, host.diagnostic, "缺少输出目录");
        return;
    }
    RunnerProgram shape = RunnerProgram(0u64, 0u64, 0u64, 0u64);
    RunnerProgramStatus status = host.compile(host.context, module_index, root, name, address_of(shape));
    if (status == RunnerProgramStatus::Failed) { return; }
    if (status == RunnerProgramStatus::Missing) {
        host.named_error(host.context, RunnerDiagnostic::MissingProgram, name);
        return;
    }
    if (status == RunnerProgramStatus::Conditional) {
        host.named_error(host.context, RunnerDiagnostic::ConditionalProgram, name);
        return;
    }
    if (status == RunnerProgramStatus::NativeBindings) {
        command_message(host.context, host.diagnostic, "brun 文件入口接收普通值数据；加速结构和 GPU 引用通过原生 Bindings API 绑定");
        return;
    }
    // The output record is initialized by compile and only exposed on Ready.
    shape = unsafe_position<RunnerProgram>(address_of(shape));
    u64 files = output + 1u64;
    u64 values = files + shape.datasets + shape.texture_elements;
    if (count < values) {
        command_message(host.context, host.diagnostic, "每个 dataset 需要 .bldata／:元素数，每个 texture2d／texture3d 需要匹配维度的 .bltex 文件");
        return;
    }
    if (bind_runner_files(arguments, files, shape, host) && bind_runner_values(arguments, values, count, shape.uniforms, host)) {
        execute_runner(shape.datasets, output, gpu, timestamps, host);
    }
}

extern "C" void render_compile_error(CompileError error, u64 index, CompileDiagnosticHost host) on cpu
    requires nonzero(host.text) requires nonzero(host.argument) {
    if (error == CompileError::MissingResourceOperand) {
        host.argument(host.context, index);
        command_message(host.context, host.text, "缺少参数");
    } else if (error == CompileError::ResourceText) {
        command_message(host.context, host.text, "编译资源参数不是UTF-8文本");
    } else if (error == CompileError::DuplicateJobs) {
        command_message(host.context, host.text, "--jobs不能重复指定");
    } else if (error == CompileError::DuplicateCpus) {
        command_message(host.context, host.text, "--cpus不能重复指定");
    } else if (error == CompileError::DuplicateParameterLimit) {
        command_message(host.context, host.text, "--max-parameter-bytes不能重复指定");
    } else if (error == CompileError::EmptyNumber) {
        command_message(host.context, host.text, "cannot parse integer from empty string");
    } else if (error == CompileError::InvalidNumber) {
        command_message(host.context, host.text, "invalid digit found in string");
    } else if (error == CompileError::Overflow) {
        command_message(host.context, host.text, "number too large to fit in target type");
    } else if (error == CompileError::ZeroJobs) {
        command_message(host.context, host.text, "number would be zero for non-zero type");
    } else if (error == CompileError::CpuSyntax) {
        command_message(host.context, host.text, "CPU写为组:编号");
    } else if (error == CompileError::ResourceConflict) {
        command_message(host.context, host.text, "--jobs与--cpus选择一种编译资源声明");
    } else if (error == CompileError::InputsUsage) {
        command_message(host.context, host.text, "用法：bc inputs <compiled.obj|entry.blbi>");
    } else if (error == CompileError::CommandText) {
        command_message(host.context, host.text, "命令不是UTF-8文本");
    } else if (error == CompileError::MissingSource) {
        command_message(host.context, host.text, "缺少 .b 文件");
    } else if (error == CompileError::UnknownCommand) {
        command_message(host.context, host.text, "未知命令 ");
        host.argument(host.context, index);
        command_message(host.context, host.text, "；编译使用 bc -c，链接使用 blink");
    } else if (error == CompileError::MissingOptionOperand) {
        command_message(host.context, host.text, "编译选项缺少参数");
    } else if (error == CompileError::OptionText) {
        command_message(host.context, host.text, "编译选项不是UTF-8文本");
    } else if (error == CompileError::UnknownOption) {
        command_message(host.context, host.text, "未知编译选项 ");
        host.argument(host.context, index);
    } else if (error == CompileError::BudgetText) {
        command_message(host.context, host.text, "栈预算不是UTF-8文本");
    } else if (error == CompileError::EntryText) {
        command_message(host.context, host.text, "入口不是UTF-8文本");
    } else if (error == CompileError::InstanceText) {
        command_message(host.context, host.text, "实例不是UTF-8文本");
    } else if (error == CompileError::BudgetWithoutReport) {
        command_message(host.context, host.text, "--stack-budget需要--stack-report输出");
    } else if (error == CompileError::MissingOutput) {
        command_message(host.context, host.text, "缺少 -o 目标文件路径");
    } else if (error == CompileError::CodeUsage) {
        command_message(host.context, host.text, "usage: bc code <entry.blbi> [--observations <ranges.blcr>] [--source-range start:end] | bc code --image <deployment.blri> [--observations <ranges.blcr>] [--source-range start:end]");
    } else if (error == CompileError::ObjectCodeUsage) {
        command_message(host.context, host.text, "usage: bc code --object <compiled.obj> [--observations <ranges.blcf>] [--section number | --function exact-symbol] [--source-range start:end]");
    } else if (error == CompileError::IrUsage || error == CompileError::IrOption) {
        if (error == CompileError::IrOption) {
            command_message(host.context, host.text, "未知IR选项 ");
            host.argument(host.context, index);
            command_message(host.context, host.text, "；");
        }
        command_message(host.context, host.text, "用法：bc ir <module.b> [-I root] [--module | --program name | --entry name] [--function qualified-name | --stage index] [--import object|archive] [--instance name]");
    } else if (error == CompileError::IrModeRepeated) {
        command_message(host.context, host.text, "IR编译模式只能指定一次");
    } else if (error == CompileError::IrFunctionRepeated) {
        command_message(host.context, host.text, "--function不能重复指定");
    } else if (error == CompileError::IrStageRepeated) {
        command_message(host.context, host.text, "--stage不能重复指定");
    } else if (error == CompileError::IrFunctionMode) {
        command_message(host.context, host.text, "--function用于普通应用／模块，--stage用于--program");
    } else if (error == CompileError::IrStageMode) {
        command_message(host.context, host.text, "--stage需要--program");
    } else if (error == CompileError::IrInstanceMode) {
        command_message(host.context, host.text, "--instance用于模块；入口实例直接写在--entry／--program值中");
    } else if (error == CompileError::LayoutUsage || error == CompileError::LayoutOption) {
        if (error == CompileError::LayoutOption) {
            command_message(host.context, host.text, "未知布局选项 ");
            host.argument(host.context, index);
            command_message(host.context, host.text, "；");
        }
        command_message(host.context, host.text, "用法：bc layout <module.h|module.b> <type> [-I module-root] [--field path]");
    } else if (error == CompileError::X64Usage || error == CompileError::X64Option) {
        if (error == CompileError::X64Option) {
            command_message(host.context, host.text, "未知x64查询选项 ");
            host.argument(host.context, index);
            command_message(host.context, host.text, "；");
        }
        command_message(host.context, host.text, "用法：bc x64 <instruction-bytes> [--ip file-base-ip] [--offset bytes] [--length bytes]");
    } else if (error == CompileError::X64Repeated) {
        host.argument(host.context, index);
        command_message(host.context, host.text, "不能重复指定");
    } else if (error == CompileError::ImageUsage) {
        command_message(host.context, host.text, "用法：bc image <entry.blbi> -o <deployment.blri>");
    } else if (error == CompileError::SpirvUsage) {
        command_message(host.context, host.text, "usage: bc spirv <module.spv>");
    } else if (error == CompileError::X64RangeStart) {
        command_message(host.context, host.text, "指令范围起点超出文件");
    } else if (error == CompileError::X64RangeOverflow) {
        command_message(host.context, host.text, "指令范围溢出");
    } else if (error == CompileError::X64RangeOutside) {
        command_message(host.context, host.text, "指令范围超出文件");
    } else if (error == CompileError::BootstrapUsage) {
        command_message(host.context, host.text, "用法：bc bootstrap < request");
    }
}

extern "C" void write_compile_help(address context, cfn<void,address,address,u64> emit) on cpu
    requires nonzero(emit) {
    command_message(context, emit, "Blink compiler\nbc --version\nbc inputs <compiled.obj|entry.blbi>\nbc image <entry.blbi> -o <deployment.blri>\nbc code <entry.blbi> [--observations <ranges.blcr>]\nbc code --image <deployment.blri> [--observations <ranges.blcr>]\nbc code --object <compiled.obj> [--observations <ranges.blcf>] [--section number | --function exact-symbol]\nbc x64 <instruction-bytes> [--ip file-base-ip] [--offset bytes] [--length bytes]\nbc spirv <module.spv>\nbc ir <module.b> [-I root] [--module | --program name | --entry name] [--function qualified-name | --stage index] [--import object|archive] [--instance name]\nbc layout <module.h|module.b> <type> [-I module-root] [--field path]\nGlobal compile options before command: [--jobs N | --cpus group:number,...] [--max-parameter-bytes N]\nbc -c <module.b> -o <output.obj> [-I module-root] [--entry main | --program name | --module] [--import module.obj|library.lib] [--instance function<args>] [--stack-report report.txt [--stack-budget bytes]]\nbc check <module.b> [module-root] [program<args>]\nbc build <module.b> <output-directory> [module-root] [program<args>]\nLink separately: blink <input.obj> -o <output.exe|output.dll>\n");
}

enum ResourceOption:u32 { None=0; Jobs=1; Cpus=2; ParameterLimit=3; };

CompileError compile_number_error(NumberError error) on cpu {
    if (error == NumberError::Empty) { return CompileError::EmptyNumber; }
    if (error == NumberError::Invalid) { return CompileError::InvalidNumber; }
    if (error == NumberError::Overflow) { return CompileError::Overflow; }
    return CompileError::None;
}

ResourceOption resource_option(CliArgument argument) on cpu {
    if (is_token(argument, "--jobs")) { return ResourceOption::Jobs; }
    if (is_token(argument, "--cpus")) { return ResourceOption::Cpus; }
    if (is_token(argument, "--max-parameter-bytes")) { return ResourceOption::ParameterLimit; }
    return ResourceOption::None;
}

CompileError parse_cpus(CliArgument argument, OperandSink operands) on cpu
    requires nonzero(operands.processor) {
    u64 begin = 0u64;
    while (begin <= argument.length) {
        u64 end = begin;
        u64 colon = argument.length;
        while (end < argument.length) {
            u8 byte = argument_byte(argument, end);
            if (byte == 44) { break; }
            if (byte == 58 && colon == argument.length) { colon = end; }
            end += 1u64;
        }
        if (colon == argument.length) { return CompileError::CpuSyntax; }
        ParsedNumber group = unsigned_number<10>(argument.bytes, begin, colon, 65535u64);
        if (group.error != NumberError::None) { return compile_number_error(group.error); }
        ParsedNumber number = unsigned_number<10>(argument.bytes, colon + 1u64, end, 255u64);
        if (number.error != NumberError::None) { return compile_number_error(number.error); }
        operands.processor(operands.context, u16(group.value), u8(number.value));
        begin = end + 1u64;
    }
    return CompileError::None;
}

CompileCommand early_command(CliArgument argument) on cpu {
    if (is_token(argument, "inputs")) { return CompileCommand::Inputs; }
    if (is_token(argument, "x64")) { return CompileCommand::X64; }
    if (is_token(argument, "image")) { return CompileCommand::Image; }
    if (is_token(argument, "code")) { return CompileCommand::Code; }
    if (is_token(argument, "spirv")) { return CompileCommand::Spirv; }
    return CompileCommand::Unknown;
}

CompileCommand compiler_command(CliArgument argument) on cpu {
    if (is_token(argument, "layout")) { return CompileCommand::Layout; }
    if (is_token(argument, "ir")) { return CompileCommand::Ir; }
    if (is_token(argument, "-c")) { return CompileCommand::Object; }
    if (is_token(argument, "check")) { return CompileCommand::Check; }
    if (is_token(argument, "build")) { return CompileCommand::Build; }
    if (is_token(argument, "bootstrap")) { return CompileCommand::BootstrapBuild; }
    return CompileCommand::Unknown;
}

CompileCommandLine parse_object_options(address arguments, u64 count, OperandSink operands, CompileCommandLine line) on cpu
    requires nonzero(operands.import_path) requires nonzero(operands.instance_name) {
    CompileCommandLine result = line;
    u64 index = line.source_index + 1u64;
    while (index < count) {
        CliArgument option = argument_at(arguments, index);
        if (is_token(option, "--module")) {
            result.mode = EntryMode::Module;
            result.entry_index = count;
            index += 1u64;
            continue;
        }
        u64 operand = index + 1u64;
        result.error_index = index;
        if (operand == count) { result.error = CompileError::MissingOptionOperand; return result; }
        if (option.text == 0u64) { result.error = CompileError::OptionText; return result; }
        CliArgument argument = argument_at(arguments, operand);
        if (is_token(option, "-o")) { result.output_index = operand; }
        else if (is_token(option, "-I")) { result.root_index = operand; }
        else if (is_token(option, "--stack-report")) { result.report_index = operand; }
        else if (is_token(option, "--stack-budget")) {
            if (argument.text == 0u64) { result.error = CompileError::BudgetText; return result; }
            ParsedNumber budget = unsigned_number<10>(argument.bytes, 0u64, argument.length, 18446744073709551615u64);
            if (budget.error != NumberError::None) { result.error = compile_number_error(budget.error); return result; }
            result.budget = budget.value;
            result.has_budget = 1u64;
        } else if (is_token(option, "--entry") || is_token(option, "--program")) {
            if (argument.text == 0u64) { result.error = CompileError::EntryText; return result; }
            if (is_token(option, "--program")) {
                if (result.mode != EntryMode::Module) {
                    result.mode = EntryMode::Program;
                    result.entry_index = operand;
                }
            } else if (result.mode == EntryMode::Application) {
                result.entry_index = operand;
            }
        } else if (is_token(option, "--import")) {
            operands.import_path(operands.context,operand);
        } else if (is_token(option, "--instance")) {
            if (argument.text == 0u64) { result.error = CompileError::InstanceText; return result; }
            operands.instance_name(operands.context,operand);
        } else {
            result.error = CompileError::UnknownOption;
            return result;
        }
        index += 2u64;
    }
    if (result.has_budget != 0u64 && result.report_index == count) { result.error = CompileError::BudgetWithoutReport; }
    else if (result.output_index == count) { result.error = CompileError::MissingOutput; }
    return result;
}

CompileCommandLine parse_compile_arguments(address arguments, u64 count, OperandSink operands, u32 inherited) on cpu
    requires nonzero(operands.import_path) requires nonzero(operands.instance_name) requires nonzero(operands.processor) {
    CompileCommandLine result = CompileCommandLine(
        CompileCommand::Unknown, CompileError::None, CompileError::None, 0,
        0u64, count, count, count, count, count, count, 0u64, 0u64, EntryMode::Application, CompilerResources::Available, 0u64, 0u64);
    if (count == 0u64) { result.command = CompileCommand::Help; return result; }
    CliArgument first = argument_at(arguments, 0u64);
    if (count == 1u64 && is_token(first, "--version")) { result.command = CompileCommand::Version; return result; }
    result.command = early_command(first);
    if (result.command != CompileCommand::Unknown) {
        if (result.command == CompileCommand::Inputs || result.command == CompileCommand::Spirv) {
            if (count == 2u64) { result.source_index = 1u64; }
            else {
                result.error = result.command == CompileCommand::Inputs ? CompileError::InputsUsage : CompileError::SpirvUsage;
            }
        } else if (result.command == CompileCommand::Image) {
            if (count != 4u64 || !is_token(argument_at(arguments, 2u64), "-o")) {
                result.error = CompileError::ImageUsage;
            } else {
                result.source_index = 1u64;
                result.output_index = 3u64;
            }
        }
        return result;
    }

    bool has_cpus = false;
    u64 index = 0u64;
    while (index < count) {
        ResourceOption option = resource_option(argument_at(arguments, index));
        if (option == ResourceOption::None) { break; }
        result.error_index = index;
        u64 operand = index + 1u64;
        if (operand == count) { result.prefix_error = CompileError::MissingResourceOperand; return result; }
        CliArgument argument = argument_at(arguments, operand);
        if (argument.text == 0u64) { result.prefix_error = CompileError::ResourceText; return result; }
        if (option == ResourceOption::Jobs) {
            if (result.jobs != 0u64) { result.prefix_error = CompileError::DuplicateJobs; return result; }
            ParsedNumber jobs = unsigned_number<10>(argument.bytes, 0u64, argument.length, 18446744073709551615u64);
            if (jobs.error != NumberError::None) { result.prefix_error = compile_number_error(jobs.error); return result; }
            if (jobs.value == 0u64) { result.prefix_error = CompileError::ZeroJobs; return result; }
            result.jobs = jobs.value;
        } else if (option == ResourceOption::Cpus) {
            if (has_cpus) { result.prefix_error = CompileError::DuplicateCpus; return result; }
            result.prefix_error = parse_cpus(argument, operands);
            if (result.prefix_error != CompileError::None) { return result; }
            has_cpus = true;
        } else {
            if (result.has_parameter_limit != 0u64) { result.prefix_error = CompileError::DuplicateParameterLimit; return result; }
            ParsedNumber maximum = unsigned_number<10>(argument.bytes, 0u64, argument.length, 4294967295u64);
            if (maximum.error != NumberError::None) { result.prefix_error = compile_number_error(maximum.error); return result; }
            result.max_parameter_bytes = u32(maximum.value);
            result.has_parameter_limit = 1u64;
        }
        index += 2u64;
    }
    if (result.jobs != 0u64 && has_cpus) { result.prefix_error = CompileError::ResourceConflict; return result; }
    if (inherited != 0) { result.resources = CompilerResources::Inherited; }
    else if (has_cpus) { result.resources = CompilerResources::Processors; }
    else if (result.jobs != 0u64) { result.resources = CompilerResources::Workers; }
    result.command_index = index;
    if (index == count) { result.command = CompileCommand::Help; return result; }
    CliArgument command = argument_at(arguments, index);
    if (is_token(command, "--help")) { result.command = CompileCommand::Help; return result; }
    if (command.text == 0u64) { result.error = CompileError::CommandText; return result; }
    result.command = compiler_command(command);
    if (result.command == CompileCommand::Layout || result.command == CompileCommand::Ir) { return result; }
    if (result.command == CompileCommand::BootstrapBuild) {
        if (index + 1u64 != count) { result.error = CompileError::BootstrapUsage; }
        return result;
    }
    if (index + 1u64 == count) { result.command = CompileCommand::Unknown; result.error = CompileError::MissingSource; return result; }
    result.source_index = index + 1u64;
    if (result.command == CompileCommand::Object) { return parse_object_options(arguments, count, operands, result); }
    if (result.command == CompileCommand::Unknown) { result.error = CompileError::UnknownCommand; result.error_index = index; return result; }

    u64 root = index + 2u64;
    if (result.command == CompileCommand::Build && root < count) {
        result.output_index = root;
        root += 1u64;
    }
    if (root < count) { result.root_index = root; }
    if (root + 1u64 < count) {
        result.entry_index = root + 1u64;
        if (argument_at(arguments, result.entry_index).text == 0u64) { result.error = CompileError::EntryText; }
    }
    return result;
}

ImageExportPath artifact_path(address arguments,address paths,u64 index) on cpu {
    let row = argument_at(arguments,index);
    let wide = unsafe_position<CommandLineSpan>(unsafe_address(address_bits(paths) + index * size_of<CommandLineSpan>()));
    return ImageExportPath(OutputDirectory(wide.data,u64(wide.length)),EncodedBytes(row.bytes,row.length),row.text!=0u64);
}

void run_artifact_command(address arguments,address paths,CompileCommandLine line,CompileDispatchHost host) on cpu
    requires nonzero(host.inputs) requires nonzero(host.image) requires nonzero(host.spirv)
    requires nonzero(host.artifact_read_error) requires nonzero(host.append_artifact_report) {
    let source = artifact_path(arguments,paths,line.source_index);
    let path = source.native_path;
    if (line.command == CompileCommand::Spirv) {
        let result = bootstrap.spirv_file::read_path(path.data,path.length);
        if (result.open_status != 0 || result.read_error.kind != 0) {
            host.artifact_read_error(host.context,result.open_status,result.read_error.kind,result.read_error.native_code);
        } else {
            host.spirv(host.context,SpirvByteEncoding(result.report,result.partial_word));
        }
        return;
    }
    let file = read_host_file(path.data,path.length);
    let bytes = file.bytes;
    if (file.open_status != 0 || bytes.error.kind != 0) {
        host.artifact_read_error(host.context,file.open_status,bytes.error.kind,bytes.error.native_code);
    } else {
        let artifact = EncodedBytes(bytes.data,bytes.length);
        if (line.command == CompileCommand::Inputs) {
            let input = read_artifact_input(ReadBytes(bytes.data,bytes.length));
            array<u64,4> digest = array<u64,4>(0u64,0u64,0u64,0u64);
            address fingerprint = address_of(digest[0]);
            if (input.record.present != 0u64) { sha256(bytes.data,bytes.length,fingerprint); }
            host.inputs(host.context,artifact,input,fingerprint);
        } else {
            let target = artifact_path(arguments,paths,line.output_index);
            let result = export_execution_image(artifact,source,target,ArtifactSink(host.context,host.append_artifact_report));
            host.image(host.context,result);
        }
    }
    if (bytes.data != address()) { release_source(bytes.data); }
}

extern "C" void run_compile_command(address arguments,address paths,u64 count, OperandSink operands, u32 inherited,
    CompileDispatchHost host) on cpu
    requires nonzero(operands.import_path) requires nonzero(operands.instance_name) requires nonzero(operands.processor)
    requires nonzero(host.diagnostic) requires nonzero(host.version) requires nonzero(host.help)
    requires nonzero(host.inputs) requires nonzero(host.raw_query) requires nonzero(host.image)
    requires nonzero(host.artifact_read_error) requires nonzero(host.append_artifact_report)
    requires nonzero(host.spirv) requires nonzero(host.with_compiler)
    requires nonzero(host.typed_query) requires nonzero(host.object) requires nonzero(host.program_command)
    requires nonzero(host.bootstrap_build) {
    CompileCommandLine line = parse_compile_arguments(arguments, count, operands, inherited);
    if (line.prefix_error != CompileError::None) {
        host.diagnostic(host.context, line.prefix_error, line.error_index);
        return;
    }

    CompileCommand command = line.command;
    if (command == CompileCommand::Version) {
        host.version(host.context);
    } else if (command == CompileCommand::Help) {
        host.help(host.context);
    } else if (command == CompileCommand::X64 || command == CompileCommand::Code) {
        host.raw_query(host.context,command);
    } else if (command == CompileCommand::Inputs || command == CompileCommand::Image || command == CompileCommand::Spirv) {
        if (line.error != CompileError::None) {
            host.diagnostic(host.context, line.error, line.error_index);
        } else {
            run_artifact_command(arguments,paths,line,host);
        }
    } else {
        cfn<void,address,address,address> action = host.program_command;
        if (command == CompileCommand::Layout || command == CompileCommand::Ir) { action = host.typed_query; }
        else if (command == CompileCommand::Object) { action = host.object; }
        else if (command == CompileCommand::BootstrapBuild) { action = host.bootstrap_build; }
        host.with_compiler(host.context, address_of(line), action);
    }
}

struct BootstrapReader { address data; u64 remaining; bool valid; };

BootstrapBytes bootstrap_take<const WIDTH:u32>(inout BootstrapReader reader,u64 count) on cpu {
    if (count > reader.remaining / u64(WIDTH)) {
        reader.valid = false;
        return BootstrapBytes(address(),0u64);
    }
    u64 bytes = count * u64(WIDTH);
    BootstrapBytes result = BootstrapBytes(reader.data,bytes);
    reader.data = unsafe_address(address_bits(reader.data) + bytes);
    reader.remaining -= bytes;
    return result;
}

u64 bootstrap_number(inout BootstrapReader reader) on cpu {
    BootstrapBytes field = bootstrap_take<8>(reader,1u64);
    if (!reader.valid) { return 0u64; }
    u64 result = 0u64;
    u64 at = field.count;
    while (at != 0u64) {
        at -= 1u64;
        u8 byte = unsafe_position<u8>(unsafe_address(address_bits(field.data) + at));
        result = (result << 8u64) | u64(byte);
    }
    return result;
}

BootstrapBytes bootstrap_field<const WIDTH:u32>(inout BootstrapReader reader) on cpu {
    u64 count = bootstrap_number(reader);
    return bootstrap_take<WIDTH>(reader,count);
}

// Counts and member indices are little-endian u64. Paths contain Windows
// UTF-16 code units and instance fields contain UTF-8 bytes.
extern "C" BootstrapPlanResult read_bootstrap_plan(BootstrapBytes bytes,BootstrapPlanHost host) on cpu
    requires nonzero(host.module) requires nonzero(host.instance) requires nonzero(host.archive) {
    BootstrapReader reader = BootstrapReader(bytes.data,bytes.count,true);
    u64 units = bootstrap_number(reader);
    u64 archives = bootstrap_number(reader);
    u64 unit = 0u64;
    while (unit < units) {
        BootstrapBytes source = bootstrap_field<2>(reader);
        BootstrapBytes root = bootstrap_field<2>(reader);
        BootstrapBytes output = bootstrap_field<2>(reader);
        BootstrapBytes dependencies = bootstrap_field<8>(reader);
        u64 instances = bootstrap_number(reader);
        if (!reader.valid) { return BootstrapPlanResult::Invalid; }
        host.module(host.context,source,root,output,dependencies);
        u64 instance = 0u64;
        while (instance < instances) {
            BootstrapBytes name = bootstrap_field<1>(reader);
            if (!reader.valid) { return BootstrapPlanResult::Invalid; }
            if (host.instance(host.context,name)==0) { return BootstrapPlanResult::Instance; }
            instance += 1u64;
        }
        unit += 1u64;
    }
    u64 archive = 0u64;
    while (archive < archives) {
        BootstrapBytes output = bootstrap_field<2>(reader);
        BootstrapBytes members = bootstrap_field<8>(reader);
        if (!reader.valid) { return BootstrapPlanResult::Invalid; }
        host.archive(host.context,output,members);
        archive += 1u64;
    }
    return reader.valid && reader.remaining == 0u64 ? BootstrapPlanResult::Complete : BootstrapPlanResult::Invalid;
}

extern "C" void run_program_command(CompileCommand command, u64 arguments, u64 entry, u64 output, ProgramCommandHost host) on cpu
    requires nonzero(host.compile) requires nonzero(host.report_generics) requires nonzero(host.describe)
    requires nonzero(host.output_directory) requires nonzero(host.output_error) requires nonzero(host.export_program) requires nonzero(host.report_library) {
    bool build = command == CompileCommand::Build;
    ProgramRequest request = entry < arguments ? ProgramRequest::Entry : (build ? ProgramRequest::All : ProgramRequest::Check);
    ProgramResults programs = host.compile(host.context, request, entry);
    if (programs.success == 0) { return; }
    if (programs.generics != 0 && host.report_generics(host.context) == 0) { return; }
    u64 index = 0u64;
    while (index < programs.count) {
        if (host.describe(host.context, index, build ? 1 : 0) == 0) { return; }
        index += 1u64;
    }
    if (build) {
        OutputDirectory directory = host.output_directory(host.context,output);
        if (directory.data == address()) { return; }
        u32 status = prepare_export_directory(directory);
        if (status != 0) {
            host.output_error(host.context,1,status);
            return;
        }
        index = 0u64;
        while (index < programs.count) {
            if (host.export_program(host.context,directory,index) == 0) { return; }
            index += 1u64;
        }
    } else if (programs.count == 0u64) {
        host.report_library(host.context);
    }
}

CodeCommandLine parse_code_arguments(address arguments, u64 count) on cpu {
    CodeCommandLine line = CodeCommandLine(
        CodeInput::Entry, CodeQuery::Code, CompileError::CodeUsage, CodeSelector::Sections,
        1u64, count, 0u64, 0u64, 0u64);
    if (count <= 1u64) { return line; }
    CliArgument input = argument_at(arguments, 1u64);
    if (is_token(input, "--object")) {
        line.input = CodeInput::Object;
        line.error = CompileError::ObjectCodeUsage;
        line.source_index = 2u64;
    } else if (is_token(input, "--image")) {
        line.input = CodeInput::Image;
        line.source_index = 2u64;
    }
    if (line.source_index == count) { return line; }

    u64 index = line.source_index + 1u64;
    while (index < count) {
        u64 operand = index + 1u64;
        if (operand == count) { return line; }
        CliArgument option = argument_at(arguments, index);
        CliArgument value = argument_at(arguments, operand);
        if (is_token(option, "--observations") && line.observations_index == count) {
            line.observations_index = operand;
        } else if (is_token(option, "--source-range") && line.query == CodeQuery::Code) {
            if (value.text == 0u64) { return line; }
            u64 colon = 0u64;
            while (colon < value.length) {
                if (argument_byte(value, colon) == 58) { break; }
                colon += 1u64;
            }
            if (colon == value.length) { return line; }
            ParsedNumber start = unsigned_number<10>(value.bytes, 0u64, colon, 18446744073709551615u64);
            if (start.error != NumberError::None) {
                line.error = compile_number_error(start.error);
                return line;
            }
            ParsedNumber end = unsigned_number<10>(value.bytes, colon + 1u64, value.length, 18446744073709551615u64);
            if (end.error != NumberError::None) {
                line.error = compile_number_error(end.error);
                return line;
            }
            line.range_start = start.value;
            line.range_end = end.value;
            line.query = CodeQuery::Source;
        } else if (line.input == CodeInput::Object && line.selector == CodeSelector::Sections) {
            if (value.text == 0u64) { return line; }
            if (is_token(option, "--section")) {
                ParsedNumber section = unsigned_number<10>(value.bytes, 0u64, value.length, 18446744073709551615u64);
                if (section.error != NumberError::None) {
                    line.error = compile_number_error(section.error);
                    return line;
                }
                line.selected = section.value;
                line.selector = CodeSelector::Section;
            } else if (is_token(option, "--function")) {
                line.selected = operand;
                line.selector = CodeSelector::Function;
            } else {
                return line;
            }
        } else {
            return line;
        }
        index += 2u64;
    }
    line.error = CompileError::None;
    return line;
}

IrCommandLine parse_ir_arguments(address arguments, u64 count, OperandSink operands) on cpu
    requires nonzero(operands.import_path) requires nonzero(operands.instance_name) {
    IrCommandLine line = IrCommandLine(
        EntryMode::Module, CompileError::None, count, count, count, count, 0u64, 0u64, 0u64, 0u64);
    bool explicit_mode = false;
    bool has_instances = false;
    u64 index = 2u64;
    while (index < count) {
        CliArgument option = argument_at(arguments, index);
        if (is_token(option, "--module")) {
            if (explicit_mode) { line.error = CompileError::IrModeRepeated; return line; }
            explicit_mode = true;
            index += 1u64;
            continue;
        }

        u64 operand = index + 1u64;
        if (operand == count || option.text == 0u64) { line.error = CompileError::IrUsage; return line; }
        CliArgument value = argument_at(arguments, operand);
        if (is_token(option, "-I")) {
            line.root_index = operand;
        } else if (is_token(option, "--entry") || is_token(option, "--program")) {
            if (value.text == 0u64) { line.error = CompileError::IrUsage; return line; }
            if (explicit_mode) { line.error = CompileError::IrModeRepeated; return line; }
            explicit_mode = true;
            line.mode = is_token(option, "--entry") ? EntryMode::Application : EntryMode::Program;
            line.entry_index = operand;
        } else if (is_token(option, "--function")) {
            if (value.text == 0u64) { line.error = CompileError::IrUsage; return line; }
            if (line.function_index != count) { line.error = CompileError::IrFunctionRepeated; return line; }
            line.function_index = operand;
        } else if (is_token(option, "--stage")) {
            if (value.text == 0u64) { line.error = CompileError::IrUsage; return line; }
            ParsedNumber stage = unsigned_number<10>(value.bytes, 0u64, value.length, 18446744073709551615u64);
            if (stage.error != NumberError::None) {
                line.error = compile_number_error(stage.error);
                return line;
            }
            if (line.has_stage != 0u64) { line.error = CompileError::IrStageRepeated; return line; }
            line.stage = stage.value;
            line.has_stage = 1u64;
        } else if (is_token(option, "--import")) {
            operands.import_path(operands.context,operand);
            line.imports += 1u64;
        } else if (is_token(option, "--instance")) {
            if (value.text == 0u64) { line.error = CompileError::IrUsage; return line; }
            operands.instance_name(operands.context,operand);
            line.instances += 1u64;
            has_instances = true;
        } else {
            line.error = CompileError::IrOption;
            line.error_index = index;
            return line;
        }
        index += 2u64;
    }
    if (line.function_index != count && (line.has_stage != 0u64 || line.mode == EntryMode::Program)) {
        line.error = CompileError::IrFunctionMode;
    } else if (line.has_stage != 0u64 && line.mode != EntryMode::Program) {
        line.error = CompileError::IrStageMode;
    } else if (has_instances && line.mode != EntryMode::Module) {
        line.error = CompileError::IrInstanceMode;
    }
    return line;
}

LayoutCommandLine parse_layout_arguments(address arguments, u64 count) on cpu {
    LayoutCommandLine line = LayoutCommandLine(CompileError::LayoutUsage, count, count, count);
    if (count == 2u64 || argument_at(arguments, 2u64).text == 0u64) { return line; }
    u64 index = 3u64;
    while (index < count) {
        u64 operand = index + 1u64;
        if (operand == count) { return line; }
        CliArgument option = argument_at(arguments, index);
        if (option.text == 0u64) { return line; }
        if (is_token(option, "-I")) {
            line.root_index = operand;
        } else if (is_token(option, "--field")) {
            if (argument_at(arguments, operand).text == 0u64) { return line; }
            line.field_index = operand;
        } else {
            line.error = CompileError::LayoutOption;
            line.error_index = index;
            return line;
        }
        index += 2u64;
    }
    line.error = CompileError::None;
    return line;
}

X64CommandLine parse_x64_arguments(address arguments, u64 count) on cpu {
    X64CommandLine line = X64CommandLine(CompileError::X64Usage, count, 0u64, 0u64, 0u64, 0u64);
    bool has_ip = false;
    bool has_offset = false;
    u64 index = 2u64;
    while (index < count) {
        u64 operand = index + 1u64;
        if (operand == count) { return line; }
        CliArgument option = argument_at(arguments, index);
        if (option.text == 0u64) { return line; }
        bool ip = is_token(option, "--ip");
        bool offset = is_token(option, "--offset");
        bool length = is_token(option, "--length");
        line.error_index = index;
        if (!ip && !offset && !length) {
            line.error = CompileError::X64Option;
            return line;
        }
        CliArgument value = argument_at(arguments, operand);
        if (value.text == 0u64) { return line; }
        bool hex = value.length >= 2u64 && argument_byte(value, 0u64) == 48 && argument_byte(value, 1u64) == 120;
        ParsedNumber number = hex ? unsigned_number<16>(value.bytes, 2u64, value.length, 18446744073709551615u64) :
            unsigned_number<10>(value.bytes, 0u64, value.length, 18446744073709551615u64);
        if (number.error != NumberError::None) {
            line.error = compile_number_error(number.error);
            return line;
        }
        if ((ip && has_ip) || (offset && has_offset) || (length && line.has_length != 0u64)) {
            line.error = CompileError::X64Repeated;
            return line;
        }
        if (ip) {
            line.ip = number.value;
            has_ip = true;
        } else if (offset) {
            line.offset = number.value;
            has_offset = true;
        } else {
            line.length = number.value;
            line.has_length = 1u64;
        }
        index += 2u64;
    }
    line.error = CompileError::None;
    return line;
}

X64Range resolve_x64_range(X64CommandLine line, u64 file_size) on cpu {
    u64 end = file_size;
    if (line.has_length == 0u64) {
        if (line.offset > file_size) {
            return X64Range(0u64, 0u64, CompileError::X64RangeStart);
        }
    } else {
        end = line.offset + line.length;
        if (end < line.offset) {
            return X64Range(0u64, 0u64, CompileError::X64RangeOverflow);
        }
        if (end > file_size) {
            return X64Range(0u64, 0u64, CompileError::X64RangeOutside);
        }
    }
    return X64Range(end, line.ip + line.offset, CompileError::None);
}

void query_literal<const N:u32>(ArtifactSink sink,read array<u8,N> text) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(text[0]),u64(N));
}
void query_raw(ArtifactSink sink,EncodedBytes text) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,text.data,text.length);
}
void query_text(ArtifactSink sink,CliArgument text) on cpu requires nonzero(sink.append) {
    json_string(sink,EncodedBytes(text.bytes,text.length));
}
void query_optional(ArtifactSink sink,address args,u64 count,u64 index) on cpu requires nonzero(sink.append) {
    if(index==count){query_literal(sink,"null");}
    else{query_text(sink,argument_at(args,index));}
}
void query_path_text(ArtifactSink sink,QueryPathView value) on cpu requires nonzero(sink.append) {
    if(value.text==0){query_literal(sink,"null");}
    else{json_string(sink,value.data);}
}
void query_paths(ArtifactSink sink,QueryPathView source,QueryPathView root) on cpu requires nonzero(sink.append) {
    query_literal(sink,"\"source_path\":");
    query_path_text(sink,source);
    query_literal(sink,",\"source_path_encoded_bytes\":");
    json_hex(sink,source.data);
    query_literal(sink,",\"module_root\":");
    query_path_text(sink,root);
    query_literal(sink,",\"module_root_encoded_bytes\":");
    json_hex(sink,root.data);
}
void query_ip(ArtifactSink sink,u64 ip) on cpu requires nonzero(sink.append) {
    array<u8,16> digits;
    for(i in 0..16){
        u8 digit=u8((ip>>u64(60-i*4))&15u64);
        digits[i]=digit<10 ? digit+u8(48) : digit+u8(87);
    }
    query_literal(sink,"\"0x");
    sink.append(sink.context,address_of(digits[0]),16u64);
    query_literal(sink,"\"");
}
void code_query(address args,u64 count,QueryHost host) on cpu
    requires nonzero(host.sink.append) requires nonzero(host.diagnostic)
    requires nonzero(host.read) requires nonzero(host.code) {
    CodeCommandLine line=parse_code_arguments(args,count);
    if(line.error!=CompileError::None){host.diagnostic(host.context,line.error,line.source_index);return;}
    if(line.input==CodeInput::Object && host.read(host.context,QueryFile::Input,line.source_index).ready==0){return;}
    bool observed=line.observations_index!=count;
    if(observed && host.read(host.context,QueryFile::Observations,line.observations_index).ready==0){return;}
    bool source=line.query==CodeQuery::Source;
    CodeOperation operation;
    if(line.input==CodeInput::Image){
        if(host.read(host.context,QueryFile::Input,line.source_index).ready==0){return;}
        operation=source ? CodeOperation::ImageSource : CodeOperation::ImageCode;
    }else if(line.input==CodeInput::Object){
        operation=source ? CodeOperation::ObjectSource : (observed ? CodeOperation::ObjectObservedCode : CodeOperation::ObjectCode);
    }else{
        operation=source ? CodeOperation::EntrySource : CodeOperation::EntryCode;
    }
    QueryValue value=host.code(host.context,CodeRequest(operation,line.selector,line.source_index,line.selected,line.range_start,line.range_end));
    if(value.ready==0){return;}
    query_raw(host.sink,value.json);
    query_literal(host.sink,"\n");
}
void x64_query(address args,u64 count,QueryHost host) on cpu
    requires nonzero(host.sink.append) requires nonzero(host.diagnostic) requires nonzero(host.resolve)
    requires nonzero(host.read) requires nonzero(host.path) requires nonzero(host.x64) {
    if(count<2u64){host.diagnostic(host.context,CompileError::X64Usage,0u64);return;}
    if(host.resolve(host.context,QueryPathKind::Source,1u64)==0){return;}
    X64CommandLine line=parse_x64_arguments(args,count);
    if(line.error!=CompileError::None){host.diagnostic(host.context,line.error,line.error_index);return;}
    QueryRead bytes=host.read(host.context,QueryFile::Resolved,0u64);
    if(bytes.ready==0){return;}
    X64Range range=resolve_x64_range(line,bytes.length);
    if(range.error!=CompileError::None){host.diagnostic(host.context,range.error,line.error_index);return;}
    QueryValue value=host.x64(host.context,line.offset,range.end,range.start_ip);
    if(value.ready==0){return;}
    ArtifactSink sink=host.sink;
    QueryPathView path=host.path(host.context,QueryPathKind::Source,0u64);
    query_literal(sink,"{\"kind\":\"x64_query\",\"source_path\":");
    query_path_text(sink,path);
    query_literal(sink,",\"source_path_encoded_bytes\":");
    json_hex(sink,path.data);
    query_literal(sink,",\"file_base_ip\":");
    query_ip(sink,line.ip);
    query_literal(sink,",\"offset_bytes\":");
    decimal(sink,line.offset);
    query_literal(sink,",\"length_bytes\":");
    decimal(sink,range.end-line.offset);
    query_literal(sink,",\"decode\":");
    query_raw(sink,value.json);
    query_literal(sink,"}\n");
}
void layout_query(address args,u64 count,QueryHost host) on cpu
    requires nonzero(host.sink.append) requires nonzero(host.diagnostic) requires nonzero(host.resolve)
    requires nonzero(host.path) requires nonzero(host.layout) {
    if(count<2u64){host.diagnostic(host.context,CompileError::LayoutUsage,0u64);return;}
    if(host.resolve(host.context,QueryPathKind::Source,1u64)==0){return;}
    LayoutCommandLine line=parse_layout_arguments(args,count);
    if(line.error!=CompileError::None){host.diagnostic(host.context,line.error,line.error_index);return;}
    if(host.resolve(host.context,QueryPathKind::Root,line.root_index)==0){return;}
    QueryValue value=host.layout(host.context,2u64,line.field_index,count);
    if(value.ready==0){return;}
    ArtifactSink sink=host.sink;
    query_literal(sink,"{\"kind\":\"type_layout\",\"phase\":\"checked_type\",");
    query_paths(sink,host.path(host.context,QueryPathKind::Source,0u64),host.path(host.context,QueryPathKind::Root,0u64));
    query_literal(sink,",\"request\":");
    query_text(sink,argument_at(args,2u64));
    query_literal(sink,",\"root_type\":");
    json_string(sink,value.name);
    query_literal(sink,",\"field\":");
    query_optional(sink,args,count,line.field_index);
    query_literal(sink,",\"offset_bytes\":");
    decimal(sink,value.offset);
    query_literal(sink,",\"layout\":");
    query_raw(sink,value.json);
    query_literal(sink," }\n");
}
void ir_query(address args,u64 count,OperandSink operands,QueryHost host) on cpu
    requires nonzero(operands.import_path) requires nonzero(operands.instance_name)
    requires nonzero(host.sink.append) requires nonzero(host.diagnostic) requires nonzero(host.resolve)
    requires nonzero(host.path) requires nonzero(host.instance) requires nonzero(host.import_interface) requires nonzero(host.ir) {
    if(count<2u64){host.diagnostic(host.context,CompileError::IrUsage,0u64);return;}
    if(host.resolve(host.context,QueryPathKind::Source,1u64)==0){return;}
    IrCommandLine line=parse_ir_arguments(args,count,operands);
    u64 index=0u64;
    // Canonicalize imports observed before a later syntax error.
    while(index<line.imports){
        if(host.resolve(host.context,QueryPathKind::Import,index)==0){return;}
        index+=1u64;
    }
    if(line.error!=CompileError::None){host.diagnostic(host.context,line.error,line.error_index);return;}
    if(host.resolve(host.context,QueryPathKind::Root,line.root_index)==0){return;}
    index=0u64;
    while(index<line.imports){
        if(host.import_interface(host.context,index)==0){return;}
        index+=1u64;
    }
    QueryValue value=host.ir(host.context,IrSelection(line.mode,count,line.entry_index,line.function_index,line.stage,line.has_stage));
    if(value.ready==0){return;}
    ArtifactSink sink=host.sink;
    query_literal(sink,"{\"kind\":\"ir_query\",\"phase\":");
    if(line.mode==EntryMode::Application){query_literal(sink,"\"finalized_application_ir\",");}
    else if(line.mode==EntryMode::Program){query_literal(sink,"\"optimized_program_ir\",");}
    else{query_literal(sink,"\"finalized_module_ir\",");}
    query_paths(sink,host.path(host.context,QueryPathKind::Source,0u64),host.path(host.context,QueryPathKind::Root,0u64));
    query_literal(sink,",\"mode\":");
    if(line.mode==EntryMode::Application){query_literal(sink,"\"application\"");}
    else if(line.mode==EntryMode::Program){query_literal(sink,"\"program\"");}
    else{query_literal(sink,"\"module\"");}
    query_literal(sink,",\"entry\":");
    if(line.entry_index==count || argument_at(args,line.entry_index).length==0u64){query_literal(sink,"null");}
    else{query_text(sink,argument_at(args,line.entry_index));}
    query_literal(sink,",\"function\":");
    query_optional(sink,args,count,line.function_index);
    query_literal(sink,",\"stage\":");
    if(line.has_stage==0u64){query_literal(sink,"null");}
    else{decimal(sink,line.stage);}
    query_literal(sink,",\"imports\":[");
    index=0u64;
    while(index<line.imports){
        if(index!=0u64){query_literal(sink,",");}
        query_path_text(sink,host.path(host.context,QueryPathKind::Import,index));
        index+=1u64;
    }
    query_literal(sink,"],\"imports_encoded_bytes\":[");
    index=0u64;
    while(index<line.imports){
        if(index!=0u64){query_literal(sink,",");}
        json_hex(sink,host.path(host.context,QueryPathKind::Import,index).data);
        index+=1u64;
    }
    query_literal(sink,"],\"instances\":[");
    index=0u64;
    while(index<line.instances){
        if(index!=0u64){query_literal(sink,",");}
        json_string(sink,host.instance(host.context,index));
        index+=1u64;
    }
    query_literal(sink,"],\"ir\":");
    query_raw(sink,value.json);
    query_literal(sink,"}\n");
}

extern "C" void run_observation_query(CompileCommand command,address arguments,u64 count,OperandSink operands,QueryHost host) on cpu
    requires nonzero(operands.import_path) requires nonzero(operands.instance_name)
    requires nonzero(host.sink.append) requires nonzero(host.diagnostic)
    requires nonzero(host.resolve) requires nonzero(host.read) requires nonzero(host.path)
    requires nonzero(host.instance) requires nonzero(host.import_interface)
    requires nonzero(host.code) requires nonzero(host.ir) requires nonzero(host.layout) requires nonzero(host.x64) {
    if(command==CompileCommand::Code){code_query(arguments,count,host);}
    else if(command==CompileCommand::X64){x64_query(arguments,count,host);}
    else if(command==CompileCommand::Layout){layout_query(arguments,count,host);}
    else{ir_query(arguments,count,operands,host);}
}

struct MsvcWriter { address data; u64 units; };

void msvc_unit(inout MsvcWriter writer, u16 value) on cpu {
    unsafe_position<u16>(unsafe_address(address_bits(writer.data) + writer.units * 2u64)) = value;
    writer.units += 1u64;
}

void msvc_ascii<const N:u32 in {4,5,6,7,8,9,12,18}>(inout MsvcWriter writer, read array<u8,N> text) on cpu {
    u32 index = 0;
    while (index < N) {
        msvc_unit(writer, u16(text[index]));
        index += 1;
    }
}

void msvc_flag<const N:u32 in {4,6,7,8,9,12,18}>(inout MsvcWriter writer, read array<u8,N> flag) on cpu {
    msvc_ascii(writer, flag);
    msvc_unit(writer, u16(0));
}

void msvc_wide(inout MsvcWriter writer, MsvcWide span) on cpu {
    u64 index = 0u64;
    while (index < span.units) {
        address unit = unsafe_address(address_bits(span.data) + index * 2u64);
        msvc_unit(writer, unsafe_position<u16>(unit));
        index += 1u64;
    }
    msvc_unit(writer, u16(0));
}

void msvc_text(inout MsvcWriter writer, address text, MsvcText span) on cpu {
    address first = unsafe_address(address_bits(text) + span.start * 2u64);
    msvc_wide(writer, MsvcWide(first, span.units));
}

MsvcWide msvc_path(MsvcGroup group, u64 index) on cpu {
    return unsafe_position<MsvcWide>(
        unsafe_address(address_bits(group.spans) + index * size_of<MsvcWide>()));
}

MsvcText msvc_span(MsvcGroup group, u64 index) on cpu {
    return unsafe_position<MsvcText>(
        unsafe_address(address_bits(group.spans) + index * size_of<MsvcText>()));
}

void msvc_decimal(inout MsvcWriter writer, u64 number) on cpu {
    u64 value = number;
    u64 scale = 10000000000000000000u64;
    bool started = false;
    while (scale != 0u64) {
        u64 digit = value / scale;
        started = started || digit != 0u64;
        if (started) { msvc_unit(writer, u16(48u64 + digit)); }
        value -= digit * scale;
        scale /= 10u64;
    }
    msvc_unit(writer, u16(0));
}

extern "C" u64 write_msvc_arguments(MsvcArguments input, address output) on cpu {
    MsvcWriter writer = MsvcWriter(output, 0u64);
    msvc_flag(writer, "/NOLOGO");
    msvc_flag(writer, "/MACHINE:X64");
    msvc_flag(writer, "/OPT:REF");
    msvc_flag(writer, "/OPT:ICF");
    msvc_flag(writer, "/NOEXP");
    msvc_ascii(writer, "/OUT:");
    msvc_wide(writer, input.output);
    u64 index = 0u64;
    while (index < input.inputs.count) {
        msvc_wide(writer, msvc_path(input.inputs, index));
        index += 1u64;
    }
    if (input.stack_reserve == 0u64) {
        msvc_flag(writer, "/DLL");
    } else {
        msvc_flag(writer, "/SUBSYSTEM:CONSOLE");
        msvc_ascii(writer, "/STACK:");
        msvc_decimal(writer, input.stack_reserve);
    }
    if (input.import_library.units == 0u64) {
        msvc_flag(writer, "/NOIMPLIB");
    } else {
        msvc_ascii(writer, "/IMPLIB:");
        msvc_wide(writer, input.import_library);
    }
    index = 0u64;
    while (index < input.search_paths.count) {
        msvc_ascii(writer, "/LIBPATH:");
        msvc_wide(writer, msvc_path(input.search_paths, index));
        index += 1u64;
    }
    index = 0u64;
    while (index < input.libraries.count) {
        msvc_text(writer, input.text, msvc_span(input.libraries, index));
        index += 1u64;
    }
    index = 0u64;
    while (index < input.exports.count) {
        msvc_ascii(writer, "/EXPORT:");
        msvc_text(writer, input.text, msvc_span(input.exports, index));
        index += 1u64;
    }
    return writer.units;
}
