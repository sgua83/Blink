module bootstrap.program_description;
import codec.type_layout;
import bootstrap.ordered_tree;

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

void section_index(ReportSink sink,u64 binding,u32 word,u32 present,u32 kind) on cpu requires nonzero(sink.append) {
    if (present == 0) { literal(sink,"None"); return; }
    if (kind == 0) { literal(sink,"Some(PrefixCount { binding: "); }
    else { literal(sink,"Some(Selection { binding: "); }
    number(sink,binding);
    literal(sink,", word: ");
    number(sink,u64(word));
    literal(sink," })");
}

void numbers(ReportSink sink,address data,u64 count) on cpu requires nonzero(sink.append) {
    literal(sink,"[");
    u64 index = 0u64;
    while (index < count) {
        if (index != 0u64) { literal(sink,", "); }
        number(sink,unsafe_position<u64>(unsafe_address(address_bits(data) + index * 8u64)));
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

void describe_tile_group(ReportSink sink,u64 shared_values,u64 phases,u64 bytes,u64 scratch,u32 width) on cpu requires nonzero(sink.append) {
    literal(sink,"    tile_width=");
    number(sink,u64(width));
    literal(sink,", shared_values=");
    number(sink,shared_values);
    literal(sink,", phases=");
    number(sink,phases);
    literal(sink,", tile_word_bytes=");
    number(sink,bytes);
    literal(sink,", collective_scratch_bytes=");
    number(sink,scratch);
    literal(sink,"\n");
}

void describe_tile(ReportSink sink,ReportTile row) on cpu requires nonzero(sink.append) {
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

const u64 REPORT_TILE_STRIDE = size_of<OrderedNode>() + size_of<u64>();

extern "C" i32 order_report_tile(address left,address right) on cpu {
    let a = unsafe_position<u64>(left);
    let b = unsafe_position<u64>(right);
    return a < b ? i32(-1) : (a > b ? i32(1) : i32(0));
}

extern "C" void include_report_tile(address owner,u64 tile) on cpu {
    let found = ordered_tree_seek(owner,REPORT_TILE_STRIDE,address_of(tile),c_function(order_report_tile));
    if (found.entry == address()) {
        let entry = ordered_tree_insert_slot(owner,REPORT_TILE_STRIDE,found.parent,found.order);
        unsafe_position<u64>(entry) = tile;
    }
}

u64 report_tile_phases(Span code,Host host) on cpu requires nonzero(host.inspect) {
    u64 phases = 1u64;
    u64 index = 0u64;
    while (index < code.count) {
        let instruction = host.inspect(node_at(code,index,N_INSTRUCTION));
        if (instruction.tag == OP_TILE_PUBLISH || instruction.tag == OP_TILE_COLLECTIVE
            || instruction.tag == OP_TILE_BARRIER) {
            phases += 1u64;
        }
        index += 1u64;
    }
    return phases;
}

void describe_stage_tiles(address context,cfn<u64,address,u64,address> tile_budget,
    cfn<ReportTile,address,u64,u64> tile,ReportSink sink,Host host,u64 stage,ReportStage row) on cpu
    requires nonzero(sink.append) requires nonzero(host.inspect)
    requires nonzero(tile_budget) requires nonzero(tile) {
    OrderedTree used = OrderedTree(address(),0u64,0u64,0u64);
    let owner = address_of(used);
    let present = tile_uses(row.code,u32(row.tile_count != 0u64),host,owner,c_function(include_report_tile));
    if (present != 0) {
        u32 width = 0;
        let bytes = tile_budget(context,stage,address_of(width));
        let scratch = tile_scratch_bytes(width,row.code,row.registers,host);
        describe_tile_group(sink,used.count,report_tile_phases(row.code,host),bytes + scratch,scratch,width);
        let cursor = ordered_tree_cursor(owner,REPORT_TILE_STRIDE);
        address entry = ordered_tree_step(owner,REPORT_TILE_STRIDE,address_of(cursor),0);
        while (entry != address()) {
            let item = unsafe_position<u64>(entry);
            describe_tile(sink,tile(context,stage,item));
            entry = ordered_tree_step(owner,REPORT_TILE_STRIDE,address_of(cursor),0);
        }
    }
    fact_tree_clear(owner);
}

extern "C" void describe_program(ReportText name,u64 source_stages,u64 stages,u64 buffers,u64 uniforms,
    u64 accelerations,u64 textures,u64 requirements,u64 guarantees,u32 target,u32 uniform_bytes,u32 subgroup_flags,
    address context,
    cfn<ReportBuffer,address,u64> buffer,cfn<ReportField,address,u64,u64> field_fn,
    cfn<ReportField,address,u64> uniform,cfn<ReportText,address,u64> acceleration,
    cfn<ReportTexture,address,u64> texture,cfn<ReportRelation,address,u32,u64> relation,
    cfn<ReportStage,address,u64> stage,cfn<u64,address,u64,address> tile_budget,
    cfn<ReportTile,address,u64,u64> tile,
    ReportSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(buffer) requires nonzero(field_fn)
    requires nonzero(uniform) requires nonzero(acceleration) requires nonzero(texture)
    requires nonzero(relation) requires nonzero(stage)
    requires nonzero(tile_budget) requires nonzero(tile)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.ir.inspect) requires nonzero(host.instruction) {
    literal(sink,"program ");
    text(sink,name);
    literal(sink," on ");
    target_name(sink,target);
    literal(sink,"\npush_constants=");
    number(sink,u64(uniform_bytes));
    literal(sink," bytes, source_stages=");
    number(sink,source_stages);
    literal(sink,", executable_stages=");
    number(sink,stages);
    literal(sink,"\n");

    u64 index = 0u64;
    while (index < buffers) {
        ReportBuffer row = buffer(context,index);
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
            field(sink,field_fn(context,index,member));
            member += 1u64;
        }
        index += 1u64;
    }

    index = 0u64;
    while (index < uniforms) {
        ReportField row = uniform(context,index);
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
    while (index < accelerations) {
        literal(sink,"  binding ");
        number(sink,buffers + index);
        literal(sink,": read acceleration ");
        text(sink,acceleration(context,index));
        literal(sink,"\n");
        index += 1u64;
    }

    index = 0u64;
    while (index < textures) {
        ReportTexture row = texture(context,index);
        literal(sink,"  texture ");
        number(sink,buffers + accelerations + index);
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
    while (index < requirements) {
        literal(sink,"  requires");
        prefix_relation(sink,relation(context,0,index));
        index += 1u64;
    }
    index = 0u64;
    while (index < guarantees) {
        literal(sink,"  ensures");
        prefix_relation(sink,relation(context,1,index));
        index += 1u64;
    }
    if ((subgroup_flags & 1) != 0) { subgroup(sink,subgroup_flags); }

    index = 0u64;
    while (index < stages) {
        ReportStage row = stage(context,index);
        literal(sink,"  stage ");
        number(sink,index);
        literal(sink,": ");
        write_report(row.operation,IrSink(sink.context,sink.append),host);
        literal(sink,", domain=");
        text(sink,row.domain);
        literal(sink,", reads=");
        numbers(sink,row.reads_data,row.reads_count);
        literal(sink,", writes=");
        numbers(sink,row.writes_data,row.writes_count);
        literal(sink,", scalar_values=");
        number(sink,row.registers.count);
        literal(sink,", locals=");
        number(sink,row.locals);
        literal(sink,", prefix=");
        section_index(sink,row.prefix_binding,row.prefix_word,row.prefix_present,0);
        literal(sink,", selection=");
        section_index(sink,row.selection_binding,row.selection_word,row.selection_present,1);
        literal(sink,"\n");
        describe_stage_tiles(context,tile_budget,tile,sink,host.ir,index,row);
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
