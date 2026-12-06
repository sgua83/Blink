module bootstrap.link_command;
import bootstrap.command_arguments;
import bootstrap.export_output;
import bootstrap.artifact_encoding;
import bootstrap.ordered_tree;
import bootstrap.plugin_inputs;
import blink.windows.native_rows;
import blink.windows.path_core;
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
    Allocation=11;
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

address input_row(Rows inputs,u64 index) on cpu {
    return unsafe_address(address_bits(inputs.data)+index*8u64);
}

LinkCommandLine parse_link_arguments(NativeArguments arguments,inout Rows inputs) on cpu {
    let count = arguments.count;
    LinkCommandLine result = LinkCommandLine(LinkCommand::Link, LinkArgumentError::None, count, 0u64, 0u64);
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
            if (!reserve_one(inputs,8u64)) {
                result.error=LinkArgumentError::Allocation;
                return result;
            }
            unsafe_position<u64>(input_row(inputs,inputs.count))=index;
            inputs.count+=1u64;
        }
        index += 1u64;
    }
    if (result.has_budget != 0u64 && result.command != LinkCommand::StackReport) {
        result.error = LinkArgumentError::BudgetWithoutReport;
    } else if (result.output_index == count) {
        result.error = LinkArgumentError::MissingOutput;
    } else if (result.command == LinkCommand::Image && inputs.count == 0u64) {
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
    else if (error == LinkArgumentError::Allocation) {
        command_message(host.context, host.diagnostic, "Cannot allocate linker inputs");
    }
    else if (error == LinkArgumentError::MissingOutput) {
        command_message(host.context, host.diagnostic, "用法：blink <input.obj|library.lib>... -o <output.exe|output.dll>；B接口库使用 --archive，原生宿主库使用 --host-archive");
    }
}

void link_complete<const N:u32>(LinkCommandHost host, ImageExportPath output,u64 inputs,read array<u8,N> label) on cpu
    requires nonzero(host.complete) {
    host.complete(host.context,output,inputs,address_of(label[0]),u64(N));
}

bool module_manifest(UnitSpan path) on cpu {
    let extension=file_extension(path);
    array<u8,8> expected="blplugin";
    if (extension.length!=8u64) { return false; }
    for (index in 0..8) {
        if (unit(extension,u64(index))!=u16(expected[index])) { return false; }
    }
    return true;
}

address archive_row(Rows archives,u64 index) on cpu {
    return unsafe_address(address_bits(archives.data)+index*size_of<NativePath>());
}

extern "C" u32 save_link_archive(address context,NativePath path) on cpu {
    Rows archives=unsafe_position<Rows>(context);
    if (!reserve_one(archives,size_of<NativePath>())) {
        release_native_path(path);
        return 0;
    }
    unsafe_position<NativePath>(archive_row(archives,archives.count))=path;
    archives.count+=1u64;
    unsafe_position<Rows>(context)=archives;
    return 1;
}

void release_link_archives(Rows archives) on cpu {
    u64 index=0u64;
    while (index<archives.count) {
        release_native_path(unsafe_position<NativePath>(archive_row(archives,index)));
        index+=1u64;
    }
    free_bytes(archives.data);
}

bool publish_link_inputs(NativeArguments arguments,Rows inputs,u64 first,bool expand,
    inout Rows archives,LinkCommandHost host) on cpu
    requires nonzero(host.append_input) requires nonzero(host.plugin_failure) {
    OrderedTree packages=OrderedTree(address(),0u64,0u64,0u64);
    u64 index=first;
    while (index<inputs.count) {
        let path=image_path(arguments,unsafe_position<u64>(input_row(inputs,index)));
        let wide=UnitSpan(path.native_path.data,path.native_path.length);
        if (expand && module_manifest(wide)) {
            u64 archive=archives.count;
            let issue=resolve_owned_module_inputs(address_of(packages),wide,address_of(archives),c_function(save_link_archive));
            if (issue.kind!=0) {
                host.plugin_failure(host.context,path,issue);
                break;
            }
            while (archive<archives.count) {
                let native=native_span(unsafe_position<NativePath>(archive_row(archives,archive)));
                host.append_input(host.context,ImageExportPath(OutputDirectory(native.data,native.length),
                    EncodedBytes(address(),0u64),false));
                archive+=1u64;
            }
        } else {
            host.append_input(host.context,path);
        }
        index+=1u64;
    }
    close_module_inputs(address_of(packages));
    return index==inputs.count;
}

struct CpuImageInputs { NativeArguments arguments; Rows inputs; LinkCommandHost host; };

