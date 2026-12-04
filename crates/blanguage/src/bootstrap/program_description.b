module bootstrap.program_description;

void text(ReportSink sink,ReportText value) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,value.data,value.length);
}

void literal<const N:u32>(ReportSink sink,read array<u8,N> value) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(value[0]),u64(N));
}

void number(ReportSink sink,u64 value) on cpu requires nonzero(sink.append) {
    array<u8,20> digits;
    u64 base = address_bits(address_of(digits[0]));
    u64 begin = 20u64;
    u64 remaining = value;
    while (begin == 20u64 || remaining != 0u64) {
        begin -= 1u64;
        unsafe_position<u8>(unsafe_address(base + begin)) = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
    }
    sink.append(sink.context,unsafe_address(base + begin),20u64 - begin);
}

void flag(ReportSink sink,u32 value) on cpu requires nonzero(sink.append) {
    if (value != 0) { literal(sink,"true"); }
    else { literal(sink,"false"); }
}

void access(ReportSink sink,u32 kind) on cpu requires nonzero(sink.append) {
    if (kind == 0) { literal(sink,"Value"); }
    else if (kind == 1) { literal(sink,"Read"); }
    else if (kind == 2) { literal(sink,"Write"); }
    else if (kind == 3) { literal(sink,"InOut"); }
    else { literal(sink,"Atomic"); }
}

void target_name(ReportSink sink,u32 kind) on cpu requires nonzero(sink.append) {
    if (kind == 0) { literal(sink,"Compute"); }
    else if (kind == 1) { literal(sink,"Cpu"); }
    else { literal(sink,"Gpu"); }
}

void dimension(ReportSink sink,u32 count,u32 specified) on cpu requires nonzero(sink.append) {
    if (specified == 0) { literal(sink,"None"); return; }
    literal(sink,"Some(");
    number(sink,u64(count));
    literal(sink,")");
}

void section_index(ReportSink sink,ReportIndex value,u32 kind) on cpu requires nonzero(sink.append) {
    if (value.present == 0) { literal(sink,"None"); return; }
    if (kind == 0) { literal(sink,"Some(PrefixCount { binding: "); }
    else { literal(sink,"Some(Selection { binding: "); }
    number(sink,value.binding);
    literal(sink,", word: ");
    number(sink,u64(value.word));
    literal(sink," })");
}

void numbers(ReportSink sink,ReportNumbers values) on cpu requires nonzero(sink.append) {
    literal(sink,"[");
    u64 index = 0u64;
    while (index < values.count) {
        if (index != 0u64) { literal(sink,", "); }
        number(sink,unsafe_position<u64>(unsafe_address(address_bits(values.data) + index * 8u64)));
        index += 1u64;
    }
    literal(sink,"]");
}

void field(ReportSink sink,ReportField row) on cpu requires nonzero(sink.append) {
    text(sink,row.name);
    literal(sink,": ");
    text(sink,row.type_name);
    literal(sink," @ ");
    number(sink,u64(row.offset));
    literal(sink,"\n");
}

void prefix_relation(ReportSink sink,ReportRelation row) on cpu requires nonzero(sink.append) {
    literal(sink," prefix(");
    text(sink,row.domain);
    literal(sink," region (");
    number(sink,u64(row.offset));
    literal(sink,", ");
    number(sink,u64(row.bytes));
    literal(sink,"), ");
    text(sink,row.counter);
    literal(sink," word ");
    number(sink,u64(row.word));
    literal(sink,")\n");
}

void subgroup(ReportSink sink,u32 flags) on cpu requires nonzero(sink.append) {
    literal(sink,"  subgroup=SubgroupCapabilities { basic: true, vote: ");
    flag(sink,flags & 2);
    literal(sink,", arithmetic: ");
    flag(sink,flags & 4);
    literal(sink,", ballot: ");
    flag(sink,flags & 8);
    literal(sink,", shuffle: ");
    flag(sink,flags & 16);
    literal(sink,", shuffle_relative: ");
    flag(sink,flags & 32);
    literal(sink,", extended_types: ");
    flag(sink,flags & 64);
    literal(sink," }\n");
}

extern "C" void describe_tile_group(ReportSink sink,ReportTileGroup row) on cpu requires nonzero(sink.append) {
    literal(sink,"    tile_width=");
    number(sink,u64(row.width));
    literal(sink,", shared_values=");
    number(sink,row.shared_values);
    literal(sink,", phases=");
    number(sink,row.phases);
    literal(sink,", tile_word_bytes=");
    number(sink,row.bytes);
    literal(sink,", collective_scratch_bytes=");
    number(sink,row.scratch);
    literal(sink,"\n");
}

