module bootstrap.ir_sdk_resources;
import codec.ir_dataflow;
import codec.type_layout;
import codec.builtin_type;
import bootstrap.ir_dataflow;

struct SdkResourceEmission { address state; address block; address instruction; };

u8 sdk_symbol_byte(Span text, usize index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(text.data) + index));
}

bool sdk_prefix<const N:u32>(Span text, read array<u8,N> prefix) on cpu {
    if (text.count < u64(N)) { return false; }
    for (index in 0..N) {
        if (sdk_symbol_byte(text, u64(index)) != prefix[index]) { return false; }
    }
    return true;
}

// Only the compiler-produced decimal resource names enter this pass.
Word sdk_index<const N:u32>(Span text, read array<u8,N> prefix) on cpu {
    if (text.count <= u64(N) || !sdk_prefix(text, prefix)) { return absent(); }
    usize index = u64(N);
    if (text.count > index + 1u64 && sdk_symbol_byte(text,index) == u8(48)) { return absent(); }
    usize value = 0u64;
    while (index < text.count) {
        u8 digit = sdk_symbol_byte(text, index);
        if (digit < u8(48) || digit > u8(57)) { return absent(); }
        u64 next = u64(digit - u8(48));
        if (value > (18446744073709551615u64 - next) / 10u64) { return absent(); }
        value = value * 10u64 + next;
        index += 1u64;
    }
    return found(value);
}

extern "C" ApplicationResourceSlot application_resource_slot(Span library,Span symbol) on cpu {
    if(library.count!=19u64 || !sdk_prefix(library,"@blink.application@")){
        return ApplicationResourceSlot(ApplicationResourceKind::Other,0u64);
    }
    Word index=sdk_index(symbol,"blink_allocate_");
    if(index.present!=0){return ApplicationResourceSlot(ApplicationResourceKind::Allocate,index.value);}
    index=sdk_index(symbol,"blink_run_");
    if(index.present!=0){return ApplicationResourceSlot(ApplicationResourceKind::Run,index.value);}
    index=sdk_index(symbol,"blink_complete_");
    if(index.present!=0){return ApplicationResourceSlot(ApplicationResourceKind::Complete,index.value);}
    if(symbol.count==16u64 && sdk_prefix(symbol,"blink_task_start")){
        return ApplicationResourceSlot(ApplicationResourceKind::TaskStart,0u64);
    }
    return ApplicationResourceSlot(ApplicationResourceKind::Other,0u64);
}

// Numbered call producers pass one scalar per argument after the Frame.
// The source Frame argument itself remains in its original two-word form.
usize sdk_operand(Span arguments, usize index, Host ir) on cpu requires nonzero(ir.inspect) {
    return word_at(ir.inspect(node_at(arguments, index, N_ARGUMENT)).first, 0u64);
}

usize sdk_register(SdkResourceEmission out,SdkResourceHost host,u32 scalar) on cpu
    requires nonzero(host.register) {
    return host.register(unsafe_position<SdkResourceState>(out.state).registers,u8(scalar));
}

usize sdk_constant(SdkResourceEmission out,SdkResourceHost host,u32 scalar,u64 bits) on cpu
    requires nonzero(host.register) requires nonzero(host.emit) {
    let dst=sdk_register(out,host,scalar);
    write_constant(out.instruction,dst,u8(scalar),bits);
    host.emit(out.block,out.instruction);
    return dst;
}

usize sdk_binary(SdkResourceEmission out,SdkResourceHost host,u32 operation,u8 comparison,
    u32 scalar,usize left,usize right) on cpu requires nonzero(host.register) requires nonzero(host.emit) {
    let dst=sdk_register(out,host,scalar);
    write_binary(out.instruction,dst,operation,comparison,left,right);
    host.emit(out.block,out.instruction);
    return dst;
}

usize sdk_cast(SdkResourceEmission out,SdkResourceHost host,u32 scalar,usize source) on cpu
    requires nonzero(host.register) requires nonzero(host.emit) {
    let dst=sdk_register(out,host,scalar);
    write_cast(out.instruction,dst,source);
    host.emit(out.block,out.instruction);
    return dst;
}

usize sdk_bitcast(SdkResourceEmission out,SdkResourceHost host,u32 scalar,usize source) on cpu
    requires nonzero(host.register) requires nonzero(host.emit) {
    let dst=sdk_register(out,host,scalar);
    write_unary(out.instruction,dst,NATIVE_BITCAST,source);
    host.emit(out.block,out.instruction);
    return dst;
}

