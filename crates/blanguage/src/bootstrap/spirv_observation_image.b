module bootstrap.spirv_observation_image;
import spirv.scan_roles;
import bootstrap.spirv_observation_catalog;
import bootstrap.spirv_observation_format;
import bootstrap.spirv_observation_decode;
import blink.windows.native_rows;

void literal<const N:u32>(Sink out, read array<u8,N> value) on cpu requires nonzero(out.append) {
    out.append(out.output, address_of(value[0]), u64(N));
}

const u64 NO_POSITION = 0xffffffffffffffffu64;

struct ImageLocation { u64 stage; Text field; u64 index; bool shader; };

void image_location(Sink diagnostic,ImageLocation location) on cpu requires nonzero(diagnostic.append) {
    if (location.stage != NO_POSITION) {
        literal(diagnostic,"stage[");
        decimal(diagnostic,location.stage);
        literal(diagnostic,"]: ");
    }
    append_text(diagnostic,location.field);
    if (location.index != NO_POSITION) {
        literal(diagnostic,"[");
        decimal(diagnostic,location.index);
        literal(diagnostic,"]");
    }
    literal(diagnostic,": ");
    if (location.shader) { literal(diagnostic,"words: "); }
}

ReadOutcome image_module(Words words,Sink destination,ImageOutput output,ImageLocation location)
    on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    Host unit = Host(destination.output,output.host.instructions,output.host.diagnostic,output.host.append);
    output.clear(unit.instructions);
    output.clear(unit.diagnostic);
    image_location(Sink(unit.diagnostic,unit.append),location);
    ReadOutcome outcome = impl_read_module(words,unit);
    if (outcome.valid) { impl_finish(unit.summary,output.view(unit.instructions),unit.append); }
    return outcome;
}

ReadOutcome image_field<const N:u32>(Words words,Sink destination,ImageOutput output,u64 stage,
    read array<u8,N> field) on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    if (words.data == address()) {
        literal(destination,"null");
        return ReadOutcome(0u64,true);
    }
    ImageLocation location = ImageLocation(stage,Text(address_of(field[0]),u64(N)),NO_POSITION,false);
    return image_module(words,destination,output,location);
}

ReadOutcome image_shader(ShaderView shader,Sink destination,ImageOutput output,ImageLocation location)
    on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    literal(destination,"{\"kind\":\"spirv_shader\",\"ranks\":");
    if (shader.ranks != 0u64) { literal(destination,"true"); }
    else { literal(destination,"false"); }
    literal(destination,",\"module\":");
    ReadOutcome outcome = image_module(shader.words,destination,output,location);
    if (outcome.valid) { literal(destination,"}"); }
    return outcome;
}

ReadOutcome shader_field<const N:u32>(ShaderView shader,Sink destination,ImageOutput output,u64 stage,
    read array<u8,N> field,u64 index) on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    if (shader.words.data == address()) {
        literal(destination,"null");
        return ReadOutcome(0u64,true);
    }
    ImageLocation location = ImageLocation(stage,Text(address_of(field[0]),u64(N)),index,true);
    return image_shader(shader,destination,output,location);
}

ReadOutcome terminal_field<const N:u32>(TerminalEntry terminal,address additional,ImageSource source,
    Sink destination,ImageOutput output,u64 stage,
    read array<u8,N> field) on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) requires nonzero(source.shader) {
    if (terminal.kind == TerminalKind::Canonical) {
        literal(destination,"{\"canonical\":true}");
        return ReadOutcome(0u64,true);
    }
    if (terminal.kind == TerminalKind::Alternate) {
        return shader_field(source.shader(additional,terminal.index),destination,output,stage,field,NO_POSITION);
    }
    literal(destination,"null");
    return ReadOutcome(0u64,true);
}

ReadOutcome image_finish(StageView stage,Sink early,ImageOutput output,u64 index) on cpu
    requires nonzero(early.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    if (stage.finish_name.bytes == address()) {
        literal(early,"null");
        return ReadOutcome(0u64,true);
    }
    literal(early,"{\"name\":");
    quoted(early,stage.finish_name);
    literal(early,",\"module\":");
    ReadOutcome outcome = image_field(stage.finish_words,early,output,index,"finish");
    if (outcome.valid) { literal(early,"}"); }
    return outcome;
}

