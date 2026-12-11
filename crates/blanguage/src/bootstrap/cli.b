module bootstrap.cli;
import codec.number_text;
import bootstrap.command_arguments;
import bootstrap.artifact_buffer;
import bootstrap.spirv_reports;
import bootstrap.spirv_observation;
import bootstrap.spirv_observation_catalog;
import bootstrap.spirv_observation_image;
import spirv.scan_roles;
import bootstrap.artifact_encoding;
import bootstrap.native_code_bridge;
import bootstrap.build_digest;
import bootstrap.export_output;
import bootstrap.host_file;
import bootstrap.spirv_file;
import bootstrap.program_description;
import blink.windows.coff;
import blink.windows.process_core;
import blink.windows.process;
import blink.windows.environment;
import blink.windows.error;
import blink.windows.native_rows;
import blink.windows.path_core;
import blink.unicode_scalar;

ArtifactSink buffer_sink(address buffer) on cpu {
    return ArtifactSink(buffer, c_function(append_encoded));
}

address cli_ptr_add(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

void cli_ensure_rows(inout Rows rows, u64 needed, u64 stride) on cpu requires nonzero(stride) {
    if (needed <= rows.capacity) { return; }
    u64 cap = rows.capacity;
    if (cap == 0u64) { cap = 8u64; }
    while (cap < needed) {
        if (cap > 0x7fffffffffffffffu64) { abort_memory(); }
        cap = cap * 2u64;
    }
    if (cap > 0xffffffffffffffffu64 / stride) { abort_memory(); }
    u64 total = cap * stride;
    address next = address_bits(rows.data) == 0u64 ? alloc_bytes(total) : realloc_bytes(rows.data, total);
    if (address_bits(next) == 0u64) { abort_memory(); }
    rows.data = next;
    rows.capacity = cap;
}

void cli_push_u64(inout Rows rows, u64 value) on cpu {
    cli_ensure_rows(rows, rows.count + 1u64, 8u64);
    unsafe_position<u64>(cli_ptr_add(rows.data, rows.count * 8u64)) = value;
    rows.count += 1u64;
}

void cli_push_cpu(inout Rows rows, u16 group, u8 number) on cpu {
    u64 stride = size_of<CliProcessor>();
    cli_ensure_rows(rows, rows.count + 1u64, stride);
    unsafe_position<CliProcessor>(cli_ptr_add(rows.data, rows.count * stride)) = CliProcessor(group, number, u8(0));
    rows.count += 1u64;
}

struct OperandStore {
    Rows imports;
    Rows instances;
    Rows processors;
};

OperandStore empty_operands() on cpu {
    return OperandStore(empty_rows(), empty_rows(), empty_rows());
}

CliOperands operand_view(OperandStore store) on cpu {
    return CliOperands(
        store.imports.data, store.imports.count,
        store.instances.data, store.instances.count,
        store.processors.data, store.processors.count
    );
}

void free_operands(OperandStore store) on cpu {
    free_bytes(store.imports.data);
    free_bytes(store.instances.data);
    free_bytes(store.processors.data);
}

bool cli_valid_utf8(address data, u64 len) on cpu {
    u64 pos = 0u64;
    while (pos < len) {
        u64 avail = len - pos;
        u32 b0 = u32(unsafe_position<u8>(cli_ptr_add(data, pos)));
        u32 b1 = avail > 1u64 ? u32(unsafe_position<u8>(cli_ptr_add(data, pos + 1u64))) : 0;
        u32 b2 = avail > 2u64 ? u32(unsafe_position<u8>(cli_ptr_add(data, pos + 2u64))) : 0;
        u32 b3 = avail > 3u64 ? u32(unsafe_position<u8>(cli_ptr_add(data, pos + 3u64))) : 0;
        Utf8Prefix p = utf8_prefix(b0, b1, b2, b3, avail);
        if (p.issue != Utf8Issue::None || p.bytes == 0) { return false; }
        pos += u64(p.bytes);
    }
    return true;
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
    CommandArgument input = CommandArgument(name.data, name.length, 1u64);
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

bool write_export_bytes(ExportHost host, ExportSpan name, ExportSpan bytes, inout ExportOutcome outcome) on cpu {
    OutputIo result = write_export_output(host.directory, name.data, name.length, bytes.data, bytes.length);
    if (result.kind == 0) { return true; }
    outcome.io_kind = result.kind;
    outcome.io_status = result.status;
    return false;
}

bool write_export_buffer(ExportHost host, ExportSpan name, read ArtifactBuffer buffer, inout ExportOutcome outcome) on cpu {
    if (buffer.failed) {
        outcome.io_kind = 2;
        outcome.io_status = 8;
        return false;
    }
    return write_export_bytes(host, name, ExportSpan(buffer.data, buffer.length), outcome);
}

bool export_shader(ExportHost host, ExportSpan stem, ExportSpan words, inout ExportOutcome outcome) on cpu
    requires nonzero(host.spirv_error) {
    Encoding encoded = encode_spirv(words.data, words.length);
    bool written = false;
    if (encoded.status == EncodeStatus::Ready) {
        ExportSpan name = stem;
        export_ascii(name, ".spv");
        // The native Windows word span already has the on-disk byte order.
        ExportSpan binary = ExportSpan(words.data, words.length * 4u64);
        if (write_export_bytes(host, name, binary, outcome)) {
            export_ascii(name, ".json");
            ExportSpan json = ExportSpan(encoded.data, encoded.length);
            written = write_export_bytes(host, name, json, outcome);
        }
    } else if (encoded.status == EncodeStatus::FormatError) {
        host.spirv_error(host.context, encoded.word_offset, ExportSpan(encoded.data, encoded.length));
    } else {
        array<u8,36> reason = "cannot allocate SPIR-V export buffer";
        host.spirv_error(host.context, encoded.word_offset, ExportSpan(address_of(reason[0]), 36u64));
    }
    release_artifact_bytes(encoded.data);
    return written;
}

bool export_named_shader<const N:u32 in {4,5,7,8,9,10,13,14}>(ExportHost host, ExportSpan stem, read array<u8,N> suffix, ExportSpan words, inout ExportOutcome outcome) on cpu
    requires nonzero(host.spirv_error) {
    ExportSpan name = stem;
    export_ascii(name, suffix);
    return export_shader(host, name, words, outcome);
}

bool export_optional_shader<const N:u32 in {4,5,9,10,13,14}>(ExportHost host, ExportSpan stem, read array<u8,N> suffix, ExportSpan words, inout ExportOutcome outcome) on cpu
    requires nonzero(host.spirv_error) {
    return address_bits(words.data) == 0u64 || export_named_shader(host, stem, suffix, words, outcome);
}

ExportSpan export_shader_words(ShaderWords value) on cpu { return ExportSpan(value.data,value.count); }
ExportSpan export_words(Words value) on cpu { return ExportSpan(value.data,value.count); }

bool export_gpu_sort(ExportHost host, ExportSpan name, address shaders, u64 count, inout ExportOutcome outcome) on cpu
    requires nonzero(host.gpu.words) requires nonzero(host.spirv_error) {
    if (count == 0u64) { return true; }
    if (!export_named_shader(host, name, ".scan", export_shader_words(host.gpu.words(shaders, 16u64)), outcome)) { return false; }
    if (!export_named_shader(host, name, ".tail", export_shader_words(host.gpu.words(shaders, 17u64)), outcome)) { return false; }
    if (!export_named_shader(host, name, ".add", export_shader_words(host.gpu.words(shaders, 18u64)), outcome)) { return false; }
    if (!export_named_shader(host, name, ".gather", export_shader_words(host.gpu.words(shaders, 19u64)), outcome)) { return false; }
    u64 index = 20u64;
    while (index < count) {
        if (!export_shader(host, export_key_name(name, index - 20u64), export_shader_words(host.gpu.words(shaders, index)), outcome)) { return false; }
        index += 1u64;
    }
    u64 pass = 0u64;
    while (pass < 8u64) {
        ExportSpan shift = export_stage_name(name, pass * 4u64);
        if (!export_named_shader(host, shift, ".histogram", export_shader_words(host.gpu.words(shaders, pass)), outcome)) { return false; }
        if (!export_named_shader(host, shift, ".scatter", export_shader_words(host.gpu.words(shaders, 8u64 + pass)), outcome)) { return false; }
        pass += 1u64;
    }
    return true;
}

bool export_gpu_image(ExportHost host, ExportSpan stem, address image, u64 count, inout ArtifactBuffer layout, inout ExportOutcome outcome) on cpu
    requires nonzero(host.gpu.stage) requires nonzero(host.gpu.words) requires nonzero(host.spirv_error) {
    u64 index = 0u64;
    while (index < count) {
        StageView stage = host.gpu.stage(image, index);
        describe_gpu_stage(ReportSink(address_of(layout),c_function(append_encoded)),index,stage.shared_bytes);
        ExportSpan name = export_stage_name(stem, index);
        if (!export_shader(host, name, export_shader_words(stage.shaders.main), outcome)) { return false; }
        if (!export_optional_shader(host, name, ".tail", export_shader_words(stage.shaders.tail), outcome)) { return false; }
        if (!export_optional_shader(host, name, ".add", export_words(stage.scan_add), outcome)) { return false; }
        if (!export_optional_shader(host, name, ".dispatch", export_words(stage.dispatch), outcome)) { return false; }
        if (!export_optional_shader(host, name, ".selection", export_shader_words(stage.shaders.selector), outcome)) { return false; }
        if (address_bits(stage.finish_words.data) != 0u64) {
            ExportSpan finish = name;
            export_byte(finish, u8(46));
            export_text(finish, ExportSpan(stage.finish_name.bytes,stage.finish_name.count));
            if (!export_shader(host, finish, export_words(stage.finish_words), outcome)) { return false; }
        }

        AdditionalEntries extra = select_entries(stage.shaders,stage.additional,host.gpu);
        if (!export_gpu_sort(host, name, stage.additional, extra.sort, outcome)) { return false; }
        if (extra.single_group < stage.shaders.additional_count &&
            !export_named_shader(host, name, ".single-group",
                export_shader_words(host.gpu.words(stage.additional,extra.single_group)), outcome)) { return false; }
        if (extra.root.kind == TerminalKind::Alternate &&
            !export_named_shader(host, name, ".terminal-root",
                export_shader_words(host.gpu.words(stage.additional,extra.root.index)), outcome)) { return false; }
        if (extra.tail.kind == TerminalKind::Alternate &&
            !export_named_shader(host, name, ".terminal-tail",
                export_shader_words(host.gpu.words(stage.additional,extra.tail.index)), outcome)) { return false; }
        index += 1u64;
    }
    return true;
}

bool export_native(ExportHost host, ExportSpan stem, address code, bool relocations, inout ExportOutcome outcome) on cpu
    requires nonzero(host.native.decode) requires nonzero(host.native.origin) {
    ExportSpan name = stem;
    export_ascii(name, ".x64");
    EncodedBytes raw = native_code_owner_bytes(code);
    if (!write_export_bytes(host, name, ExportSpan(raw.data, raw.length), outcome)) { return false; }
    export_ascii(name, ".json");
    ArtifactBuffer json = ArtifactBuffer(address(),0u64,0u64,false);
    let status = write_native_code_owner(code,host.native,0u64,buffer_sink(address_of(json)));
    if (status != NativeEncoding::Ready && status != NativeEncoding::DecodeFailed) {
        outcome.native_status = status;
    }
    bool written = status == NativeEncoding::Ready && write_export_buffer(host, name, json, outcome);
    release_artifact_bytes(json.data);
    if (!written) { return false; }
    if (!relocations) { return true; }
    name.length = stem.length;
    export_ascii(name, ".reloc");
    RelocationText encoded = encode_owner_relocations(code);
    if (encoded.failed != 0) {
        outcome.io_kind = 2;
        outcome.io_status = 8;
        return false;
    }
    written = write_export_bytes(host, name, ExportSpan(encoded.bytes.data, encoded.bytes.length), outcome);
    release_artifact_bytes(encoded.bytes.data);
    return written;
}

bool export_named_native<const N:u32 in {4,5,7,8,10}>(ExportHost host, ExportSpan stem, read array<u8,N> suffix,
    address code, bool relocations, inout ExportOutcome outcome) on cpu
    requires nonzero(host.native.decode) requires nonzero(host.native.origin) {
    ExportSpan name = stem;
    export_ascii(name, suffix);
    return export_native(host, name, code, relocations, outcome);
}

bool export_cpu_sort(ExportHost host, ExportSpan name, ImageStage stage, inout ExportOutcome outcome) on cpu
    requires nonzero(host.native.decode) requires nonzero(host.native.origin) {
    if (!export_native(host, name, stage.initialize.data, true, outcome)) { return false; }
    u64 remaining = stage.initialize.length - 1u64;
    u64 key = 0u64;
    while (remaining != 0u64) {
        address code = unsafe_address(address_bits(stage.initialize.data) + remaining * stage.stride);
        if (!export_native(host, export_key_name(name, key), code, false, outcome)) { return false; }
        remaining -= 1u64;
        key += 1u64;
    }
    return export_named_native(host, name, ".histogram", stage.first, false, outcome)
        && export_named_native(host, name, ".scatter", stage.second, false, outcome)
        && export_named_native(host, name, ".gather", stage.third, false, outcome);
}

bool export_cpu_element(ExportHost host, ExportSpan name, ImageStage stage, bool custom_scan, inout ExportOutcome outcome) on cpu
    requires nonzero(host.native.decode) requires nonzero(host.native.origin) {
    if (!export_native(host, name, stage.first, true, outcome)) { return false; }
    if (stage.continuation == ImageContinuation::ReductionTail) {
        return export_named_native(host, name, ".tail", stage.second, true, outcome);
    }
    if (stage.continuation == ImageContinuation::ScanAdd) {
        return export_named_native(host, name, ".add", stage.second, false, outcome);
    }
    if (stage.continuation == ImageContinuation::CompactScatter) {
        return export_named_native(host, name, ".scatter", stage.second, false, outcome);
    }
    if (stage.continuation == ImageContinuation::SegmentedFinish) {
        return export_named_native(host, name, ".finish", stage.second, false, outcome);
    }
    if (stage.continuation == ImageContinuation::Scan) {
        if (!export_named_native(host, name, ".prefix", stage.second, true, outcome)) { return false; }
        if (custom_scan) { return export_named_native(host, name, ".add", stage.third, true, outcome); }
        return export_named_native(host, name, ".finish", stage.third, true, outcome);
    }
    return true;
}

bool export_cpu_image(ExportHost host, ExportSpan stem, address image, u64 count, inout ExportOutcome outcome) on cpu
    requires nonzero(host.cpu_stage) requires nonzero(host.native.decode) requires nonzero(host.native.origin) {
    u64 index = 0u64;
    while (index < count) {
        ExportCpuStage stage = host.cpu_stage(image, index);
        ExportSpan name = export_stage_name(stem, index);
        if (stage.image.kind == ImageStageKind::Sort) {
            if (!export_cpu_sort(host, name, stage.image, outcome)) { return false; }
        } else if (!export_cpu_element(host, name, stage.image, stage.custom_scan, outcome)) {
            return false;
        }
        index += 1u64;
    }
    return true;
}

bool export_target(ExportHost host, ExportSpan stem, ExportTarget target, inout ArtifactBuffer layout, inout ExportOutcome outcome) on cpu
    requires nonzero(host.open_image) requires nonzero(host.close_image)
    requires nonzero(host.gpu.stage) requires nonzero(host.gpu.words)
    requires nonzero(host.spirv_error)
    requires nonzero(host.cpu_stage)
    requires nonzero(host.native.decode) requires nonzero(host.native.origin) {
    let image = host.open_image(host.context, target);
    if (image.data == address()) { return false; }
    bool written = false;
    if (target == ExportTarget::Gpu) {
        written = export_gpu_image(host, stem, image.data, image.length, layout, outcome);
    } else {
        written = export_cpu_image(host, stem, image.data, image.length, outcome);
    }
    host.close_image(host.context);
    return written;
}

void export_selected(ExportTarget target, ExportSpan stem, ExportHost host, inout ArtifactBuffer layout, inout ExportOutcome outcome) on cpu
    requires nonzero(host.open_image) requires nonzero(host.close_image)
    requires nonzero(host.gpu.stage) requires nonzero(host.gpu.words)
    requires nonzero(host.spirv_error)
    requires nonzero(host.cpu_stage)
    requires nonzero(host.native.decode) requires nonzero(host.native.origin)
    requires nonzero(host.layout_json) {
    if (target != ExportTarget::Cpu && !export_target(host, stem, ExportTarget::Gpu, layout, outcome)) { return; }
    if (target != ExportTarget::Gpu && !export_target(host, stem, ExportTarget::Cpu, layout, outcome)) { return; }
    ExportSpan file = stem;
    export_ascii(file, ".layout");
    if (write_export_buffer(host, file, layout, outcome)) {
        layout.length = 0u64;
        host.layout_json(host.context, buffer_sink(address_of(layout)));
        export_ascii(file, ".json");
        write_export_buffer(host, file, layout, outcome);
    }
}

extern "C" ExportOutcome export_program_artifacts(ExportTarget target, ExportSpan name, u64 ordinal, ExportHost host) on cpu
    requires nonzero(host.open_image) requires nonzero(host.close_image)
    requires nonzero(host.gpu.stage) requires nonzero(host.gpu.words)
    requires nonzero(host.spirv_error)
    requires nonzero(host.cpu_stage)
    requires nonzero(host.native.decode) requires nonzero(host.native.origin)
    requires nonzero(host.layout_json) {
    ExportOutcome outcome = ExportOutcome(0, 0, NativeEncoding::Ready);
    // The largest suffix contains three decimal u64s and fixed punctuation.
    address names = alloc_bytes(name.length + 85u64);
    if (names == address()) {
        outcome.io_kind = 1;
        outcome.io_status = 8;
        return outcome;
    }
    ExportSpan stem = ExportSpan(names, 0u64);
    export_stem(stem, name, ordinal);
    ArtifactBuffer layout = ArtifactBuffer(address(), 0u64, 0u64, false);
    append_encoded(address_of(layout), host.layout.data, host.layout.length);
    export_selected(target, stem, host, layout, outcome);
    release_artifact_bytes(layout.data);
    free_bytes(names);
    return outcome;
}

void command_message<const N:u32>(address context, cfn<void,address,address,u64> emit, read array<u8,N> text) on cpu
    requires nonzero(emit) {
    emit(context, address_of(text[0]), u64(N));
}

bool bind_runner_files(address arguments, u64 first, RunnerProgram shape, RunnerCommandHost host) on cpu
    requires nonzero(host.texture_elements) requires nonzero(host.bind) {
    u64 cursor = first;
    u64 dataset = 0u64;
    while (dataset < shape.datasets) {
        CommandArgument argument = argument_at(arguments, cursor);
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
    requires nonzero(host.prepare) requires nonzero(host.named_error)
    requires nonzero(host.texture_elements) requires nonzero(host.uniform_elements)
    requires nonzero(host.bind) requires nonzero(host.keep_output) requires nonzero(host.begin)
    requires nonzero(host.run_cpu) requires nonzero(host.run_gpu)
    requires nonzero(host.make_output_dir) requires nonzero(host.write_output) requires nonzero(host.finish) {
    u64 first = 0u64;
    u32 timestamps = 0;
    if (count != 0u64) {
        CommandArgument initial = argument_at(arguments, 0u64);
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
brun [--gpu-timestamps] <cpu|gpu> <module.b> <program> <module-root> <output-directory> <binding.bldata|:count>... [texture.bltex...] [-- value...]
brun [--gpu-timestamps] gpu-image <file.bll|package.blplugin> <entry> <output-directory> <binding.bldata|:count>... [texture.bltex...] [-- value...]");
        return;
    }
    CommandArgument backend = argument_at(arguments, first);
    bool image = is_token(backend, "gpu-image");
    bool gpu = image || is_token(backend, "gpu");
    if (!gpu && !is_token(backend, "cpu")) {
        command_message(host.context, host.diagnostic, "执行入口需选 cpu、gpu 或 gpu-image");
        return;
    }
    if (!gpu && timestamps != 0) {
        command_message(host.context, host.diagnostic, "--gpu-timestamps只用于gpu执行");
        return;
    }
    u64 module_index = first + 1u64;
    u64 name = first + 2u64;
    u64 root = first + 3u64;
    u64 output = root + u64(!image);
    if (count <= module_index) {
        command_message(host.context, host.diagnostic, "缺少模块或 GPU 库路径");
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
    if (!image && count <= root) {
        command_message(host.context, host.diagnostic, "缺少模块根目录");
        return;
    }
    if (count <= output) {
        command_message(host.context, host.diagnostic, "缺少输出目录");
        return;
    }
    RunnerProgram shape = RunnerProgram(0u64, 0u64, 0u64, 0u64);
    RunnerProgramStatus status = host.prepare(host.context, module_index, root, name, u32(image), address_of(shape));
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
    // The selected input supplies the output record only on Ready.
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

void query_literal<const N:u32>(ArtifactSink sink,read array<u8,N> text) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(text[0]),u64(N));
}
void query_raw(ArtifactSink sink,EncodedBytes text) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,text.data,text.length);
}

void render_compile_error_into(CompileError error, EncodedBytes argument, ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    if (error == CompileError::MissingResourceOperand) {
        query_raw(sink, argument);
        query_literal(sink, "缺少参数");
    } else if (error == CompileError::ResourceText) {
        query_literal(sink, "编译资源参数不是UTF-8文本");
    } else if (error == CompileError::DuplicateJobs) {
        query_literal(sink, "--jobs不能重复指定");
    } else if (error == CompileError::DuplicateCpus) {
        query_literal(sink, "--cpus不能重复指定");
    } else if (error == CompileError::DuplicateParameterLimit) {
        query_literal(sink, "--max-parameter-bytes不能重复指定");
    } else if (error == CompileError::EmptyNumber) {
        query_literal(sink, "cannot parse integer from empty string");
    } else if (error == CompileError::InvalidNumber) {
        query_literal(sink, "invalid digit found in string");
    } else if (error == CompileError::Overflow) {
        query_literal(sink, "number too large to fit in target type");
    } else if (error == CompileError::ZeroJobs) {
        query_literal(sink, "number would be zero for non-zero type");
    } else if (error == CompileError::CpuSyntax) {
        query_literal(sink, "CPU写为组:编号");
    } else if (error == CompileError::ResourceConflict) {
        query_literal(sink, "--jobs与--cpus选择一种编译资源声明");
    } else if (error == CompileError::InputsUsage) {
        query_literal(sink, "用法：bc inputs <compiled.obj|entry.blbi>");
    } else if (error == CompileError::CommandText) {
        query_literal(sink, "命令不是UTF-8文本");
    } else if (error == CompileError::MissingSource) {
        query_literal(sink, "缺少 .b 文件");
    } else if (error == CompileError::UnknownCommand) {
        query_literal(sink, "未知命令 ");
        query_raw(sink, argument);
        query_literal(sink, "；编译使用 bc -c，链接使用 blink");
    } else if (error == CompileError::MissingOptionOperand) {
        query_literal(sink, "编译选项缺少参数");
    } else if (error == CompileError::OptionText) {
        query_literal(sink, "编译选项不是UTF-8文本");
    } else if (error == CompileError::UnknownOption) {
        query_literal(sink, "未知编译选项 ");
        query_raw(sink, argument);
    } else if (error == CompileError::EntryText) {
        query_literal(sink, "入口不是UTF-8文本");
    } else if (error == CompileError::InstanceText) {
        query_literal(sink, "实例不是UTF-8文本");
    } else if (error == CompileError::MissingOutput) {
        query_literal(sink, "缺少 -o 目标文件路径");
    } else if (error == CompileError::CodeUsage) {
        query_literal(sink, "usage: bc code <entry.blbi> [--observations <ranges.blcr>] [--source-range start:end] | bc code --image <deployment.blri> [--observations <ranges.blcr>] [--source-range start:end]");
    } else if (error == CompileError::ObjectCodeUsage) {
        query_literal(sink, "usage: bc code --object <compiled.obj> [--observations <ranges.blcf>] [--section number | --function exact-symbol] [--source-range start:end]");
    } else if (error == CompileError::IrUsage || error == CompileError::IrOption) {
        if (error == CompileError::IrOption) {
            query_literal(sink, "未知IR选项 ");
            query_raw(sink, argument);
            query_literal(sink, "；");
        }
        query_literal(sink, "用法：bc ir <module.b> [-I root] [--module | --program name | --entry name] [--function qualified-name | --stage index] [--import object|archive] [--instance name]");
    } else if (error == CompileError::IrModeRepeated) {
        query_literal(sink, "IR编译模式只能指定一次");
    } else if (error == CompileError::IrFunctionRepeated) {
        query_literal(sink, "--function不能重复指定");
    } else if (error == CompileError::IrStageRepeated) {
        query_literal(sink, "--stage不能重复指定");
    } else if (error == CompileError::IrFunctionMode) {
        query_literal(sink, "--function用于普通应用／模块，--stage用于--program");
    } else if (error == CompileError::IrStageMode) {
        query_literal(sink, "--stage需要--program");
    } else if (error == CompileError::IrInstanceMode) {
        query_literal(sink, "--instance用于模块；入口实例直接写在--entry／--program值中");
    } else if (error == CompileError::LayoutUsage || error == CompileError::LayoutOption) {
        if (error == CompileError::LayoutOption) {
            query_literal(sink, "未知布局选项 ");
            query_raw(sink, argument);
            query_literal(sink, "；");
        }
        query_literal(sink, "用法：bc layout <module.h|module.b> <type> [-I module-root] [--field path]");
    } else if (error == CompileError::X64Usage || error == CompileError::X64Option) {
        if (error == CompileError::X64Option) {
            query_literal(sink, "未知x64查询选项 ");
            query_raw(sink, argument);
            query_literal(sink, "；");
        }
        query_literal(sink, "用法：bc x64 <instruction-bytes> [--ip file-base-ip] [--offset bytes] [--length bytes]");
    } else if (error == CompileError::X64Repeated) {
        query_raw(sink, argument);
        query_literal(sink, "不能重复指定");
    } else if (error == CompileError::SpirvUsage) {
        query_literal(sink, "usage: bc spirv <module.spv>");
    } else if (error == CompileError::X64RangeStart) {
        query_literal(sink, "指令范围起点超出文件");
    } else if (error == CompileError::X64RangeOverflow) {
        query_literal(sink, "指令范围溢出");
    } else if (error == CompileError::X64RangeOutside) {
        query_literal(sink, "指令范围超出文件");
    } else if (error == CompileError::BootstrapUsage) {
        query_literal(sink, "用法：bc bootstrap < request");
    }
}

extern "C" EncodedBytes format_compile_error(CompileError error, EncodedBytes argument) on cpu {
    ArtifactBuffer buf = ArtifactBuffer(address(), 0u64, 0u64, false);
    render_compile_error_into(error, argument, buffer_sink(address_of(buf)));
    u64 len = completed_artifact_length(address_of(buf));
    return EncodedBytes(buf.data, len);
}

void write_compile_help_stdout() on cpu {
    ArtifactBuffer buf = ArtifactBuffer(address(), 0u64, 0u64, false);
    query_literal(buffer_sink(address_of(buf)), "Blink compiler\nbc --version\nbc inputs <compiled.obj|entry.blbi>\nbc code <entry.blbi> [--observations <ranges.blcr>]\nbc code --image <deployment.blri> [--observations <ranges.blcr>]\nbc code --object <compiled.obj> [--observations <ranges.blcf>] [--section number | --function exact-symbol]\nbc x64 <instruction-bytes> [--ip file-base-ip] [--offset bytes] [--length bytes]\nbc spirv <module.spv>\nbc ir <module.b> [-I root] [--module | --program name | --entry name] [--function qualified-name | --stage index] [--import object|archive] [--instance name]\nbc layout <module.h|module.b> <type> [-I module-root] [--field path]\nGlobal compile options before command: [--jobs N | --cpus group:number,...] [--max-parameter-bytes N]\nbc -c <module.b> -o <output.obj> [-I module-root] [--entry main | --program name | --module] [--import module.obj|library.lib] [--instance function<args>]\nbc -c <module.b> --cpu|--gpu <program> -o <entry.blbi> [-I module-root] [--import module.obj|library.lib|package.blplugin]\nbc check <module.b> [module-root] [program<args>]\nbc build <module.b> <output-directory> [module-root] [program<args>]\nLink separately: blink <input.obj> -o <output.exe|output.dll>\nblink --bll <entry.blbi> -o <library.bll>\nblink --image <entry.blbi> [<module.obj|archive.lib|package.blplugin>...] -o <deployment.blri>\nblink --stack-report <application.obj|library.lib>... -o <report.txt> [--stack-budget bytes]\nBootstrap worker: BLINK_BOOTSTRAP_JOBSERVER=1 uses the inherited Cargo jobserver\n");
    u64 len = completed_artifact_length(address_of(buf));
    write_host_bytes(GetStdHandle(STD_OUTPUT_HANDLE), buf.data, len);
    release_artifact_bytes(buf.data);
}

extern "C" void release_cli_bytes(address data) on cpu {
    release_artifact_bytes(data);
}

enum ResourceOption:u32 { None=0; Jobs=1; Cpus=2; ParameterLimit=3; };

CompileError compile_number_error(NumberError error) on cpu {
    if (error == NumberError::Empty) { return CompileError::EmptyNumber; }
    if (error == NumberError::Invalid) { return CompileError::InvalidNumber; }
    if (error == NumberError::Overflow) { return CompileError::Overflow; }
    return CompileError::None;
}

ResourceOption resource_option(CommandArgument argument) on cpu {
    if (is_token(argument, "--jobs")) { return ResourceOption::Jobs; }
    if (is_token(argument, "--cpus")) { return ResourceOption::Cpus; }
    if (is_token(argument, "--max-parameter-bytes")) { return ResourceOption::ParameterLimit; }
    return ResourceOption::None;
}

CompileError parse_cpus(CommandArgument argument, inout OperandStore operands) on cpu {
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
        cli_push_cpu(operands.processors, u16(group.value), u8(number.value));
        begin = end + 1u64;
    }
    return CompileError::None;
}

CompileCommand early_command(CommandArgument argument) on cpu {
    if (is_token(argument, "inputs")) { return CompileCommand::Inputs; }
    if (is_token(argument, "x64")) { return CompileCommand::X64; }
    if (is_token(argument, "code")) { return CompileCommand::Code; }
    if (is_token(argument, "spirv")) { return CompileCommand::Spirv; }
    return CompileCommand::Unknown;
}

CompileCommand compiler_command(CommandArgument argument) on cpu {
    if (is_token(argument, "layout")) { return CompileCommand::Layout; }
    if (is_token(argument, "ir")) { return CompileCommand::Ir; }
    if (is_token(argument, "-c")) { return CompileCommand::Object; }
    if (is_token(argument, "check")) { return CompileCommand::Check; }
    if (is_token(argument, "build")) { return CompileCommand::Build; }
    if (is_token(argument, "bootstrap")) { return CompileCommand::BootstrapBuild; }
    return CompileCommand::Unknown;
}

CompileCommandLine parse_object_options(address arguments, u64 count, inout OperandStore operands, CompileCommandLine line) on cpu {
    CompileCommandLine result = line;
    u64 index = line.source_index + 1u64;
    while (index < count) {
        CommandArgument option = argument_at(arguments, index);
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
        CommandArgument argument = argument_at(arguments, operand);
        if (is_token(option, "-o")) { result.output_index = operand; }
        else if (is_token(option, "-I")) { result.root_index = operand; }
        else if (is_token(option, "--entry") || is_token(option, "--program") || is_token(option, "--gpu") || is_token(option, "--cpu")) {
            if (argument.text == 0u64) { result.error = CompileError::EntryText; return result; }
            if (!is_token(option, "--entry")) {
                if (result.mode != EntryMode::Module) {
                    if (is_token(option, "--gpu")) { result.mode = EntryMode::GpuProgram; }
                    else if (is_token(option, "--cpu")) { result.mode = EntryMode::CpuProgram; }
                    else { result.mode = EntryMode::Program; }
                    result.entry_index = operand;
                }
            } else if (result.mode == EntryMode::Application) {
                result.entry_index = operand;
            }
        } else if (is_token(option, "--import")) {
            cli_push_u64(operands.imports, operand);
        } else if (is_token(option, "--instance")) {
            if (argument.text == 0u64) { result.error = CompileError::InstanceText; return result; }
            cli_push_u64(operands.instances, operand);
        } else {
            result.error = CompileError::UnknownOption;
            return result;
        }
        index += 2u64;
    }
    if (result.output_index == count) { result.error = CompileError::MissingOutput; }
    return result;
}

CompileCommandLine parse_compile_arguments(address arguments, u64 count, inout OperandStore operands, u32 inherited) on cpu {
    CompileCommandLine result = CompileCommandLine(
        CompileCommand::Unknown, CompileError::None, CompileError::None, 0,
        0u64, count, count, count, count, count, EntryMode::Application, CompilerResources::Available, 0u64, 0u64);
    if (count == 0u64) { result.command = CompileCommand::Help; return result; }
    CommandArgument first = argument_at(arguments, 0u64);
    if (count == 1u64 && is_token(first, "--version")) { result.command = CompileCommand::Version; return result; }
    result.command = early_command(first);
    if (result.command != CompileCommand::Unknown) {
        if (result.command == CompileCommand::Inputs || result.command == CompileCommand::Spirv) {
            if (count == 2u64) { result.source_index = 1u64; }
            else {
                result.error = result.command == CompileCommand::Inputs ? CompileError::InputsUsage : CompileError::SpirvUsage;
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
        CommandArgument argument = argument_at(arguments, operand);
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
    CommandArgument command = argument_at(arguments, index);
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

void run_artifact_command(address paths, CompileCommandLine line, CompileDispatchHost host, inout DispatchOutcome outcome) on cpu
    requires nonzero(host.inputs) requires nonzero(host.spirv) {
    let path = path_at(paths, line.source_index);
    if (line.command == CompileCommand::Spirv) {
        let result = bootstrap.spirv_file::read_path(path.data, u64(path.length));
        if (result.result != bootstrap.spirv_file::FileResult::Report) {
            outcome.open_status = result.open_status;
            outcome.read_kind = result.read_error.kind;
            outcome.read_code = result.read_error.native_code;
        } else {
            host.spirv(host.context, result.report);
        }
        return;
    }
    let file = read_host_file(path.data, u64(path.length));
    let bytes = file.bytes;
    if (file.open_status != 0 || bytes.error.kind != 0) {
        outcome.open_status = file.open_status;
        outcome.read_kind = bytes.error.kind;
        outcome.read_code = bytes.error.native_code;
    } else {
        let artifact = EncodedBytes(bytes.data, bytes.length);
        let input = read_artifact_input(ReadBytes(bytes.data, bytes.length));
        array<u64,4> digest = array<u64,4>(0u64, 0u64, 0u64, 0u64);
        address fingerprint = address_of(digest[0]);
        if (input.record.present != 0u64) { sha256(bytes.data, bytes.length, fingerprint); }
        host.inputs(host.context, artifact, input, fingerprint);
    }
    if (bytes.data != address()) { release_host_bytes(bytes.data); }
}

u32 bootstrap_variable<const N:u32>(array<u8,N> name,address data,u32 capacity) on cpu {
    array<u16,N+1> wide=array<u16,N+1>(u16(0));
    for(index in 0..N){wide[index]=u16(name[index]);}
    return GetEnvironmentVariableW(address_of(wide[0]),data,capacity);
}

u32 inherited_bootstrap_resources() on cpu {
    array<u16,2> value=array<u16,2>(u16(0));
    let units=bootstrap_variable("BLINK_BOOTSTRAP_JOBSERVER",address_of(value[0]),2);
    return u32(units==1 && value[0]==u16(49));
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

struct BootstrapPlanOwner {
    address stdin_bytes;
    address library_bytes;
    Rows modules;
    Rows instances;
};

BootstrapPlanView empty_bootstrap_plan(BootstrapPlanKind kind, u32 status) on cpu {
    return BootstrapPlanView(address(), address(), 0u64, address(), 0u64, BootstrapBytes(address(), 0u64), kind, status);
}

// Counts and member indices are little-endian u64. Paths contain Windows
// UTF-16 code units and instance fields contain UTF-8 bytes.
BootstrapPlanKind decode_bootstrap_plan(BootstrapBytes bytes, inout Rows modules, inout Rows instances) on cpu {
    BootstrapReader reader = BootstrapReader(bytes.data, bytes.count, true);
    u64 units = bootstrap_number(reader);
    // Keep the released seed request layout: slot two is zero for compiler-only work.
    if (bootstrap_number(reader) != 0u64) { return BootstrapPlanKind::Invalid; }
    u64 unit = 0u64;
    while (unit < units) {
        BootstrapBytes source = bootstrap_field<2>(reader);
        BootstrapBytes root = bootstrap_field<2>(reader);
        BootstrapBytes output = bootstrap_field<2>(reader);
        BootstrapBytes dependencies = bootstrap_field<8>(reader);
        u64 count = bootstrap_number(reader);
        if (!reader.valid) { return BootstrapPlanKind::Invalid; }
        u64 inst_start = instances.count;
        u64 instance = 0u64;
        while (instance < count) {
            BootstrapBytes name = bootstrap_field<1>(reader);
            if (!reader.valid) { return BootstrapPlanKind::Invalid; }
            if (!cli_valid_utf8(name.data, name.count)) { return BootstrapPlanKind::Instance; }
            u64 bstride = size_of<BootstrapBytes>();
            cli_ensure_rows(instances, instances.count + 1u64, bstride);
            unsafe_position<BootstrapBytes>(cli_ptr_add(instances.data, instances.count * bstride)) = name;
            instances.count += 1u64;
            instance += 1u64;
        }
        u64 mstride = size_of<BootstrapModuleView>();
        cli_ensure_rows(modules, modules.count + 1u64, mstride);
        unsafe_position<BootstrapModuleView>(cli_ptr_add(modules.data, modules.count * mstride)) = BootstrapModuleView(
            source, root, output, dependencies, inst_start, count
        );
        modules.count += 1u64;
        unit += 1u64;
    }
    return reader.valid && reader.remaining == 0u64 ? BootstrapPlanKind::Complete : BootstrapPlanKind::Invalid;
}

extern "C" BootstrapPlanView load_bootstrap_plan() on cpu {
    let request = read_host_bytes(GetStdHandle(STD_INPUT_HANDLE));
    if (request.error.kind != 0) {
        if (request.data != address()) { release_host_bytes(request.data); }
        let status = request.error.kind == 4 ? request.error.native_code : (request.error.kind == 2 ? 8 : 534);
        return empty_bootstrap_plan(BootstrapPlanKind::Input, status);
    }
    Rows modules = empty_rows();
    Rows instances = empty_rows();
    let kind = decode_bootstrap_plan(BootstrapBytes(request.data, request.length), modules, instances);
    if (kind != BootstrapPlanKind::Complete) {
        release_host_bytes(request.data);
        free_bytes(modules.data);
        free_bytes(instances.data);
        return empty_bootstrap_plan(kind, 0);
    }
    let key = "BLINK_BOOTSTRAP_LIBRARY";
    let capacity = bootstrap_variable(key, address(), 0);
    if (capacity == 0) {
        u32 err = GetLastError();
        release_host_bytes(request.data);
        free_bytes(modules.data);
        free_bytes(instances.data);
        return empty_bootstrap_plan(BootstrapPlanKind::Library, err);
    }
    let lib_bytes = alloc_bytes(u64(capacity) * size_of<u16>());
    if (lib_bytes == address()) {
        release_host_bytes(request.data);
        free_bytes(modules.data);
        free_bytes(instances.data);
        return empty_bootstrap_plan(BootstrapPlanKind::Library, 8);
    }
    SetLastError(0);
    let written = bootstrap_variable(key, lib_bytes, capacity);
    let status = GetLastError();
    if (written >= capacity || status != 0) {
        free_bytes(lib_bytes);
        release_host_bytes(request.data);
        free_bytes(modules.data);
        free_bytes(instances.data);
        return empty_bootstrap_plan(BootstrapPlanKind::Library, status == 0 ? 122 : status);
    }
    let owner = alloc_bytes(size_of<BootstrapPlanOwner>());
    if (owner == address()) { abort_memory(); }
    unsafe_position<BootstrapPlanOwner>(owner) = BootstrapPlanOwner(request.data, lib_bytes, modules, instances);
    return BootstrapPlanView(
        owner, modules.data, modules.count, instances.data, instances.count,
        BootstrapBytes(lib_bytes, u64(written) * size_of<u16>()),
        BootstrapPlanKind::Complete, 0
    );
}

extern "C" void release_bootstrap_plan(address owner) on cpu {
    if (owner == address()) { return; }
    BootstrapPlanOwner plan = unsafe_position<BootstrapPlanOwner>(owner);
    if (plan.stdin_bytes != address()) { release_host_bytes(plan.stdin_bytes); }
    free_bytes(plan.library_bytes);
    free_bytes(plan.modules.data);
    free_bytes(plan.instances.data);
    free_bytes(owner);
}

CodeCommandLine parse_code_arguments(address arguments, u64 count) on cpu {
    CodeCommandLine line = CodeCommandLine(
        CodeInput::Entry, CodeQuery::Code, CompileError::CodeUsage, CodeSelector::Sections,
        1u64, count, 0u64, 0u64, 0u64);
    if (count <= 1u64) { return line; }
    CommandArgument input = argument_at(arguments, 1u64);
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
        CommandArgument option = argument_at(arguments, index);
        CommandArgument value = argument_at(arguments, operand);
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

IrCommandLine parse_ir_arguments(address arguments, u64 count, inout OperandStore operands) on cpu {
    IrCommandLine line = IrCommandLine(
        EntryMode::Module, CompileError::None, count, count, count, count, 0u64, 0u64, 0u64, 0u64);
    bool explicit_mode = false;
    bool has_instances = false;
    u64 index = 2u64;
    while (index < count) {
        CommandArgument option = argument_at(arguments, index);
        if (is_token(option, "--module")) {
            if (explicit_mode) { line.error = CompileError::IrModeRepeated; return line; }
            explicit_mode = true;
            index += 1u64;
            continue;
        }

        u64 operand = index + 1u64;
        if (operand == count || option.text == 0u64) { line.error = CompileError::IrUsage; return line; }
        CommandArgument value = argument_at(arguments, operand);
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
            cli_push_u64(operands.imports, operand);
            line.imports += 1u64;
        } else if (is_token(option, "--instance")) {
            if (value.text == 0u64) { line.error = CompileError::IrUsage; return line; }
            cli_push_u64(operands.instances, operand);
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
        CommandArgument option = argument_at(arguments, index);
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
        CommandArgument option = argument_at(arguments, index);
        if (option.text == 0u64) { return line; }
        bool ip = is_token(option, "--ip");
        bool offset = is_token(option, "--offset");
        bool length = is_token(option, "--length");
        line.error_index = index;
        if (!ip && !offset && !length) {
            line.error = CompileError::X64Option;
            return line;
        }
        CommandArgument value = argument_at(arguments, operand);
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

void query_text(ArtifactSink sink,CommandArgument text) on cpu requires nonzero(sink.append) {
    json_string(sink,EncodedBytes(text.bytes,text.length));
}
void query_optional(ArtifactSink sink,address args,u64 count,u64 index) on cpu requires nonzero(sink.append) {
    if(index==count){query_literal(sink,"null");}
    else{query_text(sink,argument_at(args,index));}
}
struct ResolvedPath {
    NativePath native;
    ArtifactBuffer encoded;
    u64 encoded_len;
    u32 valid_utf8;
};

ResolvedPath empty_resolved_path() on cpu {
    return ResolvedPath(NativePath(address(), address(), 0u64, 0), ArtifactBuffer(address(), 0u64, 0u64, false), 0u64, 1);
}

void release_resolved_path(inout ResolvedPath p) on cpu {
    release_native_path(p.native);
    release_artifact_bytes(p.encoded.data);
    p = empty_resolved_path();
}

void append_u8_byte(ArtifactSink sink, u8 b) on cpu requires nonzero(sink.append) {
    array<u8,1> one = array<u8,1>(b);
    sink.append(sink.context, address_of(one[0]), 1u64);
}

u32 encode_utf16_as_wtf8(address units_ptr, u64 units_len, ArtifactSink sink, bool lossy) on cpu
    requires nonzero(sink.append) {
    u32 valid = 1;
    u64 i = 0u64;
    while (i < units_len) {
        u32 u = u32(unsafe_position<u16>(cli_ptr_add(units_ptr, i * 2u64)));
        if (u < 128) {
            append_u8_byte(sink, u8(u));
            i += 1u64;
        } else if (u < 2048) {
            array<u8,2> out = array<u8,2>(u8(192 | (u >> 6)), u8(128 | (u & 63)));
            sink.append(sink.context, address_of(out[0]), 2u64);
            i += 1u64;
        } else if (u >= 55296 && u <= 56319 && i + 1u64 < units_len) {
            u32 u2 = u32(unsafe_position<u16>(cli_ptr_add(units_ptr, (i + 1u64) * 2u64)));
            if (u2 >= 56320 && u2 <= 57343) {
                u32 cp = 65536 + ((u - 55296) << 10) + (u2 - 56320);
                array<u8,4> out = array<u8,4>(
                    u8(240 | (cp >> 18)),
                    u8(128 | ((cp >> 12) & 63)),
                    u8(128 | ((cp >> 6) & 63)),
                    u8(128 | (cp & 63))
                );
                sink.append(sink.context, address_of(out[0]), 4u64);
                i += 2u64;
            } else {
                valid = 0;
                u32 code = lossy ? 65533 : u;
                array<u8,3> out = array<u8,3>(
                    u8(224 | (code >> 12)),
                    u8(128 | ((code >> 6) & 63)),
                    u8(128 | (code & 63))
                );
                sink.append(sink.context, address_of(out[0]), 3u64);
                i += 1u64;
            }
        } else if (u >= 55296 && u <= 57343) {
            valid = 0;
            u32 code = lossy ? 65533 : u;
            array<u8,3> out = array<u8,3>(
                u8(224 | (code >> 12)),
                u8(128 | ((code >> 6) & 63)),
                u8(128 | (code & 63))
            );
            sink.append(sink.context, address_of(out[0]), 3u64);
            i += 1u64;
        } else {
            array<u8,3> out = array<u8,3>(
                u8(224 | (u >> 12)),
                u8(128 | ((u >> 6) & 63)),
                u8(128 | (u & 63))
            );
            sink.append(sink.context, address_of(out[0]), 3u64);
            i += 1u64;
        }
    }
    return valid;
}

bool canonicalize_query_path(address paths, u64 arg_index, inout ResolvedPath out, inout DispatchOutcome outcome) on cpu {
    CommandLineSpan raw = path_at(paths, arg_index);
    NativePath np = canonicalize_path(raw.data, u64(raw.length), address(), 0);
    if (np.status != 0) {
        outcome.open_status = np.status;
        return false;
    }
    ArtifactBuffer buf = ArtifactBuffer(address(), 0u64, 0u64, false);
    u32 valid = encode_utf16_as_wtf8(np.name, np.units, buffer_sink(address_of(buf)), false);
    u64 len = completed_artifact_length(address_of(buf));
    out = ResolvedPath(np, buf, len, valid);
    return true;
}

bool derive_parent_query_path(read ResolvedPath source, CompileError usage_error, inout ResolvedPath out, inout DispatchOutcome outcome) on cpu {
    u64 plen = canonical_parent_length(UnitSpan(source.native.name, source.native.units));
    if (plen == 0u64) {
        outcome.error = usage_error;
        outcome.error_index = 0u64;
        return false;
    }
    ArtifactBuffer buf = ArtifactBuffer(address(), 0u64, 0u64, false);
    u32 valid = encode_utf16_as_wtf8(source.native.name, plen, buffer_sink(address_of(buf)), false);
    u64 len = completed_artifact_length(address_of(buf));
    // Borrow source.native.name with empty allocation so release_native_path is a no-op.
    out = ResolvedPath(NativePath(source.native.name, address(), plen, 0), buf, len, valid);
    return true;
}

bool write_stdout_bytes(address data, u64 length, inout DispatchOutcome outcome) on cpu {
    if (length == 0u64) { return true; }
    HostWriteResult written = write_host_bytes(GetStdHandle(STD_OUTPUT_HANDLE), data, length);
    if (written.kind != HostWriteKind::Written) {
        outcome.io_kind = u32(written.kind);
        outcome.io_status = written.status;
        return false;
    }
    return true;
}

void write_version_stdout(EncodedBytes version, inout DispatchOutcome outcome) on cpu {
    ArtifactBuffer buf = ArtifactBuffer(address(), 0u64, 0u64, false);
    ArtifactSink sink = buffer_sink(address_of(buf));
    query_literal(sink, "Blink compiler ");
    query_raw(sink, version);
    query_literal(sink, "\n");
    u64 len = completed_artifact_length(address_of(buf));
    write_stdout_bytes(buf.data, len, outcome);
    release_artifact_bytes(buf.data);
}

void write_checked_library_stdout(address paths, u64 source_index, inout DispatchOutcome outcome) on cpu {
    CommandLineSpan raw = path_at(paths, source_index);
    ArtifactBuffer buf = ArtifactBuffer(address(), 0u64, 0u64, false);
    ArtifactSink sink = buffer_sink(address_of(buf));
    query_literal(sink, "library ");
    encode_utf16_as_wtf8(raw.data, u64(raw.length), sink, true);
    query_literal(sink, " checked\n");
    u64 len = completed_artifact_length(address_of(buf));
    write_stdout_bytes(buf.data, len, outcome);
    release_artifact_bytes(buf.data);
}

void query_path_text(ArtifactSink sink, read ResolvedPath value) on cpu requires nonzero(sink.append) {
    if (value.valid_utf8 == 0) { query_literal(sink, "null"); }
    else { json_string(sink, EncodedBytes(value.encoded.data, value.encoded_len)); }
}

void query_paths(ArtifactSink sink, read ResolvedPath source, read ResolvedPath root) on cpu requires nonzero(sink.append) {
    query_literal(sink, "\"source_path\":");
    query_path_text(sink, source);
    query_literal(sink, ",\"source_path_encoded_bytes\":");
    json_hex(sink, EncodedBytes(source.encoded.data, source.encoded_len));
    query_literal(sink, ",\"module_root\":");
    query_path_text(sink, root);
    query_literal(sink, ",\"module_root_encoded_bytes\":");
    json_hex(sink, EncodedBytes(root.encoded.data, root.encoded_len));
}

void query_ip(ArtifactSink sink, u64 ip) on cpu requires nonzero(sink.append) {
    array<u8,16> digits;
    for (i in 0..16) {
        u8 digit = u8((ip >> u64(60 - i * 4)) & 15u64);
        digits[i] = digit < 10 ? digit + u8(48) : digit + u8(87);
    }
    query_literal(sink, "\"0x");
    sink.append(sink.context, address_of(digits[0]), 16u64);
    query_literal(sink, "\"");
}

bool read_query_file(address paths, u64 index, inout HostBytes out, inout DispatchOutcome outcome) on cpu {
    let path = path_at(paths, index);
    let file = read_host_file(path.data, u64(path.length));
    if (file.open_status != 0 || file.bytes.error.kind != 0) {
        if (file.bytes.data != address()) { release_host_bytes(file.bytes.data); }
        outcome.open_status = file.open_status;
        outcome.read_kind = file.bytes.error.kind;
        outcome.read_code = file.bytes.error.native_code;
        return false;
    }
    out = file.bytes;
    return true;
}

void code_query(address args, address paths, u64 count, CompileDispatchHost host, ArtifactSink sink, inout DispatchOutcome outcome) on cpu
    requires nonzero(sink.append) requires nonzero(host.code) {
    CodeCommandLine line = parse_code_arguments(args, count);
    if (line.error != CompileError::None) {
        outcome.error = line.error;
        outcome.error_index = line.source_index;
        return;
    }
    HostBytes input_bytes = HostBytes(address(), 0u64, HostReadError(0, 0));
    HostBytes obs_bytes = HostBytes(address(), 0u64, HostReadError(0, 0));
    bool observed = line.observations_index != count;
    if (line.input == CodeInput::Object && !read_query_file(paths, line.source_index, input_bytes, outcome)) { return; }
    if (observed && !read_query_file(paths, line.observations_index, obs_bytes, outcome)) {
        if (input_bytes.data != address()) { release_host_bytes(input_bytes.data); }
        return;
    }
    bool source = line.query == CodeQuery::Source;
    CodeOperation operation;
    if (line.input == CodeInput::Image) {
        if (!read_query_file(paths, line.source_index, input_bytes, outcome)) {
            if (obs_bytes.data != address()) { release_host_bytes(obs_bytes.data); }
            return;
        }
        operation = source ? CodeOperation::ImageSource : CodeOperation::ImageCode;
    } else if (line.input == CodeInput::Object) {
        operation = source ? CodeOperation::ObjectSource : (observed ? CodeOperation::ObjectObservedCode : CodeOperation::ObjectCode);
    } else {
        operation = source ? CodeOperation::EntrySource : CodeOperation::EntryCode;
    }
    QueryValue value = host.code(
        host.context,
        CodeRequest(operation, line.selector, line.source_index, line.selected, line.range_start, line.range_end),
        EncodedBytes(input_bytes.data, input_bytes.length),
        EncodedBytes(obs_bytes.data, obs_bytes.length),
        u32(observed)
    );
    if (input_bytes.data != address()) { release_host_bytes(input_bytes.data); }
    if (obs_bytes.data != address()) { release_host_bytes(obs_bytes.data); }
    if (value.ready == 0) { return; }
    query_raw(sink, value.json);
    query_literal(sink, "\n");
}

void x64_query(address args, address paths, u64 count, CompileDispatchHost host, ArtifactSink sink, inout DispatchOutcome outcome) on cpu
    requires nonzero(sink.append) requires nonzero(host.x64) {
    if (count < 2u64) { outcome.error = CompileError::X64Usage; outcome.error_index = 0u64; return; }
    ResolvedPath source = empty_resolved_path();
    if (!canonicalize_query_path(paths, 1u64, source, outcome)) { return; }
    X64CommandLine line = parse_x64_arguments(args, count);
    if (line.error != CompileError::None) {
        outcome.error = line.error;
        outcome.error_index = line.error_index;
        release_resolved_path(source);
        return;
    }
    HostBytes file_bytes = HostBytes(address(), 0u64, HostReadError(0, 0));
    if (!read_query_file(paths, 1u64, file_bytes, outcome)) {
        release_resolved_path(source);
        return;
    }
    X64Range range = resolve_x64_range(line, file_bytes.length);
    if (range.error != CompileError::None) {
        if (file_bytes.data != address()) { release_host_bytes(file_bytes.data); }
        outcome.error = range.error;
        outcome.error_index = line.error_index;
        release_resolved_path(source);
        return;
    }
    u64 slice_len = range.end - line.offset;
    address slice_ptr = slice_len != 0u64 ? cli_ptr_add(file_bytes.data, line.offset) : address();
    QueryValue value = host.x64(host.context, EncodedBytes(slice_ptr, slice_len), range.start_ip);
    if (file_bytes.data != address()) { release_host_bytes(file_bytes.data); }
    if (value.ready == 0) { release_resolved_path(source); return; }
    query_literal(sink, "{\"kind\":\"x64_query\",\"source_path\":");
    query_path_text(sink, source);
    query_literal(sink, ",\"source_path_encoded_bytes\":");
    json_hex(sink, EncodedBytes(source.encoded.data, source.encoded_len));
    query_literal(sink, ",\"file_base_ip\":");
    query_ip(sink, line.ip);
    query_literal(sink, ",\"offset_bytes\":");
    decimal(sink, line.offset);
    query_literal(sink, ",\"length_bytes\":");
    decimal(sink, slice_len);
    query_literal(sink, ",\"decode\":");
    query_raw(sink, value.json);
    query_literal(sink, "}\n");
    release_resolved_path(source);
}

void layout_query(address args, address paths, u64 first_arg, u64 count, u64 total_count, CompileDispatchHost host, ArtifactSink sink, inout DispatchOutcome outcome) on cpu
    requires nonzero(sink.append) requires nonzero(host.layout) {
    if (count < 2u64) { outcome.error = CompileError::LayoutUsage; outcome.error_index = 0u64; return; }
    ResolvedPath source = empty_resolved_path();
    if (!canonicalize_query_path(paths, 1u64, source, outcome)) { return; }
    LayoutCommandLine line = parse_layout_arguments(args, count);
    if (line.error != CompileError::None) {
        outcome.error = line.error;
        outcome.error_index = line.error_index;
        release_resolved_path(source);
        return;
    }
    ResolvedPath root = empty_resolved_path();
    bool root_ok = line.root_index != count
        ? canonicalize_query_path(paths, line.root_index, root, outcome)
        : derive_parent_query_path(source, CompileError::LayoutUsage, root, outcome);
    if (!root_ok) {
        release_resolved_path(source);
        return;
    }
    u64 field_arg = line.field_index < count ? first_arg + line.field_index : total_count;
    QueryValue value = host.layout(
        host.context,
        OutputDirectory(source.native.name, source.native.units),
        OutputDirectory(root.native.name, root.native.units),
        first_arg + 2u64,
        field_arg,
        total_count
    );
    if (value.ready == 0) {
        release_resolved_path(root);
        release_resolved_path(source);
        return;
    }
    query_literal(sink, "{\"kind\":\"type_layout\",\"phase\":\"checked_type\",");
    query_paths(sink, source, root);
    query_literal(sink, ",\"request\":");
    query_text(sink, argument_at(args, 2u64));
    query_literal(sink, ",\"root_type\":");
    json_string(sink, value.name);
    query_literal(sink, ",\"field\":");
    query_optional(sink, args, count, line.field_index);
    query_literal(sink, ",\"offset_bytes\":");
    decimal(sink, value.offset);
    query_literal(sink, ",\"layout\":");
    query_raw(sink, value.json);
    query_literal(sink, " }\n");
    release_resolved_path(root);
    release_resolved_path(source);
}

void release_resolved_rows(inout Rows rows) on cpu {
    u64 stride = size_of<ResolvedPath>();
    u64 i = 0u64;
    while (i < rows.count) {
        address slot = cli_ptr_add(rows.data, i * stride);
        ResolvedPath p = unsafe_position<ResolvedPath>(slot);
        release_resolved_path(p);
        i += 1u64;
    }
    free_bytes(rows.data);
    rows = empty_rows();
}

void ir_query(address args, address paths, u64 first_arg, u64 count, CompileDispatchHost host, ArtifactSink sink, inout DispatchOutcome outcome) on cpu
    requires nonzero(sink.append) requires nonzero(host.import_interface) requires nonzero(host.ir) {
    if (count < 2u64) { outcome.error = CompileError::IrUsage; outcome.error_index = 0u64; return; }
    ResolvedPath source = empty_resolved_path();
    if (!canonicalize_query_path(paths, 1u64, source, outcome)) { return; }
    OperandStore operands = empty_operands();
    IrCommandLine line = parse_ir_arguments(args, count, operands);
    Rows resolved_imports = empty_rows();
    u64 rstride = size_of<ResolvedPath>();
    u64 index = 0u64;
    // Canonicalize imports observed before a later syntax error.
    while (index < line.imports) {
        u64 arg_idx = unsafe_position<u64>(cli_ptr_add(operands.imports.data, index * 8u64));
        ResolvedPath imp = empty_resolved_path();
        if (!canonicalize_query_path(paths, arg_idx, imp, outcome)) {
            release_resolved_rows(resolved_imports);
            release_resolved_path(source);
            free_operands(operands);
            return;
        }
        cli_ensure_rows(resolved_imports, resolved_imports.count + 1u64, rstride);
        unsafe_position<ResolvedPath>(cli_ptr_add(resolved_imports.data, resolved_imports.count * rstride)) = imp;
        resolved_imports.count += 1u64;
        index += 1u64;
    }
    if (line.error != CompileError::None) {
        outcome.error = line.error;
        outcome.error_index = line.error_index;
        release_resolved_rows(resolved_imports);
        release_resolved_path(source);
        free_operands(operands);
        return;
    }
    ResolvedPath root = empty_resolved_path();
    bool root_ok = line.root_index != count
        ? canonicalize_query_path(paths, line.root_index, root, outcome)
        : derive_parent_query_path(source, CompileError::IrUsage, root, outcome);
    if (!root_ok) {
        release_resolved_rows(resolved_imports);
        release_resolved_path(source);
        free_operands(operands);
        return;
    }
    index = 0u64;
    while (index < line.imports) {
        ResolvedPath imp = unsafe_position<ResolvedPath>(cli_ptr_add(resolved_imports.data, index * rstride));
        if (host.import_interface(host.context, OutputDirectory(imp.native.name, imp.native.units)) == 0) {
            release_resolved_path(root);
            release_resolved_rows(resolved_imports);
            release_resolved_path(source);
            free_operands(operands);
            return;
        }
        index += 1u64;
    }
    QueryValue value = host.ir(
        host.context,
        OutputDirectory(source.native.name, source.native.units),
        OutputDirectory(root.native.name, root.native.units),
        IrSelection(line.mode, first_arg, count, line.entry_index, line.function_index, line.stage, line.has_stage),
        operands.instances.data,
        operands.instances.count
    );
    if (value.ready == 0) {
        release_resolved_path(root);
        release_resolved_rows(resolved_imports);
        release_resolved_path(source);
        free_operands(operands);
        return;
    }
    query_literal(sink, "{\"kind\":\"ir_query\",\"phase\":");
    if (line.mode == EntryMode::Application) { query_literal(sink, "\"finalized_application_ir\","); }
    else if (line.mode == EntryMode::Program) { query_literal(sink, "\"optimized_program_ir\","); }
    else { query_literal(sink, "\"finalized_module_ir\","); }
    query_paths(sink, source, root);
    query_literal(sink, ",\"mode\":");
    if (line.mode == EntryMode::Application) { query_literal(sink, "\"application\""); }
    else if (line.mode == EntryMode::Program) { query_literal(sink, "\"program\""); }
    else { query_literal(sink, "\"module\""); }
    query_literal(sink, ",\"entry\":");
    if (line.entry_index == count || argument_at(args, line.entry_index).length == 0u64) { query_literal(sink, "null"); }
    else { query_text(sink, argument_at(args, line.entry_index)); }
    query_literal(sink, ",\"function\":");
    query_optional(sink, args, count, line.function_index);
    query_literal(sink, ",\"stage\":");
    if (line.has_stage == 0u64) { query_literal(sink, "null"); }
    else { decimal(sink, line.stage); }
    query_literal(sink, ",\"imports\":[");
    index = 0u64;
    while (index < line.imports) {
        if (index != 0u64) { query_literal(sink, ","); }
        ResolvedPath imp = unsafe_position<ResolvedPath>(cli_ptr_add(resolved_imports.data, index * rstride));
        query_path_text(sink, imp);
        index += 1u64;
    }
    query_literal(sink, "],\"imports_encoded_bytes\":[");
    index = 0u64;
    while (index < line.imports) {
        if (index != 0u64) { query_literal(sink, ","); }
        ResolvedPath imp = unsafe_position<ResolvedPath>(cli_ptr_add(resolved_imports.data, index * rstride));
        json_hex(sink, EncodedBytes(imp.encoded.data, imp.encoded_len));
        index += 1u64;
    }
    query_literal(sink, "],\"instances\":[");
    index = 0u64;
    while (index < line.instances) {
        if (index != 0u64) { query_literal(sink, ","); }
        u64 inst_idx = unsafe_position<u64>(cli_ptr_add(operands.instances.data, index * 8u64));
        query_text(sink, argument_at(args, inst_idx));
        index += 1u64;
    }
    query_literal(sink, "],\"ir\":");
    query_raw(sink, value.json);
    query_literal(sink, "}\n");
    release_resolved_path(root);
    release_resolved_rows(resolved_imports);
    release_resolved_path(source);
    free_operands(operands);
}

void run_observation_query_in(CompileCommand command, address arguments, address paths, u64 first_arg, u64 total_count,
    CompileDispatchHost host, inout DispatchOutcome outcome) on cpu
    requires nonzero(host.import_interface) requires nonzero(host.code) requires nonzero(host.ir)
    requires nonzero(host.layout) requires nonzero(host.x64) {
    ArtifactBuffer out = ArtifactBuffer(address(), 0u64, 0u64, false);
    ArtifactSink sink = buffer_sink(address_of(out));
    address sub_args = cli_ptr_add(arguments, first_arg * size_of<CommandArgument>());
    address sub_paths = cli_ptr_add(paths, first_arg * size_of<CommandLineSpan>());
    u64 sub_count = total_count - first_arg;
    if (command == CompileCommand::Code) { code_query(sub_args, sub_paths, sub_count, host, sink, outcome); }
    else if (command == CompileCommand::X64) { x64_query(sub_args, sub_paths, sub_count, host, sink, outcome); }
    else if (command == CompileCommand::Layout) { layout_query(sub_args, sub_paths, first_arg, sub_count, total_count, host, sink, outcome); }
    else { ir_query(sub_args, sub_paths, first_arg, sub_count, host, sink, outcome); }
    if (outcome.error != CompileError::None) {
        outcome.error_index += first_arg;
        release_artifact_bytes(out.data);
        return;
    }
    if (outcome.open_status != 0 || outcome.read_kind != 0) {
        release_artifact_bytes(out.data);
        return;
    }
    u64 len = completed_artifact_length(address_of(out));
    if (len > 0u64) {
        write_stdout_bytes(out.data, len, outcome);
    }
    release_artifact_bytes(out.data);
}

void run_object_command_in(address paths, read CompileCommandLine line, CliOperands view,
    CompileDispatchHost host, inout DispatchOutcome outcome) on cpu
    requires nonzero(host.import_interface) requires nonzero(host.compile_object) {
    // Imports preceding a syntax error keep their original I/O order.
    u64 cursor = 0u64;
    while (cursor < view.import_count) {
        u64 arg_idx = unsafe_position<u64>(cli_ptr_add(view.imports, cursor * size_of<u64>()));
        CommandLineSpan raw = path_at(paths, arg_idx);
        if (host.import_interface(host.context, OutputDirectory(raw.data, u64(raw.length))) == 0) { return; }
        cursor += 1u64;
    }
    if (line.error != CompileError::None) {
        outcome.error = line.error;
        outcome.error_index = line.error_index;
        return;
    }
    CompileCommandLine copy_line = line;
    CliOperands copy_view = view;
    host.compile_object(host.context, address_of(copy_line), address_of(copy_view));
}

void release_saved_descriptions(inout Rows descriptions) on cpu {
    u64 stride = size_of<EncodedBytes>();
    u64 i = 0u64;
    while (i < descriptions.count) {
        EncodedBytes item = unsafe_position<EncodedBytes>(cli_ptr_add(descriptions.data, i * stride));
        free_bytes(item.data);
        i += 1u64;
    }
    free_bytes(descriptions.data);
    descriptions = empty_rows();
}

void run_program_command_in(address paths, u64 count, read CompileCommandLine line,
    CompileDispatchHost host, inout DispatchOutcome outcome) on cpu
    requires nonzero(host.compile_programs) requires nonzero(host.report_generics)
    requires nonzero(host.describe_program) requires nonzero(host.export_program) {
    if (line.error != CompileError::None) {
        outcome.error = line.error;
        outcome.error_index = line.error_index;
        return;
    }
    bool build = line.command == CompileCommand::Build;
    ProgramRequest request = line.entry_index < count ? ProgramRequest::Entry : (build ? ProgramRequest::All : ProgramRequest::Check);
    ProgramResults programs = host.compile_programs(host.context, request, line.source_index, line.root_index, line.entry_index);
    if (programs.success == 0) { return; }
    if (programs.generics != 0 && host.report_generics(host.context) == 0) { return; }
    Rows descriptions = empty_rows();
    u64 dstride = size_of<EncodedBytes>();
    u64 index = 0u64;
    while (index < programs.count) {
        EncodedBytes desc = host.describe_program(host.context, index);
        if (!write_stdout_bytes(desc.data, desc.length, outcome)) {
            release_saved_descriptions(descriptions);
            return;
        }
        if (build) {
            address copy = address();
            if (desc.length > 0u64) {
                copy = alloc_bytes(desc.length);
                if (copy == address()) { abort_memory(); }
                copy_bytes(copy, desc.data, desc.length);
            }
            cli_ensure_rows(descriptions, descriptions.count + 1u64, dstride);
            unsafe_position<EncodedBytes>(cli_ptr_add(descriptions.data, descriptions.count * dstride)) = EncodedBytes(copy, desc.length);
            descriptions.count += 1u64;
        }
        index += 1u64;
    }
    if (build) {
        if (line.output_index >= count) {
            outcome.missing_output = 1;
            release_saved_descriptions(descriptions);
            return;
        }
        CommandLineSpan out_path = path_at(paths, line.output_index);
        OutputDirectory directory = OutputDirectory(out_path.data, u64(out_path.length));
        u32 status = prepare_export_directory(directory);
        if (status != 0) {
            outcome.io_kind = 1;
            outcome.io_status = status;
            release_saved_descriptions(descriptions);
            return;
        }
        index = 0u64;
        while (index < programs.count) {
            EncodedBytes saved = unsafe_position<EncodedBytes>(cli_ptr_add(descriptions.data, index * dstride));
            if (host.export_program(host.context, directory, index, saved) == 0) {
                release_saved_descriptions(descriptions);
                return;
            }
            index += 1u64;
        }
    } else if (programs.count == 0u64) {
        write_checked_library_stdout(paths, line.source_index, outcome);
    }
    release_saved_descriptions(descriptions);
}

extern "C" DispatchOutcome run_compile_command(address arguments, address paths, u64 count,
    EncodedBytes version, CompileDispatchHost host) on cpu
    requires nonzero(host.inputs) requires nonzero(host.spirv) requires nonzero(host.create_compiler)
    requires nonzero(host.import_interface) requires nonzero(host.code) requires nonzero(host.ir)
    requires nonzero(host.layout) requires nonzero(host.x64) requires nonzero(host.compile_object)
    requires nonzero(host.compile_programs) requires nonzero(host.report_generics)
    requires nonzero(host.describe_program) requires nonzero(host.export_program)
    requires nonzero(host.bootstrap_build) {
    DispatchOutcome outcome = DispatchOutcome(CompileError::None, 0, 0, 0, 0, 0, 0, 0u64);
    OperandStore operands = empty_operands();
    CompileCommandLine line = parse_compile_arguments(arguments, count, operands, inherited_bootstrap_resources());
    if (line.prefix_error != CompileError::None) {
        outcome.error = line.prefix_error;
        outcome.error_index = line.error_index;
        free_operands(operands);
        return outcome;
    }

    CompileCommand command = line.command;
    if (command == CompileCommand::Version) {
        write_version_stdout(version, outcome);
    } else if (command == CompileCommand::Help) {
        write_compile_help_stdout();
    } else if (command == CompileCommand::X64 || command == CompileCommand::Code) {
        run_observation_query_in(command, arguments, paths, 0u64, count, host, outcome);
    } else if (command == CompileCommand::Inputs || command == CompileCommand::Spirv) {
        if (line.error != CompileError::None) {
            outcome.error = line.error;
            outcome.error_index = line.error_index;
        } else {
            run_artifact_command(paths, line, host, outcome);
        }
    } else {
        CliOperands view = operand_view(operands);
        if (host.create_compiler(host.context, address_of(line), address_of(view)) != 0) {
            if (command == CompileCommand::Layout || command == CompileCommand::Ir) {
                run_observation_query_in(command, arguments, paths, line.command_index, count, host, outcome);
            } else if (command == CompileCommand::Object) {
                run_object_command_in(paths, line, view, host, outcome);
            } else if (command == CompileCommand::BootstrapBuild) {
                if (line.error != CompileError::None) {
                    outcome.error = line.error;
                    outcome.error_index = line.error_index;
                } else {
                    host.bootstrap_build(host.context);
                }
            } else {
                run_program_command_in(paths, count, line, host, outcome);
            }
        }
    }
    free_operands(operands);
    return outcome;
}