usize sdk_select(SdkResourceEmission out,SdkResourceHost host,usize condition,usize yes,usize no) on cpu
    requires nonzero(host.register) requires nonzero(host.emit) {
    let dst=sdk_register(out,host,u32(BuiltinScalar::U32));
    write_select(out.instruction,dst,condition,yes,no);
    host.emit(out.block,out.instruction);
    return dst;
}

SdkPacketName sdk_packet_name<const N:u32 in {4,5,6,19,21,22}>(read array<u8,N> text) on cpu {
    array<u8,22> name = array<u8,22>(u8(0));
    for (i in 0..N) { name[i] = text[i]; }
    return SdkPacketName(N,name);
}

SdkPacketLayout sdk_packet_layout(SdkArgumentKind kind) on cpu {
    u8 word=NATIVE_U32;
    u8 wide=NATIVE_U64;
    if (kind == SdkArgumentKind::Datasets) {
        return SdkPacketLayout(sdk_packet_name("@blink.DatasetBinding"),u8(0),8,4,2,
            array<SdkPacketField,2>(SdkPacketField(sdk_packet_name("handle"),word,0),
                SdkPacketField(sdk_packet_name("offset"),word,4)));
    }
    if (kind == SdkArgumentKind::Uniforms) {
        return SdkPacketLayout(sdk_packet_name("@blink.UniformValue"),u8(0),16,8,2,
            array<SdkPacketField,2>(SdkPacketField(sdk_packet_name("kind"),word,0),
                SdkPacketField(sdk_packet_name("bits"),wide,8)));
    }
    if (kind == SdkArgumentKind::Intervals) {
        return SdkPacketLayout(sdk_packet_name("@blink.ElementInterval"),u8(0),16,8,2,
            array<SdkPacketField,2>(SdkPacketField(sdk_packet_name("lower"),wide,0),
                SdkPacketField(sdk_packet_name("upper"),wide,8)));
    }
    SdkPacketName empty = SdkPacketName(0,array<u8,22>(u8(0)));
    let bytes=kind==SdkArgumentKind::Textures ? 8 : 4;
    return SdkPacketLayout(empty,kind == SdkArgumentKind::Textures ? wide : word,bytes,bytes,0,
        array<SdkPacketField,2>(SdkPacketField(empty,u8(0),0)));
}

extern "C" void sdk_call_arguments(address arguments,usize count,SdkArgumentSink sink) on cpu
    requires nonzero(sink.original) requires nonzero(sink.scalar) requires nonzero(sink.packet) {
    usize at=0u64;
    while(at<count){
        let item=unsafe_position<SdkArgument>(unsafe_address(address_bits(arguments)+at*size_of<SdkArgument>()));
        if(item.kind==SdkArgumentKind::Original){sink.original(sink.context,item.value);}
        else if(item.kind==SdkArgumentKind::U32 || item.kind==SdkArgumentKind::U64){
            let scalar=item.kind==SdkArgumentKind::U32 ? NATIVE_U32 : NATIVE_U64;
            sink.scalar(sink.context,scalar,item.value);
        }else{
            let layout=sdk_packet_layout(item.kind);
            let length=u32(item.count);
            let bytes=u32(fixed_array(layout.size,layout.alignment,length).size);
            let components=u64(length)*max(1u64,u64(layout.fields));
            sink.packet(sink.context,item.value,SdkPacketType(layout,length,bytes,components));
        }
        at+=1u64;
    }
}

SdkArgument sdk_packet(SdkResourceEmission out, SdkArgumentKind kind, usize count) on cpu {
    usize base = unsafe_position<SdkResourceState>(out.state).local;
    usize fields = usize(sdk_packet_layout(kind).fields);
    unsafe_position<SdkResourceState>(out.state).local = base + count * max(1u64,fields);
    return SdkArgument(kind, base, count);
}

void sdk_store(SdkResourceEmission out, SdkResourceHost host, usize slot, usize reg) on cpu
    requires nonzero(host.emit) {
    write_local(out.instruction,OP_STORE_LOCAL,slot,reg);
    host.emit(out.block,out.instruction);
}

