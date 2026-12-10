module bootstrap.link_command;
import bootstrap.command_arguments;
import bootstrap.export_output;
import bootstrap.artifact_encoding;
import bootstrap.artifact_buffer;
import bootstrap.host_file;
import bootstrap.metadata_read;
import blink.windows.coff;
import bootstrap.ordered_tree;
import bootstrap.plugin_inputs;
import blink.windows.native_rows;
import blink.windows.path_core;
import blink.windows.process_core;
import blink.windows.process;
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

extern "C" void emit_link_error(address text,u64 count) on cpu {
    let output=GetStdHandle(STD_ERROR_HANDLE);
    write_host_bytes(output,text,count);
    let newline="\n";
    write_host_bytes(output,address_of(newline[0]),1u64);
}

void command_message<const N:u32>(read array<u8,N> text) on cpu {
    emit_link_error(address_of(text[0]),u64(N));
}

void link_error(LinkArgumentError error) on cpu {
    if (error == LinkArgumentError::ProductConflict) {
        command_message("blink只能选择一种产物命令");
    }
    else if (error == LinkArgumentError::MissingBudget) {
        command_message("--stack-budget缺少字节数");
    }
    else if (error == LinkArgumentError::BudgetText) {
        command_message("--stack-budget需要十进制字节数");
    }
    else if (error == LinkArgumentError::EmptyBudget) {
        command_message("cannot parse integer from empty string");
    }
    else if (error == LinkArgumentError::InvalidBudget) {
        command_message("invalid digit found in string");
    }
    else if (error == LinkArgumentError::BudgetOverflow) {
        command_message("number too large to fit in target type");
    }
    else if (error == LinkArgumentError::MissingOutputOperand) {
        command_message("-o 缺少输出路径");
    }
    else if (error == LinkArgumentError::BudgetWithoutReport) {
        command_message("--stack-budget只用于--stack-report命令");
    }
    else if (error == LinkArgumentError::ImageUsage) {
        command_message("用法：blink --image <entry.blbi> [<module.obj|archive.lib|package.blplugin>...] -o <deployment.blri>");
    }
    else if (error == LinkArgumentError::Allocation) {
        command_message("Cannot allocate linker inputs");
    }
    else if (error == LinkArgumentError::MissingOutput) {
        command_message("用法：blink <input.obj|library.lib>... -o <output.exe|output.dll>；B接口库使用 --archive，原生宿主库使用 --host-archive");
    }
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

bool append_link_input(inout Rows paths,ImageExportPath path) on cpu {
    if (!reserve_one(paths,size_of<ImageExportPath>())) {
        command_message("Cannot allocate linker inputs");
        return false;
    }
    let row=unsafe_address(address_bits(paths.data)+paths.count*size_of<ImageExportPath>());
    unsafe_position<ImageExportPath>(row)=path;
    paths.count+=1u64;
    return true;
}

bool collect_link_inputs(NativeArguments arguments,Rows inputs,u64 first,bool expand,
    inout Rows archives,inout Rows paths,LinkCommandHost host) on cpu
    requires nonzero(host.plugin_failure) {
    OrderedTree packages=OrderedTree(address(),0u64,0u64,0u64);
    bool accepted=true;
    u64 index=first;
    while (index<inputs.count) {
        let path=image_path(arguments,unsafe_position<u64>(input_row(inputs,index)));
        let wide=UnitSpan(path.native_path.data,path.native_path.length);
        if (expand && module_manifest(wide)) {
            u64 archive=archives.count;
            let issue=resolve_owned_module_inputs(address_of(packages),wide,address_of(archives),c_function(save_link_archive));
            if (issue.kind!=0) {
                host.plugin_failure(path,issue,c_function(emit_link_error));
                accepted=false;
                break;
            }
            while (archive<archives.count) {
                let native=native_span(unsafe_position<NativePath>(archive_row(archives,archive)));
                if (!append_link_input(paths,ImageExportPath(OutputDirectory(native.data,native.length),
                    EncodedBytes(address(),0u64),false))) {
                    accepted=false;
                    break;
                }
                archive+=1u64;
            }
            if (!accepted) { break; }
        } else if (!append_link_input(paths,path)) {
            accepted=false;
            break;
        }
        index+=1u64;
    }
    close_module_inputs(address_of(packages));
    return accepted;
}

void image_report_text<const N:u32>(ArtifactSink report,array<u8,N> text) on cpu
    requires nonzero(report.append) {
    report.append(report.context,address_of(text[0]),u64(N));
}

void image_report_path(ArtifactSink report,ImageExportPath path) on cpu requires nonzero(report.append) {
    if (path.text) { json_string(report,path.name); }
    else { image_report_text(report,"null"); }
}

bool bll_extension(OutputDirectory path) on cpu {
    let stem = file_stem(UnitSpan(path.data,path.length));
    if (stem.data == address()) { return false; }
    u64 suffix = address_bits(stem.data)-address_bits(path.data)+stem.length*2u64;
    if (suffix+8u64 != path.length*2u64) { return false; }
    u64 bytes = address_bits(path.data)+suffix;
    return unsafe_position<u16>(unsafe_address(bytes)) == u16(46)
        && unsafe_position<u16>(unsafe_address(bytes+2u64)) == u16(98)
        && unsafe_position<u16>(unsafe_address(bytes+4u64)) == u16(108)
        && unsafe_position<u16>(unsafe_address(bytes+6u64)) == u16(108);
}

u32 write_message<const N:u32>(read array<u8,N> message,LinkCommandHost host) on cpu
    requires nonzero(host.output_result) {
    return write_stdout(EncodedBytes(address_of(message[0]),u64(N)),host);
}

u32 write_stdout(EncodedBytes text,LinkCommandHost host) on cpu requires nonzero(host.output_result) {
    let written=write_host_bytes(GetStdHandle(STD_OUTPUT_HANDLE),text.data,text.length);
    return host.output_result(written,c_function(emit_link_error));
}

u32 flush_report(ArtifactBuffer text,LinkCommandHost host) on cpu requires nonzero(host.output_result) {
    u32 status=1;
    if (text.failed) {
        command_message("Cannot allocate linker output");
    } else {
        status=write_stdout(EncodedBytes(text.data,text.length),host);
    }
    release_artifact_bytes(text.data);
    return status;
}

u32 link_complete<const N:u32>(LinkCommandHost host,ImageExportPath output,u64 inputs,read array<u8,N> label) on cpu
    requires nonzero(host.display_path) requires nonzero(host.output_result) {
    ArtifactBuffer text=ArtifactBuffer(address(),0u64,0u64,false);
    let sink=ArtifactSink(address_of(text),c_function(append_encoded));
    image_report_text(sink,label);
    image_report_text(sink," ");
    decimal(sink,inputs);
    image_report_text(sink," input(s) -> ");
    host.display_path(output,sink.context,sink.append);
    image_report_text(sink,"\n");
    return flush_report(text,host);
}

struct ImageOutput { OutputDirectory target; OutputIo write; u64 length; bool replace; };

extern "C" void write_assembled_image(address context,EncodedBytes image) on cpu {
    ImageOutput output=unsafe_position<ImageOutput>(context);
    let path=output.target;
    let written=output.replace
        ? write_host_output(path.data,path.length,image.data,image.length)
        : create_host_output(path.data,path.length,image.data,image.length);
    output.length=image.length;
    output.write=OutputIo(u32(written.kind),written.status);
    unsafe_position<ImageOutput>(context)=output;
}

u32 image_report(ImageExportPath source,ImageExportPath target,u64 length,LinkCommandHost host) on cpu
    requires nonzero(host.output_result) {
    ArtifactBuffer text=ArtifactBuffer(address(),0u64,0u64,false);
    let report=ArtifactSink(address_of(text),c_function(append_encoded));
    image_report_text(report,"{\"kind\":\"execution_image_export\",\"source_path\":");
    image_report_path(report,source);
    image_report_text(report,",\"source_path_encoded_bytes\":");
    json_hex(report,source.name);
    image_report_text(report,",\"output_path\":");
    image_report_path(report,target);
    image_report_text(report,",\"output_path_encoded_bytes\":");
    json_hex(report,target.name);
    image_report_text(report,",\"byte_length\":");
    decimal(report,length);
    image_report_text(report,"}\n");
    return flush_report(text,host);
}

// For an empty loan the descriptor address is still aligned and live.
address input_address(Rows paths,read ImageExportPath output) on cpu {
    return paths.count==0u64 ? address_of(output) : paths.data;
}

u32 link_entry_image(ImageExportPath source,ImageExportPath target,
    NativeArguments arguments,Rows inputs,bool gpu_library,LinkCommandHost host) on cpu
    requires nonzero(host.plugin_failure) requires nonzero(host.gpu_image) requires nonzero(host.cpu_image)
    requires nonzero(host.image_result) requires nonzero(host.output_result) requires nonzero(host.display_path) {
    if (gpu_library && !bll_extension(target.native_path)) {
        return host.image_result(ImageExportResult(0,0,0,0,OutputIo(0,0),3),c_function(emit_link_error));
    }
    let file=read_host_file(source.native_path.data,source.native_path.length);
    let bytes=file.bytes;
    ImageExportResult result=ImageExportResult(file.open_status,bytes.error.kind,bytes.error.native_code,0,OutputIo(0,0),0);
    ImageOutput output=ImageOutput(target.native_path,OutputIo(0,0),0u64,gpu_library);
    u32 status=0;
    if (file.open_status==0 && bytes.error.kind==0) {
        let envelope=read_build_image(ReadBytes(bytes.data,bytes.length));
        result.envelope_status=envelope.status;
        if (envelope.status==0) {
            let image=EncodedBytes(envelope.image.bytes,envelope.image.length);
            if (gpu_library) {
                status=host.gpu_image(image,address_of(output),c_function(write_assembled_image),c_function(emit_link_error));
            } else if (envelope.contracts.bytes!=address()) {
                Rows archives=empty_rows();
                Rows paths=empty_rows();
                if (collect_link_inputs(arguments,inputs,1u64,true,archives,paths,host)) {
                    let contracts=EncodedBytes(envelope.contracts.bytes,envelope.contracts.length);
                    status=host.cpu_image(input_address(paths,target),paths.count,image,contracts,address_of(output),
                        c_function(write_assembled_image),c_function(emit_link_error));
                } else { status=1; }
                free_bytes(paths.data);
                release_link_archives(archives);
            } else if (inputs.count!=1u64) {
                result.assembly_status=2;
            } else {
                write_assembled_image(address_of(output),image);
            }
            result.write=output.write;
        }
    }
    if (bytes.data!=address()) { release_host_bytes(bytes.data); }
    if (status!=0) { return status; }
    status=host.image_result(result,c_function(emit_link_error));
    if (status!=0) { return status; }
    if (gpu_library) { return link_complete(host,target,inputs.count,"linked GPU library"); }
    return image_report(source,target,output.length,host);
}

u32 link_command_product(NativeArguments arguments,Rows inputs,LinkCommandLine line,LinkCommandHost host) on cpu
    requires nonzero(host.plugin_failure) requires nonzero(host.link) requires nonzero(host.archive)
    requires nonzero(host.host_archive) requires nonzero(host.stack_report)
    requires nonzero(host.gpu_image) requires nonzero(host.cpu_image)
    requires nonzero(host.image_result) requires nonzero(host.output_result) requires nonzero(host.display_path) {
    let output=image_path(arguments,line.output_index);
    if (line.command==LinkCommand::GpuLibrary || line.command==LinkCommand::Image) {
        let source=image_path(arguments,unsafe_position<u64>(input_row(inputs,0u64)));
        return link_entry_image(source,output,arguments,inputs,line.command==LinkCommand::GpuLibrary,host);
    }
    Rows archives=empty_rows();
    Rows paths=empty_rows();
    let expand=line.command==LinkCommand::Link || line.command==LinkCommand::StackReport;
    u32 status=1;
    if (collect_link_inputs(arguments,inputs,0u64,expand,archives,paths,host)) {
        let data=input_address(paths,output);
        let error=c_function(emit_link_error);
        if (line.command==LinkCommand::StackReport) {
            status=host.stack_report(data,paths.count,output,line.budget,line.has_budget,error);
            if (status==0) { status=link_complete(host,output,inputs.count,"stack report"); }
        } else if (line.command==LinkCommand::Archive) {
            status=host.archive(data,paths.count,output,error);
            if (status==0) { status=link_complete(host,output,inputs.count,"archived"); }
        } else if (line.command==LinkCommand::HostArchive) {
            status=host.host_archive(data,paths.count,output,error);
            if (status==0) { status=link_complete(host,output,inputs.count,"host archived"); }
        } else {
            status=host.link(data,paths.count,output,error);
            if (status==0) { status=link_complete(host,output,inputs.count,"linked"); }
        }
    }
    free_bytes(paths.data);
    release_link_archives(archives);
    return status;
}

extern "C" u32 run_link_command(LinkCommandHost host) on cpu
    requires nonzero(host.plugin_failure) requires nonzero(host.version)
    requires nonzero(host.link) requires nonzero(host.archive) requires nonzero(host.host_archive)
    requires nonzero(host.stack_report) requires nonzero(host.gpu_image) requires nonzero(host.cpu_image)
    requires nonzero(host.display_path) requires nonzero(host.image_result) requires nonzero(host.output_result) {
    let arguments=read_tool_arguments();
    Rows inputs=empty_rows();
    let line=parse_link_arguments(arguments,inputs);
    u32 status=1;
    if (line.error!=LinkArgumentError::None) {
        link_error(line.error);
    } else if (line.command==LinkCommand::Help) {
        let message="Blink linker\nblink --version\nblink <input.obj|library.lib>... -o <output.exe|output.dll>\nblink --bll <entry.blbi> -o <library.bll>\nblink --image <entry.blbi> [<module.obj|archive.lib|package.blplugin>...] -o <deployment.blri>\nblink --archive <module.obj|library.lib>... -o <library.lib>\nblink --host-archive <module.obj|library.lib>... -o <host.lib>\nblink --stack-report <application.obj|library.lib>... -o <report.txt> [--stack-budget bytes]\n";
        status=write_message(message,host);
    } else if (line.command==LinkCommand::Version) {
        ArtifactBuffer text=ArtifactBuffer(address(),0u64,0u64,false);
        let sink=ArtifactSink(address_of(text),c_function(append_encoded));
        image_report_text(sink,"Blink linker ");
        let version=host.version();
        sink.append(sink.context,version.data,version.length);
        image_report_text(sink,"\n");
        status=flush_report(text,host);
    } else if (line.command==LinkCommand::GpuLibrary && inputs.count!=1u64) {
        command_message("blink --bll requires one compiled .blbi input");
    } else {
        status=link_command_product(arguments,inputs,line,host);
    }
    free_bytes(inputs.data);
    release_tool_arguments(arguments);
    return status;
}
