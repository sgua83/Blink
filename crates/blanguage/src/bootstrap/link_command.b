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

ImageExportPath image_path(NativeArguments arguments, u64 index) on cpu {
    let encoded = argument_at(arguments.rows,index);
    let wide = path_at(arguments.spans,index);
    return ImageExportPath(OutputDirectory(wide.data,u64(wide.length)),EncodedBytes(encoded.bytes,encoded.length),encoded.text!=0u64);
}

LinkCommandLine parse_link_arguments(NativeArguments arguments, LinkCommandHost host) on cpu
    requires nonzero(host.append_input) {
    let count = arguments.count;
    LinkCommandLine result = LinkCommandLine(LinkCommand::Link, LinkArgumentError::None, count, count, 0u64, 0u64, 0u64);
    if (count == 0u64) {
        result.command = LinkCommand::Help;
        return result;
    }
    CommandArgument first = argument_at(arguments.rows, 0u64);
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
        CommandArgument argument = argument_at(arguments.rows, index);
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
            LinkBudget budget = parse_budget(argument_at(arguments.rows, index));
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
            host.append_input(host.context, image_path(arguments, index));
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

void link_complete<const N:u32>(LinkCommandHost host, ImageExportPath output, read array<u8,N> label) on cpu
    requires nonzero(host.complete) {
    host.complete(host.context, output, address_of(label[0]), u64(N));
}

extern "C" void run_link_command(LinkCommandHost host) on cpu
    requires nonzero(host.append_input) requires nonzero(host.diagnostic) requires nonzero(host.help)
    requires nonzero(host.version) requires nonzero(host.link) requires nonzero(host.archive) requires nonzero(host.assemble_gpu_library)
    requires nonzero(host.host_archive) requires nonzero(host.stack_report) requires nonzero(host.complete)
    requires nonzero(host.image) requires nonzero(host.assemble_image) requires nonzero(host.append_image_report) {
    let arguments = read_tool_arguments();
    let line = parse_link_arguments(arguments, host);
    if (line.error != LinkArgumentError::None) {
        link_error(line.error, host);
    } else if (line.command == LinkCommand::Help) {
        command_message(host.context, host.help, "Blink linker\nblink --version\nblink <input.obj|library.lib>... -o <output.exe|output.dll>\nblink --bll <entry.blbi> -o <library.bll>\nblink --image <entry.blbi> [<module.obj|archive.lib|plugin.blplugin>...] -o <deployment.blri>\nblink --archive <module.obj|library.lib>... -o <library.lib>\nblink --host-archive <module.obj|library.lib>... -o <host.lib>\nblink --stack-report <application.obj|library.lib>... -o <report.txt> [--stack-budget bytes]\n");
    } else if (line.command == LinkCommand::Version) {
        host.version(host.context);
    } else if (line.command == LinkCommand::GpuLibrary && line.input_count != 1u64) {
        command_message(host.context,host.diagnostic,"blink --bll requires one compiled .blbi input");
    } else {
        let output = image_path(arguments,line.output_index);
        if (line.command == LinkCommand::StackReport) {
            if (host.stack_report(host.context, output, line.budget, line.has_budget) != 0) {
                link_complete(host, output, "stack report");
            }
        } else if (line.command == LinkCommand::Archive) {
            if (host.archive(host.context, output) != 0) {
                link_complete(host, output, "archived");
            }
        } else if (line.command == LinkCommand::GpuLibrary || line.command == LinkCommand::Image) {
            let source = image_path(arguments,line.first_input);
            let report = ArtifactSink(host.context,host.append_image_report);
            let product = line.command == LinkCommand::GpuLibrary ? ImageProduct::GpuLibrary : ImageProduct::Deployment;
            let result = link_entry_image(source,output,line.input_count,product,report,host.assemble_image,host.assemble_gpu_library);
            host.image(host.context,result);
            if (product == ImageProduct::GpuLibrary && result.open_status == 0 && result.read_kind == 0
                && result.envelope_status == 0 && result.write.kind == 0 && result.assembly_status == 0) {
                link_complete(host,output,"linked GPU library");
            }
        } else if (line.command == LinkCommand::HostArchive) {
            if (host.host_archive(host.context, output) != 0) {
                link_complete(host, output, "host archived");
            }
        } else if (host.link(host.context, output) != 0) {
            link_complete(host, output, "linked");
        }
    }
    release_tool_arguments(arguments);
}