usize sdk_bits(SdkResourceEmission out, SdkResourceHost host, u32 scalar, usize value) on cpu
    requires nonzero(host.emit) requires nonzero(host.register) {
    u32 bits_type = scalar;
    usize bits = value;
    if (scalar == u32(BuiltinScalar::F32) || scalar == u32(BuiltinScalar::F64)) {
        bits_type = scalar == u32(BuiltinScalar::F32) ? u32(BuiltinScalar::U32) : u32(BuiltinScalar::U64);
        bits = sdk_bitcast(out,host,bits_type,bits);
    }
    if (bits_type != u32(BuiltinScalar::U64)) {
        bits = sdk_cast(out,host,u32(BuiltinScalar::U64),bits);
    }
    return bits;
}

void sdk_allocate(SdkResourceEmission out, SdkResourceHost host, usize index) on cpu
    requires nonzero(host.emit) requires nonzero(host.call) requires nonzero(host.register) {
    usize value = sdk_constant(out, host, u32(BuiltinScalar::U32), index);
    let arguments = array<SdkArgument,3>(
        SdkArgument(SdkArgumentKind::Original, 0u64, 0u64),
        SdkArgument(SdkArgumentKind::U32, value, 0u64),
        SdkArgument(SdkArgumentKind::Original, 1u64, 0u64));
    let symbol="blink_allocate";
    host.call(unsafe_position<SdkResourceState>(out.state).locals,out.block,
        Span(address_of(symbol[0]),14u64,1u64),0,address_of(arguments[0]),3u64);
}

void sdk_run(SdkResourceEmission out, SdkResourceHost host, SdkResourceLayout layout,
    Span source, usize index) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.emit) requires nonzero(host.call) requires nonzero(host.register) {
    usize at = 1u64;
    SdkArgument data = sdk_packet(out, SdkArgumentKind::Datasets, layout.datasets);
    usize dataset_slot = 0u64;
    while (dataset_slot < layout.datasets * 2u64) {
        sdk_store(out, host, data.value + dataset_slot, sdk_operand(source, at, host.ir));
        at += 1u64;
        dataset_slot += 1u64;
    }

    // The producer's scalar argument order is the original uniform layout order.
    usize words_base = unsafe_position<SdkResourceState>(out.state).local;
    usize words = 0u64;
    usize uniform = 0u64;
    while (uniform < layout.uniforms.count) {
        Span components = host.ir.inspect(node_at(layout.uniforms, uniform, N_UNIFORM)).first;
        usize field = 0u64;
        while (field < components.count) {
            u32 scalar = u32(host.ir.inspect(node_at(components, field, N_COMPONENT)).c);
            usize kind = sdk_constant(out, host, u32(BuiltinScalar::U32), u64(scalar));
            usize bits = sdk_bits(out, host, scalar, sdk_operand(source, at, host.ir));
            at += 1u64;
            sdk_store(out, host, words_base + words, kind);
            sdk_store(out, host, words_base + words + 1u64, bits);
            words += 2u64;
            field += 1u64;
        }
        uniform += 1u64;
    }
    SdkArgument values = sdk_packet(out, SdkArgumentKind::Uniforms, words / 2u64);
    SdkArgument textures = sdk_packet(out, SdkArgumentKind::Textures, layout.textures);
    usize texture_slot = 0u64;
    while (texture_slot < layout.textures) {
        sdk_store(out, host, textures.value + texture_slot, sdk_operand(source, at, host.ir));
        at += 1u64;
        texture_slot += 1u64;
    }

    usize program_id = sdk_constant(out, host, u32(BuiltinScalar::U32), index);
    let arguments = array<SdkArgument,5>(
        SdkArgument(SdkArgumentKind::Original, 0u64, 0u64),
        SdkArgument(SdkArgumentKind::U32, program_id, 0u64), data, values, textures);
    let symbol="blink_run";
    host.call(unsafe_position<SdkResourceState>(out.state).locals,out.block,
        Span(address_of(symbol[0]),9u64,1u64),0,address_of(arguments[0]),5u64);
}

struct SdkLimit { usize value; usize count; };

