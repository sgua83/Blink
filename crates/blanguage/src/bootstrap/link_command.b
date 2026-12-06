module bootstrap.link_command;
import bootstrap.command_arguments;
import bootstrap.export_output;
import bootstrap.artifact_encoding;
import blink.windows.process_core;
import codec.number_text;

enum LinkCommand:u32 {
    Link=0;
    Archive=1;
    HostArchive=2;
    StackReport=3;
    Help=4;
    Version=5;
    GpuLibrary=6;
    Image=7;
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
    ImageUsage=10;
};

struct LinkCommandLine {
    LinkCommand command;
    LinkArgumentError error;
    u64 output_index;
    u64 first_input;
    u64 input_count;
    u64 budget;
    u64 has_budget;
};

struct LinkBudget {
    u64 bytes;
    LinkArgumentError error;
};

LinkCommand product(CommandArgument argument) on cpu {
    if (is_token(argument, "--archive")) { return LinkCommand::Archive; }
    if (is_token(argument, "--bll")) { return LinkCommand::GpuLibrary; }
    if (is_token(argument, "--image")) { return LinkCommand::Image; }
    if (is_token(argument, "--host-archive")) { return LinkCommand::HostArchive; }
    if (is_token(argument, "--stack-report")) { return LinkCommand::StackReport; }
    return LinkCommand::Link;
}


LinkBudget parse_budget(CommandArgument argument) on cpu {
    if (argument.text == 0u64) { return LinkBudget(0u64, LinkArgumentError::BudgetText); }
    ParsedNumber number = unsigned_number<10>(argument.bytes, 0u64, argument.length, 18446744073709551615u64);
    if (number.error == NumberError::Empty) { return LinkBudget(0u64, LinkArgumentError::EmptyBudget); }
    if (number.error == NumberError::Invalid) { return LinkBudget(0u64, LinkArgumentError::InvalidBudget); }
    if (number.error == NumberError::Overflow) { return LinkBudget(0u64, LinkArgumentError::BudgetOverflow); }
    return LinkBudget(number.value, LinkArgumentError::None);
}

LinkCommandLine parse_link_arguments(address arguments, u64 count, address context, cfn<void,address,u64> append_input) on cpu
    requires nonzero(append_input) {
    LinkCommandLine result = LinkCommandLine(LinkCommand::Link, LinkArgumentError::None, count, count, 0u64, 0u64, 0u64);
    if (count == 0u64) {
        result.command = LinkCommand::Help;
        return result;
    }
    CommandArgument first = argument_at(arguments, 0u64);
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
        CommandArgument argument = argument_at(arguments, index);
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
            if (result.input_count == 0u64) { result.first_input = index; }
            result.input_count += 1u64;
            append_input(context, index);
        }
        index += 1u64;
    }
    if (result.has_budget != 0u64 && result.command != LinkCommand::StackReport) {
        result.error = LinkArgumentError::BudgetWithoutReport;
    } else if (result.output_index == count) {
        result.error = LinkArgumentError::MissingOutput;
    } else if (result.command == LinkCommand::Image && result.input_count == 0u64) {
        result.error = LinkArgumentError::ImageUsage;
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
    else if (error == LinkArgumentError::ImageUsage) {
        command_message(host.context, host.diagnostic, "用法：blink --image <entry.blbi> [<module.obj|archive.lib|plugin.blplugin>...] -o <deployment.blri>");
    }
    else if (error == LinkArgumentError::MissingOutput) {
        command_message(host.context, host.diagnostic, "用法：blink <input.obj|library.lib>... -o <output.exe|output.dll>；B接口库使用 --archive，原生宿主库使用 --host-archive");
    }
}

void link_complete<const N:u32>(LinkCommandHost host, u64 output, read array<u8,N> label) on cpu
    requires nonzero(host.complete) {
    host.complete(host.context, output, address_of(label[0]), u64(N));
}

ImageExportPath image_path(address arguments, address paths, u64 index) on cpu {
    let encoded = argument_at(arguments,index);
    let wide = path_at(paths,index);
    return ImageExportPath(OutputDirectory(wide.data,u64(wide.length)),EncodedBytes(encoded.bytes,encoded.length),encoded.text!=0u64);
}

extern "C" void run_link_command(address arguments, address paths, u64 count, LinkCommandHost host) on cpu
    requires nonzero(host.append_input) requires nonzero(host.diagnostic) requires nonzero(host.help)
    requires nonzero(host.version) requires nonzero(host.link) requires nonzero(host.archive) requires nonzero(host.assemble_gpu_library)
    requires nonzero(host.host_archive) requires nonzero(host.stack_report) requires nonzero(host.complete)
    requires nonzero(host.image) requires nonzero(host.assemble_image) requires nonzero(host.append_image_report) {
    LinkCommandLine line = parse_link_arguments(arguments, count, host.context, host.append_input);
    if (line.error != LinkArgumentError::None) {
        link_error(line.error, host);
    } else if (line.command == LinkCommand::Help) {
        command_message(host.context, host.help, "Blink linker\nblink --version\nblink <input.obj|library.lib>... -o <output.exe|output.dll>\nblink --bll <entry.blbi> -o <library.bll>\nblink --image <entry.blbi> [<module.obj|archive.lib|plugin.blplugin>...] -o <deployment.blri>\nblink --archive <module.obj|library.lib>... -o <library.lib>\nblink --host-archive <module.obj|library.lib>... -o <host.lib>\nblink --stack-report <application.obj|library.lib>... -o <report.txt> [--stack-budget bytes]\n");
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
    } else if (line.command == LinkCommand::GpuLibrary || line.command == LinkCommand::Image) {
        bool gpu_library = line.command == LinkCommand::GpuLibrary;
        if (gpu_library && line.input_count != 1u64) {
            command_message(host.context,host.diagnostic,"blink --bll requires one compiled .blbi input");
            return;
        }
        let source = image_path(arguments,paths,line.first_input);
        let target = image_path(arguments,paths,line.output_index);
        let report = ArtifactSink(host.context,host.append_image_report);
        ImageProduct product = ImageProduct::Deployment;
        if (gpu_library) { product = ImageProduct::GpuLibrary; }
        let result = link_entry_image(source,target,line.input_count,product,report,host.assemble_image,host.assemble_gpu_library);
        host.image(host.context,result);
        if (gpu_library && result.open_status == 0 && result.read_kind == 0 && result.envelope_status == 0
            && result.write.kind == 0 && result.assembly_status == 0) {
            link_complete(host,line.output_index,"linked GPU library");
        }
    } else if (line.command == LinkCommand::HostArchive) {
        if (host.host_archive(host.context, line.output_index) != 0) {
            link_complete(host, line.output_index, "host archived");
        }
    } else if (host.link(host.context, line.output_index) != 0) {
        link_complete(host, line.output_index, "linked");
    }
}

