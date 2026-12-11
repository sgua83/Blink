module bootstrap.ir_sdk_resources;
import codec.ir_dataflow;
import codec.type_layout;
import codec.builtin_type;
import bootstrap.ir_dataflow;
import blink.windows.native_rows;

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

extern "C" void sdk_call_arguments(address arguments,usize count,address context,
    cfn<void,address,usize> original,cfn<void,address,u8,usize> scalar,
    cfn<void,address,usize,SdkPacketType> packet) on cpu
    requires nonzero(original) requires nonzero(scalar) requires nonzero(packet) {
    let ds_name="@blink.DatasetBinding";
    let ds_f0="handle";
    let ds_f1="offset";
    let uni_name="@blink.UniformValue";
    let uni_f0="kind";
    let uni_f1="bits";
    let int_name="@blink.ElementInterval";
    let int_f0="lower";
    let int_f1="upper";
    let empty=Span(address(),0u64,1u64);
    let empty_field=SdkPacketField(empty,u8(0),0);
    usize at=0u64;
    while(at<count){
        let item=unsafe_position<SdkArgument>(unsafe_address(address_bits(arguments)+at*size_of<SdkArgument>()));
        if(item.kind==SdkArgumentKind::Original){original(context,item.value);}
        else if(item.kind==SdkArgumentKind::U32 || item.kind==SdkArgumentKind::U64){
            let scalar_kind=item.kind==SdkArgumentKind::U32 ? NATIVE_U32 : NATIVE_U64;
            scalar(context,scalar_kind,item.value);
        }else{
            SdkPacketLayout layout=SdkPacketLayout(empty,
                item.kind==SdkArgumentKind::Textures ? NATIVE_U64 : NATIVE_U32,
                item.kind==SdkArgumentKind::Textures ? 8 : 4,
                item.kind==SdkArgumentKind::Textures ? 8 : 4,0,
                array<SdkPacketField,2>(empty_field,empty_field));
            if(item.kind==SdkArgumentKind::Datasets){
                layout=SdkPacketLayout(Span(address_of(ds_name[0]),21u64,1u64),u8(0),8,4,2,
                    array<SdkPacketField,2>(SdkPacketField(Span(address_of(ds_f0[0]),6u64,1u64),NATIVE_U32,0),
                        SdkPacketField(Span(address_of(ds_f1[0]),6u64,1u64),NATIVE_U32,4)));
            }else if(item.kind==SdkArgumentKind::Uniforms){
                layout=SdkPacketLayout(Span(address_of(uni_name[0]),19u64,1u64),u8(0),16,8,2,
                    array<SdkPacketField,2>(SdkPacketField(Span(address_of(uni_f0[0]),4u64,1u64),NATIVE_U32,0),
                        SdkPacketField(Span(address_of(uni_f1[0]),4u64,1u64),NATIVE_U64,8)));
            }else if(item.kind==SdkArgumentKind::Intervals){
                layout=SdkPacketLayout(Span(address_of(int_name[0]),22u64,1u64),u8(0),16,8,2,
                    array<SdkPacketField,2>(SdkPacketField(Span(address_of(int_f0[0]),5u64,1u64),NATIVE_U64,0),
                        SdkPacketField(Span(address_of(int_f1[0]),5u64,1u64),NATIVE_U64,8)));
            }
            let length=u32(item.count);
            let bytes=u32(fixed_array(layout.size,layout.alignment,length).size);
            let components=u64(length)*max(1u64,u64(layout.fields));
            packet(context,item.value,SdkPacketType(layout,length,bytes,components));
        }
        at+=1u64;
    }
}