ReadOutcome image_sort(address additional,u64 count,ImageSource source,Sink early,ImageOutput output,u64 stage)
    on cpu requires nonzero(source.shader) requires nonzero(early.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    if (count == 0u64) {
        literal(early,"null");
        return ReadOutcome(0u64,true);
    }
    literal(early,"[");
    u64 index = 0u64;
    while (index < count) {
        if (index != 0u64) { literal(early,","); }
        ReadOutcome outcome = shader_field(source.shader(additional,index),early,output,stage,"sort",index);
        if (!outcome.valid) { return outcome; }
        index += 1u64;
    }
    literal(early,"]");
    return ReadOutcome(0u64,true);
}

Words report_words(ShaderWords words) on cpu {
    return Words(words.data,words.count);
}

AdditionalEntries impl_select_entries(StageShaders inputs,address additional,ImageSource source) on cpu
    requires nonzero(source.words) {
    if (inputs.shape.width != 0) {
        return additional_entries(inputs,additional,source.words);
    }
    // A StageShaders record is produced by the same scan plan as the GPU loader.
    abort_memory();
    let absent = TerminalEntry(0u64,TerminalKind::Absent);
    return AdditionalEntries(0u64,inputs.additional_count,absent,absent);
}

ReadOutcome image_stage(ImageSource source,ImageOutput output,u64 index) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader)
    requires nonzero(output.host.append) requires nonzero(output.clear) requires nonzero(output.view) {
    StageView stage = source.stage(source.context,index);
    Sink early = Sink(output.early,output.host.append);
    output.clear(early.output);

    // These three fields are decoded first, but occur later in the public record.
    ReadOutcome outcome = image_finish(stage,early,output,index);
    if (!outcome.valid) { return outcome; }
    u64 finish_end = output.view(early.output).count;
    let inputs = stage.shaders;
    let entries = impl_select_entries(inputs,stage.additional,source);
    outcome = image_sort(stage.additional,entries.sort,source,early,output,index);
    if (!outcome.valid) { return outcome; }
    u64 sort_end = output.view(early.output).count;
    if (entries.single_group < inputs.additional_count) {
        outcome = shader_field(source.shader(stage.additional,entries.single_group),early,output,index,
            "single_group",NO_POSITION);
        if (!outcome.valid) { return outcome; }
    } else {
        literal(early,"null");
    }

    Sink out = Sink(output.host.summary,output.host.append);
    Text pending = output.view(early.output);
    literal(out,"{\"kind\":\"spirv_stage\",\"main\":");
    outcome = image_field(report_words(stage.shaders.main),out,output,index,"main");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"tail\":");
    outcome = image_field(report_words(stage.shaders.tail),out,output,index,"tail");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"scan_add\":");
    outcome = image_field(stage.scan_add,out,output,index,"scan_add");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"finish\":");
    append_text(out,Text(pending.bytes,finish_end));
    literal(out,",\"dispatch\":");
    outcome = image_field(stage.dispatch,out,output,index,"dispatch");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"selector\":");
    outcome = image_field(report_words(stage.shaders.selector),out,output,index,"selector");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"sort\":");
    append_text(out,Text(at(pending.bytes,finish_end),sort_end - finish_end));
    literal(out,",\"single_group\":");
    append_text(out,Text(at(pending.bytes,sort_end),pending.count - sort_end));
    literal(out,",\"terminal_root\":");
    outcome = terminal_field(entries.root,stage.additional,source,out,output,index,"terminal_root");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"terminal_tail\":");
    outcome = terminal_field(entries.tail,stage.additional,source,out,output,index,"terminal_tail");
    if (outcome.valid) { literal(out,"}"); }
    return outcome;
}

ReadOutcome impl_write_shader(ShaderView shader,ImageOutput output) on cpu
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear) {
    array<u8,5> field = "words";
    ImageLocation location = ImageLocation(NO_POSITION,Text(address_of(field[0]),5u64),NO_POSITION,false);
    return image_shader(shader,Sink(output.host.summary,output.host.append),output,location);
}

ReadOutcome impl_write_image(Text name,u64 stages,u64 plan,ImageSource source,ImageOutput output) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader)
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear) {
    Sink out = Sink(output.host.summary,output.host.append);
    literal(out,"{\"kind\":\"gpu_program_image\",\"program\":");
    quoted(out,name);
    literal(out,",\"offset_basis\":\"each_module_relative\",\"stages\":[");
    u64 index = 0u64;
    while (index < min(stages,plan)) {
        if (index != 0u64) { literal(out,","); }
        ReadOutcome outcome = image_stage(source,output,index);
        if (!outcome.valid) { return outcome; }
        index += 1u64;
    }
    literal(out,"]}");
    return ReadOutcome(0u64,true);
}