SdkLimit sdk_limit(SdkResourceEmission out, SdkResourceHost host, usize source,
    u32 distance, usize one) on cpu requires nonzero(host.emit) requires nonzero(host.register) {
    if (distance == 0) {
        // A strict upper bound of UINT32_MAX + 1 carries no new fact.
        usize maximum = sdk_constant(out, host, u32(BuiltinScalar::U32), 4294967295u64);
        usize valid = sdk_binary(out, host, NATIVE_COMPARE,COMPARE_NOT_EQUAL, u32(BuiltinScalar::Bool), source, maximum);
        usize count = sdk_cast(out,host,u32(BuiltinScalar::U32),valid);
        usize value = sdk_binary(out, host, NATIVE_ADD,u8(0), u32(BuiltinScalar::U32), source, one);
        return SdkLimit(value, count);
    }
    if (distance == 1) { return SdkLimit(source, one); }
    usize removed = sdk_constant(out, host, u32(BuiltinScalar::U32), u64(distance - 1));
    usize small = sdk_binary(out, host, NATIVE_COMPARE,u8(COMPARE_LESS), u32(BuiltinScalar::Bool), source, removed);
    usize clipped = sdk_select(out,host,small,source,removed);
    return SdkLimit(sdk_binary(out, host, NATIVE_SUBTRACT,u8(0), u32(BuiltinScalar::U32), source, clipped), one);
}

void sdk_complete_field(SdkResourceEmission out, SdkResourceHost host, SdkCompletion field,
    Span source) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.emit) requires nonzero(host.call) requires nonzero(host.register) {
    SdkArgument ranges = sdk_packet(out, SdkArgumentKind::Intervals, field.lower.count);
    usize range_row = 0u64;
    while (range_row < field.lower.count) {
        usize lower = sdk_constant(out, host, u32(BuiltinScalar::U64), word_at(field.lower, range_row));
        usize upper = sdk_constant(out, host, u32(BuiltinScalar::U64), word_at(field.upper, range_row));
        sdk_store(out, host, ranges.value + range_row * 2u64, lower);
        sdk_store(out, host, ranges.value + range_row * 2u64 + 1u64, upper);
        range_row += 1u64;
    }
    SdkArgument bounds = sdk_packet(out, SdkArgumentKind::Limits, field.parameters.count);
    usize count = sdk_constant(out, host, u32(BuiltinScalar::U32), 0u64);
    usize one = sdk_constant(out, host, u32(BuiltinScalar::U32), 1u64);
    usize stride = sdk_constant(out, host, u32(BuiltinScalar::U32), size_of<u32>());
    usize limit_row = 0u64;
    while (limit_row < field.parameters.count) {
        usize source_value = sdk_operand(source, 3u64 + word_at(field.parameters, limit_row), host.ir);
        address at = node_at(field.distances, limit_row, N_INSTRUCTION).data;
        SdkLimit limit = sdk_limit(out, host, source_value, unsafe_position<u32>(at), one);
        usize offset = sdk_binary(out, host, NATIVE_MULTIPLY,u8(0), u32(BuiltinScalar::U32), count, stride);
        write_local_indexed_store(out.instruction,bounds.value,bounds.count,offset,0,limit.value);
        host.emit(out.block,out.instruction);
        count = sdk_binary(out, host, NATIVE_ADD,u8(0), u32(BuiltinScalar::U32), count, limit.count);
        limit_row += 1u64;
    }

    usize field_offset = sdk_constant(out, host, u32(BuiltinScalar::U32), u64(field.offset));
    usize offset = sdk_binary(out, host, NATIVE_ADD,u8(0), u32(BuiltinScalar::U32),
        sdk_operand(source, 2u64, host.ir), field_offset);
    usize mask = sdk_constant(out, host, u32(BuiltinScalar::U64), field.mask);
    usize bits = sdk_constant(out, host, u32(BuiltinScalar::U64), field.bits);
    usize range_count = sdk_constant(out, host, u32(BuiltinScalar::U64), field.lower.count);
    usize limit_count = sdk_cast(out,host,u32(BuiltinScalar::U64),count);
    let arguments = array<SdkArgument,9>(
        SdkArgument(SdkArgumentKind::Original, 0u64, 0u64),
        SdkArgument(SdkArgumentKind::Original, 1u64, 0u64),
        SdkArgument(SdkArgumentKind::U32, offset, 0u64), ranges,
        SdkArgument(SdkArgumentKind::U64, range_count, 0u64), bounds,
        SdkArgument(SdkArgumentKind::U64, limit_count, 0u64),
        SdkArgument(SdkArgumentKind::U64, mask, 0u64),
        SdkArgument(SdkArgumentKind::U64, bits, 0u64));
    let symbol="blink_complete_field";
    host.call(unsafe_position<SdkResourceState>(out.state).locals,out.block,
        Span(address_of(symbol[0]),20u64,1u64),1,address_of(arguments[0]),9u64);
}