extern "C" AssembledImage assemble_cpu_entry(address context,EncodedBytes image,EncodedBytes contracts) on cpu {
    let command=unsafe_position<CpuImageInputs>(context);
    let host=command.host;
    if (host.assemble_image!=cfn<AssembledImage,address,EncodedBytes,EncodedBytes>()
        && host.append_input!=cfn<void,address,ImageExportPath>()
        && host.plugin_failure!=cfn<void,address,ImageExportPath,PluginInputIssue>()) {
        Rows archives=empty_rows();
        AssembledImage output=AssembledImage(EncodedBytes(address(),0u64),1);
        if (publish_link_inputs(command.arguments,command.inputs,1u64,true,archives,host)) {
            output=host.assemble_image(host.context,image,contracts);
        }
        release_link_archives(archives);
        return output;
    }
    return AssembledImage(EncodedBytes(address(),0u64),1);
}

void link_command_product(NativeArguments arguments,Rows inputs,LinkCommandLine line,LinkCommandHost host) on cpu
    requires nonzero(host.append_input) requires nonzero(host.plugin_failure)
    requires nonzero(host.link) requires nonzero(host.archive) requires nonzero(host.assemble_gpu_library)
    requires nonzero(host.host_archive) requires nonzero(host.stack_report) requires nonzero(host.complete)
    requires nonzero(host.image) requires nonzero(host.append_image_report) {
    let output=image_path(arguments,line.output_index);
    if (line.command==LinkCommand::GpuLibrary || line.command==LinkCommand::Image) {
        let source=image_path(arguments,unsafe_position<u64>(input_row(inputs,0u64)));
        let report=ArtifactSink(host.context,host.append_image_report);
        let product=line.command==LinkCommand::GpuLibrary ? ImageProduct::GpuLibrary : ImageProduct::Deployment;
        let cpu=CpuImageInputs(arguments,inputs,host);
        let result=link_entry_image(source,output,inputs.count,product,report,address_of(cpu),
            c_function(assemble_cpu_entry),host.assemble_gpu_library);
        host.image(host.context,result);
        if (product==ImageProduct::GpuLibrary && result.open_status==0 && result.read_kind==0
            && result.envelope_status==0 && result.write.kind==0 && result.assembly_status==0) {
            link_complete(host,output,inputs.count,"linked GPU library");
        }
        return;
    }
    Rows archives=empty_rows();
    bool expand=line.command==LinkCommand::Link || line.command==LinkCommand::StackReport;
    if (publish_link_inputs(arguments,inputs,0u64,expand,archives,host)) {
        if (line.command==LinkCommand::StackReport) {
            if (host.stack_report(host.context,output,line.budget,line.has_budget)!=0) {
                link_complete(host,output,inputs.count,"stack report");
            }
        } else if (line.command==LinkCommand::Archive) {
            if (host.archive(host.context,output)!=0) {
                link_complete(host,output,inputs.count,"archived");
            }
        } else if (line.command==LinkCommand::HostArchive) {
            if (host.host_archive(host.context,output)!=0) {
                link_complete(host,output,inputs.count,"host archived");
            }
        } else if (host.link(host.context,output)!=0) {
            link_complete(host,output,inputs.count,"linked");
        }
    }
    release_link_archives(archives);
}

extern "C" void run_link_command(LinkCommandHost host) on cpu
    requires nonzero(host.append_input) requires nonzero(host.plugin_failure)
    requires nonzero(host.diagnostic) requires nonzero(host.help)
    requires nonzero(host.version) requires nonzero(host.link) requires nonzero(host.archive) requires nonzero(host.assemble_gpu_library)
    requires nonzero(host.host_archive) requires nonzero(host.stack_report) requires nonzero(host.complete)
    requires nonzero(host.image) requires nonzero(host.assemble_image) requires nonzero(host.append_image_report) {
    let arguments=read_tool_arguments();
    Rows inputs=empty_rows();
    let line=parse_link_arguments(arguments,inputs);
    if (line.error!=LinkArgumentError::None) {
        link_error(line.error,host);
    } else if (line.command==LinkCommand::Help) {
        command_message(host.context,host.help,"Blink linker\nblink --version\nblink <input.obj|library.lib>... -o <output.exe|output.dll>\nblink --bll <entry.blbi> -o <library.bll>\nblink --image <entry.blbi> [<module.obj|archive.lib|plugin.blplugin>...] -o <deployment.blri>\nblink --archive <module.obj|library.lib>... -o <library.lib>\nblink --host-archive <module.obj|library.lib>... -o <host.lib>\nblink --stack-report <application.obj|library.lib>... -o <report.txt> [--stack-budget bytes]\n");
    } else if (line.command==LinkCommand::Version) {
        host.version(host.context);
    } else if (line.command==LinkCommand::GpuLibrary && inputs.count!=1u64) {
        command_message(host.context,host.diagnostic,"blink --bll requires one compiled .blbi input");
    } else {
        link_command_product(arguments,inputs,line,host);
    }
    free_bytes(inputs.data);
    release_tool_arguments(arguments);
}
