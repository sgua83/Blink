module bootstrap.program_description;
import codec.type_layout;
import bootstrap.ordered_tree;

struct SummaryPrefix { usize binding; u32 word; };

void text(ReportSink sink,ReportText value) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,value.data,value.length);
}

void layout_text(ReportSink sink,LayoutText value) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,value.bytes,value.length);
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

void section_index(ReportSink sink,IrValue value,u32 kind) on cpu requires nonzero(sink.append) {
    if (value.kind != ValueKind::Record) { literal(sink,"None"); return; }
    let entry = unsafe_position<SummaryPrefix>(value.data);
    if (kind == 0) { literal(sink,"Some(PrefixCount { binding: "); }
    else { literal(sink,"Some(Selection { binding: "); }
    number(sink,entry.binding);
    literal(sink,", word: ");
    number(sink,u64(entry.word));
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

void field_line(ReportSink sink,LayoutText name,LayoutText type_name,u32 offset) on cpu requires nonzero(sink.append) {
    layout_text(sink,name);
    literal(sink,": ");
    layout_text(sink,type_name);
    literal(sink," @ ");
    number(sink,u64(offset));
    literal(sink,"\n");
}

void write_relations(IrValue list,u32 guarantee,address layout_program,LayoutInterface layout_interface,
    cfn<LayoutNode,address> layout_node,ReportSink sink,IrHost host) on cpu
    requires nonzero(sink.append) requires nonzero(layout_interface.buffer)
    requires nonzero(layout_node) requires nonzero(host.project) {
    u64 index = 0u64;
    while (index < list.word) {
        if (guarantee == 0) { literal(sink,"  requires"); }
        else { literal(sink,"  ensures"); }
        let item = unsafe_address(address_bits(list.data) + index * list.detail);
        let rel = host.project(IrValue(item,0u64,0u64,ValueKind::Record,list.role));
        let domain_buf = layout_interface.buffer(layout_program,rel.values[0].word);
        u32 offset = 0;
        u32 bytes = layout_node(domain_buf.element).size;
        if (rel.values[1].kind == ValueKind::Record) {
            let region = host.project(rel.values[1]);
            offset = u32(region.values[0].word);
            bytes = u32(region.values[1].word);
        }
        let count = unsafe_position<SummaryPrefix>(rel.values[2].data);
        let counter_buf = layout_interface.buffer(layout_program,count.binding);
        literal(sink," prefix(");
        layout_text(sink,domain_buf.name);
        literal(sink," region (");
        number(sink,u64(offset));
        literal(sink,", ");
        number(sink,u64(bytes));
        literal(sink,"), ");
        layout_text(sink,counter_buf.name);
        literal(sink," word ");
        number(sink,u64(count.word));
        literal(sink,")\n");
        index += 1u64;
    }
}

void subgroup(ReportSink sink,SubgroupFlags sg) on cpu requires nonzero(sink.append) {
    literal(sink,"  subgroup=SubgroupCapabilities { basic: true, vote: ");
    flag(sink,sg.vote);
    literal(sink,", arithmetic: ");
    flag(sink,sg.arithmetic);
    literal(sink,", ballot: ");
    flag(sink,sg.ballot);
    literal(sink,", shuffle: ");
    flag(sink,sg.shuffle);
    literal(sink,", shuffle_relative: ");
    flag(sink,sg.shuffle_relative);
    literal(sink,", extended_types: ");
    flag(sink,sg.extended_types);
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

void describe_stage_tiles(address context,cfn<u64,address,u64,u32> tile_budget,
    address layout_program,LayoutInterface layout_interface,cfn<LayoutNode,address> layout_node,
    ReportSink sink,IrHost host,u64 stage,Span code,Span registers,IrValue tiles) on cpu
    requires nonzero(sink.append) requires nonzero(host.ir.inspect) requires nonzero(host.project)
    requires nonzero(layout_interface.buffer) requires nonzero(layout_node) requires nonzero(tile_budget) {
    OrderedTree used = OrderedTree(address(),0u64,0u64,0u64);
    let owner = address_of(used);
    let present = tile_uses(code,u32(tiles.word != 0u64),host.ir,owner,c_function(include_report_tile));
    if (present != 0) {
        let width = inspect_tile(tiles.data).width;
        let bytes = tile_budget(context,stage,width);
        let scratch = tile_scratch_bytes(width,code,registers,host.ir);
        describe_tile_group(sink,used.count,report_tile_phases(code,host.ir),bytes + scratch,scratch,width);
        let cursor = ordered_tree_cursor(owner,REPORT_TILE_STRIDE);
        address entry = ordered_tree_step(owner,REPORT_TILE_STRIDE,address_of(cursor),0);
        while (entry != address()) {
            let item = unsafe_position<u64>(entry);
            let tile_ptr = unsafe_address(address_bits(tiles.data) + item * tiles.detail);
            let tile = inspect_tile(tile_ptr);
            if (tile.tag == 0) {
                literal(sink,"      input ");
                layout_text(sink,layout_interface.buffer(layout_program,tile.binding).name);
                literal(sink," word ");
                number(sink,u64(tile.word));
            } else {
                literal(sink,"      publication ");
                number(sink,item);
            }
            literal(sink," : ");
            layout_text(sink,layout_node(tile.ty).name);
            literal(sink,"\n");
            entry = ordered_tree_step(owner,REPORT_TILE_STRIDE,address_of(cursor),0);
        }
    }
    fact_tree_clear(owner);
}

extern "C" void describe_program(
    IrValue program_value,
    address layout_program,
    LayoutInterface layout_interface,
    cfn<LayoutNode,address> layout_node,
    cfn<LayoutField,address,u64> layout_field,
    address context,
    cfn<ReportText,address,u64> acceleration,
    cfn<u64,address,u64,u32> tile_budget,
    cfn<u64,address,u64> stage_locals,
    ReportSink sink,
    IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(layout_interface.owner) requires nonzero(layout_interface.buffer) requires nonzero(layout_interface.uniform)
    requires nonzero(layout_node) requires nonzero(layout_field)
    requires nonzero(acceleration)
    requires nonzero(tile_budget) requires nonzero(stage_locals)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.ir.inspect) requires nonzero(host.instruction) {
    let header = layout_interface.owner(layout_program);
    let prog = host.project(program_value);
    let source_stages = prog.values[1].word;
    let accelerations = prog.values[4].word;
    let textures = prog.values[5];
    let requirements = prog.values[6];
    let guarantees = prog.values[7];
    let stages = prog.values[11];

    literal(sink,"program ");
    layout_text(sink,header.name);
    literal(sink," on ");
    target_name(sink,header.target);
    literal(sink,"\npush_constants=");
    number(sink,u64(header.uniform_bytes));
    literal(sink," bytes, source_stages=");
    number(sink,source_stages);
    literal(sink,", executable_stages=");
    number(sink,stages.word);
    literal(sink,"\n");

    u64 index = 0u64;
    while (index < header.buffers) {
        let buf = layout_interface.buffer(layout_program,index);
        let ty = layout_node(buf.element);
        literal(sink,"  binding ");
        number(sink,index);
        literal(sink,": ");
        access(sink,buf.access);
        literal(sink," ");
        layout_text(sink,buf.name);
        literal(sink," : ");
        layout_text(sink,ty.name);
        literal(sink,", stride=");
        number(sink,u64(buf.stride));
        literal(sink,", shape=");
        dimension(sink,buf.count,buf.count_present);
        literal(sink,"\n");
        u64 member = 0u64;
        while (member < ty.fields) {
            let member_field = layout_field(buf.element,member);
            literal(sink,"    ");
            field_line(sink,member_field.name,layout_node(member_field.value).name,member_field.offset);
            member += 1u64;
        }
        index += 1u64;
    }

    index = 0u64;
    while (index < header.uniforms) {
        let row = layout_interface.uniform(layout_program,index);
        literal(sink,"  uniform ");
        layout_text(sink,row.name);
        literal(sink," : ");
        layout_text(sink,layout_node(row.value).name);
        literal(sink," @ ");
        number(sink,u64(row.offset));
        literal(sink,"\n");
        index += 1u64;
    }

    index = 0u64;
    while (index < accelerations) {
        literal(sink,"  binding ");
        number(sink,header.buffers + index);
        literal(sink,": read acceleration ");
        text(sink,acceleration(context,index));
        literal(sink,"\n");
        index += 1u64;
    }

    index = 0u64;
    while (index < textures.word) {
        let item = unsafe_address(address_bits(textures.data) + index * textures.detail);
        let tex = host.project(IrValue(item,0u64,0u64,ValueKind::Record,textures.role));
        let has_format = tex.values[3].kind == ValueKind::Text;
        literal(sink,"  texture ");
        number(sink,header.buffers + accelerations + index);
        literal(sink,": ");
        access(sink,has_format ? 2 : 1);
        literal(sink," ");
        text(sink,ReportText(tex.values[0].data,tex.values[0].word));
        literal(sink," : ");
        if (tex.values[1].word == 3u64) { literal(sink,"texture3d"); }
        else { literal(sink,"texture2d"); }
        if (has_format) {
            literal(sink,"<");
            text(sink,ReportText(tex.values[3].data,tex.values[3].word));
            literal(sink,">");
        }
        literal(sink,"\n");
        if (tex.values[2].kind == ValueKind::Number) {
            literal(sink,"    array elements=");
            number(sink,tex.values[2].word);
            literal(sink,"\n");
        }
        index += 1u64;
    }

    write_relations(requirements,0,layout_program,layout_interface,layout_node,sink,host);
    write_relations(guarantees,1,layout_program,layout_interface,layout_node,sink,host);
    let sg = subgroup_flags(program_subgroup_uses(Span(stages.data,stages.word,stages.detail),0,host.ir));
    if (sg.basic != 0) { subgroup(sink,sg); }

    index = 0u64;
    while (index < stages.word) {
        let stage_ptr = unsafe_address(address_bits(stages.data) + index * stages.detail);
        let st = host.project(IrValue(stage_ptr,0u64,0u64,ValueKind::Record,stages.role));
        let regs_val = st.values[7];
        let code_val = st.values[9];
        let reads_val = st.values[10];
        let writes_val = st.values[11];
        let registers = Span(regs_val.data,regs_val.word,regs_val.detail);
        let code = Span(code_val.data,code_val.word,code_val.detail);
        literal(sink,"  stage ");
        number(sink,index);
        literal(sink,": ");
        write_report(st.values[3],IrSink(sink.context,sink.append),host);
        literal(sink,", domain=");
        layout_text(sink,layout_interface.buffer(layout_program,st.values[0].word).name);
        literal(sink,", reads=");
        numbers(sink,reads_val.data,reads_val.word);
        literal(sink,", writes=");
        numbers(sink,writes_val.data,writes_val.word);
        literal(sink,", scalar_values=");
        number(sink,registers.count);
        literal(sink,", locals=");
        number(sink,stage_locals(context,index));
        literal(sink,", prefix=");
        section_index(sink,st.values[1],0);
        literal(sink,", selection=");
        section_index(sink,st.values[2],1);
        literal(sink,"\n");
        describe_stage_tiles(context,tile_budget,layout_program,layout_interface,layout_node,sink,host,index,code,registers,st.values[15]);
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