bool sdk_resource_call(SdkResourceEmission out, read SdkResourceInput input,
    SdkResourceHost host, Node call) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.emit) requires nonzero(host.call)
    requires nonzero(host.layout) requires nonzero(host.completions) requires nonzero(host.completion) requires nonzero(host.register) {
    View invocation = host.ir.inspect(call);
    View target = host.ir.inspect(invocation.left);
    if(target.tag!=0){return false;}
    let resource=application_resource_slot(target.first,target.second);
    if(resource.kind==ApplicationResourceKind::Allocate){
        sdk_allocate(out,host,resource.index);
        return true;
    }
    if(resource.kind==ApplicationResourceKind::Run){
        sdk_run(out,host,host.layout(input.programs,resource.index),invocation.first,resource.index);
        return true;
    }
    if(resource.kind!=ApplicationResourceKind::Complete){return false;}
    Span fields=host.completions(input.completions,resource.index);
    usize row = 0u64;
    while (row < fields.count) {
        SdkCompletion field = host.completion(node_at(fields, row, N_INSTRUCTION).data);
        sdk_complete_field(out, host, field, invocation.first);
        row += 1u64;
    }
    return true;
}

extern "C" void sdk_resource_block(address state, read SdkResourceInput input,
    SdkResourceHost host,address block,address instruction_slot) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.next) requires nonzero(host.child)
    requires nonzero(host.block) requires nonzero(host.keep)
    requires nonzero(host.emit)
    requires nonzero(host.call) requires nonzero(host.layout)
    requires nonzero(host.completions) requires nonzero(host.completion) requires nonzero(host.register) {
    SdkResourceEmission out = SdkResourceEmission(state,block,instruction_slot);
    Node current = host.next(block);
    while (address_bits(current.data) != 0u64) {
        View instruction = host.ir.inspect(current);
        u32 kind = instruction.tag;
        if (kind == OP_SCOPE || kind == OP_BRANCH || kind == OP_LOOP_VALUE) {
            host.block(host.child(block, 0), state, address_of(input), host);
            if (kind != OP_SCOPE) {
                host.block(host.child(block, 1), state, address_of(input), host);
            }
        }
        if (kind != OP_INVOKE || !sdk_resource_call(out, input, host, instruction.left)) {
            host.keep(block);
        }
        current = host.next(block);
    }
}

void sdk_resource_body(SdkResourceBody body, read SdkResourceInput input, SdkResourceHost host) on cpu
    requires nonzero(host.last_local) requires nonzero(host.block) {
    SdkResourceState state = SdkResourceState(body.registers, body.locals,
        host.last_local(body.locals));
    host.block(body.code, address_of(state), address_of(input), host);
}

void sdk_resource_stages(Span stages, read SdkResourceInput input, SdkResourceHost host) on cpu
    requires nonzero(host.stage) requires nonzero(host.last_local) requires nonzero(host.block) {
    usize index = 0u64;
    while (index < stages.count) {
        SdkResourceStage stage = host.stage(node_at(stages, index, N_STAGE).data);
        sdk_resource_body(stage.main, input, host);
        if (address_bits(stage.project.code) != 0u64) { sdk_resource_body(stage.project, input, host); }
        if (address_bits(stage.identity.code) != 0u64) {
            sdk_resource_body(stage.identity, input, host);
            sdk_resource_body(stage.combine, input, host);
        }
        index += 1u64;
    }
}

extern "C" void lower_sdk_resources(read SdkResourceInput input, SdkResourceHost host) on cpu
    requires nonzero(host.function) requires nonzero(host.stages) requires nonzero(host.stage)
    requires nonzero(host.last_local) requires nonzero(host.block) {
    usize function_index = 0u64;
    while (function_index < input.functions.count) {
        SdkResourceBody body = host.function(node_at(input.functions, function_index, N_INSTRUCTION).data);
        sdk_resource_body(body, input, host);
        function_index += 1u64;
    }
    sdk_resource_stages(input.root, input, host);
    usize program_index = 0u64;
    while (program_index < input.program_count) {
        sdk_resource_stages(host.stages(input.programs, program_index), input, host);
        program_index += 1u64;
    }
}