SdkArgument sdk_packet(SdkResourceEmission out, SdkArgumentKind kind, usize count) on cpu {
    usize base = unsafe_position<SdkResourceState>(out.state).local;
    usize fields = (kind == SdkArgumentKind::Datasets || kind == SdkArgumentKind::Uniforms
        || kind == SdkArgumentKind::Intervals) ? 2u64 : 1u64;
    unsafe_position<SdkResourceState>(out.state).local = base + count * fields;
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
    requires nonzero(host.block) {
    SdkResourceState state = SdkResourceState(body.registers, body.locals, body.local);
    host.block(body.code, address_of(state), address_of(input), host);
}

void sdk_resource_stages(Span stages, read SdkResourceInput input, SdkResourceHost host) on cpu
    requires nonzero(host.stage) requires nonzero(host.block) {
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
    requires nonzero(host.block) {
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

const usize DEAD_SLOT = 18446744073709551615u64;

struct ResourceScanState {
    address types;
    usize type_count;
    address programs;
    usize program_count;
    address completions;
    usize completion_count;
    address pending;
    usize pending_count;
    u32 task_starts;
};

usize slot_get(address table, usize index) on cpu {
    return unsafe_position<usize>(unsafe_address(address_bits(table) + index * size_of<usize>()));
}

void slot_set(address table, usize index, usize value) on cpu {
    unsafe_position<usize>(unsafe_address(address_bits(table) + index * size_of<usize>())) = value;
}

void init_dead_slots(address table, usize count) on cpu {
    usize i = 0u64;
    while (i < count) {
        slot_set(table, i, DEAD_SLOT);
        i += 1u64;
    }
}

u32 compact_slots(address table, usize count) on cpu {
    usize old = 0u64;
    usize out = 0u64;
    u32 moved = 0;
    while (old < count) {
        if (slot_get(table, old) != DEAD_SLOT) {
            slot_set(table, old, out);
            if (old != out) { moved = 1; }
            out += 1u64;
        }
        old += 1u64;
    }
    return moved;
}

Span span_at(Span spans, usize index) on cpu {
    return unsafe_position<Span>(unsafe_address(address_bits(spans.data) + index * spans.stride));
}

void scan_resource_block(Span code, Host ir, inout ResourceScanState state) on cpu
    requires nonzero(ir.inspect) {
    usize i = 0u64;
    while (i < code.count) {
        View inst = ir.inspect(node_at(code, i, N_INSTRUCTION));
        u32 kind = inst.tag;
        if (kind == OP_INVOKE) {
            View invocation = ir.inspect(inst.left);
            View target = ir.inspect(invocation.left);
            if (target.tag == 0) {
                ApplicationResourceSlot resource = application_resource_slot(target.first, target.second);
                if (resource.kind == ApplicationResourceKind::Allocate && resource.index < state.type_count) {
                    slot_set(state.types, resource.index, resource.index);
                } else if (resource.kind == ApplicationResourceKind::Run && resource.index < state.program_count) {
                    if (slot_get(state.programs, resource.index) == DEAD_SLOT) {
                        slot_set(state.programs, resource.index, resource.index);
                        slot_set(state.pending, state.pending_count, resource.index);
                        state.pending_count += 1u64;
                    }
                } else if (resource.kind == ApplicationResourceKind::Complete && resource.index < state.completion_count) {
                    slot_set(state.completions, resource.index, resource.index);
                } else if (resource.kind == ApplicationResourceKind::TaskStart) {
                    state.task_starts = 1;
                }
            }
        } else if (kind == OP_SCOPE || kind == OP_CLEANUP) {
            scan_resource_block(inst.first, ir, state);
        } else if (kind == OP_BRANCH || kind == OP_LOOP_VALUE) {
            scan_resource_block(inst.first, ir, state);
            scan_resource_block(inst.second, ir, state);
        }
        i += 1u64;
    }
}

void rename_resource_symbol(address item, ApplicationResourceKind kind, usize mapped,
    cfn<void,address,Span> rename) on cpu requires nonzero(rename) {
    array<u8,40> buf = array<u8,40>(u8(0));
    u32 len = 0;
    if (kind == ApplicationResourceKind::Allocate) {
        let prefix = "blink_allocate_";
        for (i in 0..15) { buf[i] = prefix[i]; }
        len = 15;
    } else if (kind == ApplicationResourceKind::Run) {
        let prefix = "blink_run_";
        for (i in 0..10) { buf[i] = prefix[i]; }
        len = 10;
    } else {
        let prefix = "blink_complete_";
        for (i in 0..15) { buf[i] = prefix[i]; }
        len = 15;
    }
    array<u8,20> digits = array<u8,20>(u8(0));
    usize value = mapped;
    u32 start = 19;
    for (i in 0..20) {
        start = 19 - i;
        digits[start] = u8(48u64 + value % 10u64);
        value /= 10u64;
        if (value == 0u64) { break; }
    }
    u32 count = 20 - start;
    for (i in 0..20) {
        if (i >= count) { break; }
        u32 dst = len + i;
        u32 src = start + i;
        if (dst < 40 && src < 20) { buf[dst] = digits[src]; }
    }
    rename(item, Span(address_of(buf[0]), u64(len + count), 1u64));
}

void rewrite_resource_block(Span code, ResourceCompactionHost host, read ResourceScanState state) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.rename) {
    usize i = 0u64;
    while (i < code.count) {
        Node item = node_at(code, i, N_INSTRUCTION);
        View inst = host.ir.inspect(item);
        u32 kind = inst.tag;
        if (kind == OP_INVOKE) {
            View invocation = host.ir.inspect(inst.left);
            View target = host.ir.inspect(invocation.left);
            if (target.tag == 0) {
                ApplicationResourceSlot resource = application_resource_slot(target.first, target.second);
                usize mapped = DEAD_SLOT;
                if (resource.kind == ApplicationResourceKind::Allocate && resource.index < state.type_count) {
                    mapped = slot_get(state.types, resource.index);
                } else if (resource.kind == ApplicationResourceKind::Run && resource.index < state.program_count) {
                    mapped = slot_get(state.programs, resource.index);
                } else if (resource.kind == ApplicationResourceKind::Complete && resource.index < state.completion_count) {
                    mapped = slot_get(state.completions, resource.index);
                }
                if (mapped != DEAD_SLOT && mapped != resource.index) {
                    rename_resource_symbol(item.data, resource.kind, mapped, host.rename);
                }
            }
        } else if (kind == OP_SCOPE || kind == OP_CLEANUP) {
            rewrite_resource_block(inst.first, host, state);
        } else if (kind == OP_BRANCH || kind == OP_LOOP_VALUE) {
            rewrite_resource_block(inst.first, host, state);
            rewrite_resource_block(inst.second, host, state);
        }
        i += 1u64;
    }
}

void scan_stage_list(Span stages, ResourceCompactionHost host, inout ResourceScanState state) on cpu
    requires nonzero(host.ir.inspect) {
    usize i = 0u64;
    while (i < stages.count) {
        View stage = host.ir.inspect(node_at(stages, i, N_STAGE));
        if (stage.first.count != 0u64) { scan_resource_block(stage.first, host.ir, state); }
        View op = host.ir.inspect(stage.left);
        if (op.tag == 2 || op.tag == 3 || op.tag == 4) {
            View custom = host.ir.inspect(op.left);
            if (custom.first.count != 0u64) {
                Span project = host.ir.inspect(node_at(custom.first, 0u64, N_VALUE_CODE)).first;
                if (project.count != 0u64) { scan_resource_block(project, host.ir, state); }
            }
            Span identity = host.ir.inspect(custom.left).first;
            if (identity.count != 0u64) { scan_resource_block(identity, host.ir, state); }
            Span combine = host.ir.inspect(custom.right).first;
            if (combine.count != 0u64) { scan_resource_block(combine, host.ir, state); }
        }
        i += 1u64;
    }
}

void rewrite_stage_list(Span stages, ResourceCompactionHost host, read ResourceScanState state) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.rename) {
    usize i = 0u64;
    while (i < stages.count) {
        View stage = host.ir.inspect(node_at(stages, i, N_STAGE));
        if (stage.first.count != 0u64) { rewrite_resource_block(stage.first, host, state); }
        View op = host.ir.inspect(stage.left);
        if (op.tag == 2 || op.tag == 3 || op.tag == 4) {
            View custom = host.ir.inspect(op.left);
            if (custom.first.count != 0u64) {
                Span project = host.ir.inspect(node_at(custom.first, 0u64, N_VALUE_CODE)).first;
                if (project.count != 0u64) { rewrite_resource_block(project, host, state); }
            }
            Span identity = host.ir.inspect(custom.left).first;
            if (identity.count != 0u64) { rewrite_resource_block(identity, host, state); }
            Span combine = host.ir.inspect(custom.right).first;
            if (combine.count != 0u64) { rewrite_resource_block(combine, host, state); }
        }
        i += 1u64;
    }
}

extern "C" u32 compact_application_resources(read ResourceCompactionInput input, ResourceCompactionHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.stages)
    requires nonzero(host.rename) requires nonzero(host.retain) {
    address arena = scratch_create();
    address types = input.type_count != 0u64 ? scratch_alloc(arena, input.type_count * size_of<usize>()) : address();
    address programs = input.program_count != 0u64 ? scratch_alloc(arena, input.program_count * size_of<usize>()) : address();
    address completions = input.completion_count != 0u64 ? scratch_alloc(arena, input.completion_count * size_of<usize>()) : address();
    address pending = input.program_count != 0u64 ? scratch_alloc(arena, input.program_count * size_of<usize>()) : address();
    init_dead_slots(types, input.type_count);
    init_dead_slots(programs, input.program_count);
    init_dead_slots(completions, input.completion_count);
    ResourceScanState state = ResourceScanState(
        types, input.type_count, programs, input.program_count,
        completions, input.completion_count, pending, 0u64, 0
    );
    usize block_index = 0u64;
    while (block_index < input.blocks.count) {
        scan_resource_block(span_at(input.blocks, block_index), host.ir, state);
        block_index += 1u64;
    }
    while (state.pending_count != 0u64) {
        state.pending_count -= 1u64;
        usize program_index = slot_get(state.pending, state.pending_count);
        scan_stage_list(host.stages(input.programs, program_index), host, state);
    }
    u32 moved = compact_slots(state.types, state.type_count)
        | compact_slots(state.programs, state.program_count)
        | compact_slots(state.completions, state.completion_count);
    if (moved != 0) {
        block_index = 0u64;
        while (block_index < input.blocks.count) {
            rewrite_resource_block(span_at(input.blocks, block_index), host, state);
            block_index += 1u64;
        }
        usize program_index = 0u64;
        while (program_index < state.program_count) {
            if (slot_get(state.programs, program_index) != DEAD_SLOT) {
                rewrite_stage_list(host.stages(input.programs, program_index), host, state);
            }
            program_index += 1u64;
        }
    }
    host.retain(input.resources, state.types, state.programs, state.completions);
    u32 task_starts = state.task_starts;
    scratch_destroy(arena);
    return task_starts;
}