extern "C" void describe_tile(ReportSink sink,ReportTile row) on cpu requires nonzero(sink.append) {
    if (row.from_input != 0) {
        literal(sink,"      input ");
        text(sink,row.binding);
        literal(sink," word ");
        number(sink,u64(row.word));
    } else {
        literal(sink,"      publication ");
        number(sink,row.index);
    }
    literal(sink," : ");
    text(sink,row.type_name);
    literal(sink,"\n");
}

extern "C" void describe_program(ReportProgram source,ReportSink sink) on cpu
    requires nonzero(sink.append)
    requires nonzero(source.header) requires nonzero(source.buffer) requires nonzero(source.field)
    requires nonzero(source.uniform) requires nonzero(source.acceleration) requires nonzero(source.texture)
    requires nonzero(source.relation) requires nonzero(source.stage) requires nonzero(source.operation)
    requires nonzero(source.tiles) {
    ProgramRow facts = source.header(source.context);
    literal(sink,"program ");
    text(sink,facts.name);
    literal(sink," on ");
    target_name(sink,facts.target);
    literal(sink,"\npush_constants=");
    number(sink,u64(facts.uniform_bytes));
    literal(sink," bytes, source_stages=");
    number(sink,facts.source_stages);
    literal(sink,", executable_stages=");
    number(sink,facts.stages);
    literal(sink,"\n");

    u64 index = 0u64;
    while (index < facts.buffers) {
        ReportBuffer row = source.buffer(source.context,index);
        literal(sink,"  binding ");
        number(sink,index);
        literal(sink,": ");
        access(sink,row.access);
        literal(sink," ");
        text(sink,row.name);
        literal(sink," : ");
        text(sink,row.type_name);
        literal(sink,", stride=");
        number(sink,u64(row.stride));
        literal(sink,", shape=");
        dimension(sink,row.count,row.fixed_count);
        literal(sink,"\n");
        u64 member = 0u64;
        while (member < row.fields) {
            literal(sink,"    ");
            field(sink,source.field(source.context,index,member));
            member += 1u64;
        }
        index += 1u64;
    }

    index = 0u64;
    while (index < facts.uniforms) {
        ReportField row = source.uniform(source.context,index);
        literal(sink,"  uniform ");
        text(sink,row.name);
        literal(sink," : ");
        text(sink,row.type_name);
        literal(sink," @ ");
        number(sink,u64(row.offset));
        literal(sink,"\n");
        index += 1u64;
    }

    index = 0u64;
    while (index < facts.accelerations) {
        literal(sink,"  binding ");
        number(sink,facts.buffers + index);
        literal(sink,": read acceleration ");
        text(sink,source.acceleration(source.context,index));
        literal(sink,"\n");
        index += 1u64;
    }

    index = 0u64;
    while (index < facts.textures) {
        ReportTexture row = source.texture(source.context,index);
        literal(sink,"  texture ");
        number(sink,facts.buffers + facts.accelerations + index);
        literal(sink,": ");
        access(sink,row.access);
        literal(sink," ");
        text(sink,row.name);
        literal(sink," : ");
        text(sink,row.dimension);
        if (row.format.length != 0u64) {
            literal(sink,"<");
            text(sink,row.format);
            literal(sink,">");
        }
        literal(sink,"\n");
        if (row.fixed_count != 0) {
            literal(sink,"    array elements=");
            number(sink,u64(row.count));
            literal(sink,"\n");
        }
        index += 1u64;
    }

    index = 0u64;
    while (index < facts.requirements) {
        literal(sink,"  requires");
        prefix_relation(sink,source.relation(source.context,0,index));
        index += 1u64;
    }
    index = 0u64;
    while (index < facts.guarantees) {
        literal(sink,"  ensures");
        prefix_relation(sink,source.relation(source.context,1,index));
        index += 1u64;
    }
    if ((facts.subgroup & 1) != 0) { subgroup(sink,facts.subgroup); }

    index = 0u64;
    while (index < facts.stages) {
        ReportStage row = source.stage(source.context,index);
        literal(sink,"  stage ");
        number(sink,index);
        literal(sink,": ");
        source.operation(source.context,index,sink);
        literal(sink,", domain=");
        text(sink,row.domain);
        literal(sink,", reads=");
        numbers(sink,row.reads);
        literal(sink,", writes=");
        numbers(sink,row.writes);
        literal(sink,", scalar_values=");
        number(sink,row.registers);
        literal(sink,", locals=");
        number(sink,row.locals);
        literal(sink,", prefix=");
        section_index(sink,row.prefix,0);
        literal(sink,", selection=");
        section_index(sink,row.selection,1);
        literal(sink,"\n");
        source.tiles(source.context,index,sink);
        index += 1u64;
    }
}

extern "C" void describe_gpu_stage(ReportSink sink,u64 index,u64 shared_bytes) on cpu requires nonzero(sink.append) {
    literal(sink,"gpu_stage=");
    number(sink,index);
    literal(sink,", shared_bytes=");
    number(sink,shared_bytes);
    literal(sink,"\n");
}
