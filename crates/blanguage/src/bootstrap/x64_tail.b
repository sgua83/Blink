module bootstrap.x64_tail;
import blink.windows.native_rows;
import bootstrap.names;
import bootstrap.scalar_values;
import bootstrap.unwind;
import codec.builtin_type;
import codec.native_code_store;

// The leaf touches each page from the caller's stack pointer to the new end.
// It preserves RAX and the argument registers. Its internal branches are fixed.
const u32 STACK_PROBE_LENGTH = 52;

const array<u8,STACK_PROBE_LENGTH> STACK_PROBE = array<u8,STACK_PROBE_LENGTH>(
    u8(0x4c), u8(0x8b), u8(0xd4), u8(0x49), u8(0x83), u8(0xc2), u8(0x08), u8(0x49), u8(0x89), u8(0xc3),
    u8(0x49), u8(0x81), u8(0xfb), u8(0x00), u8(0x10), u8(0x00), u8(0x00),
    u8(0x0f), u8(0x82), u8(0x16), u8(0x00), u8(0x00), u8(0x00),
    u8(0x49), u8(0x81), u8(0xea), u8(0x00), u8(0x10), u8(0x00), u8(0x00),
    u8(0x41), u8(0x85), u8(0x02), u8(0x49), u8(0x81), u8(0xeb), u8(0x00), u8(0x10), u8(0x00), u8(0x00),
    u8(0xe9), u8(0xdd), u8(0xff), u8(0xff), u8(0xff),
    u8(0x4d), u8(0x29), u8(0xda), u8(0x41), u8(0x85), u8(0x02), u8(0xc3)
);

u64 append_stack_probe(address image, u64 end, u64 call_field) on cpu {
    u64 base = address_bits(image);
    patch_relative(unsafe_address(base + call_field), call_field, end);
    for (index in 0..STACK_PROBE_LENGTH) {
        unsafe_position<u8>(unsafe_address(base + end + u64(index))) = STACK_PROBE[index];
    }
    return end + u64(STACK_PROBE_LENGTH);
}

address literal_use_at(address uses,u64 index) on cpu {
    return unsafe_address(address_bits(uses)+index*size_of<LiteralUse>());
}

void register_literal(inout LiteralUses uses, u64 field, u64 bits, bool wide) on cpu {
    if (uses.count == uses.capacity) {
        u64 capacity = uses.capacity == 0u64 ? 4u64 : uses.capacity * 2u64;
        address data = realloc_bytes(uses.data, capacity * size_of<LiteralUse>());
        if (data == address()) { abort_memory(); }
        uses.data = data;
        uses.capacity = capacity;
    }
    unsafe_position<LiteralUse>(literal_use_at(uses.data, uses.count)) =
        LiteralUse(bits, field, uses.count, u64(wide));
    uses.count += 1u64;
}

void drop_literal_uses(read LiteralUses uses) on cpu {
    free_bytes(uses.data);
}

extern "C" bool literal_use_before(address left,address right,address context) on cpu {
    LiteralUse a=unsafe_position<LiteralUse>(left);
    LiteralUse b=unsafe_position<LiteralUse>(right);
    if(a.bits!=b.bits){return a.bits<b.bits;}
    if(a.wide!=b.wide){return a.wide<b.wide;}
    return a.ordinal<b.ordinal;
}

bool same_literal(LiteralUse left,LiteralUse right) on cpu {
    return left.bits==right.bits && left.wide==right.wide;
}

void tail_region(address regions,u64 ordinal,u64 end,TailRegionKind kind) on cpu {
    address target=unsafe_address(address_bits(regions)+ordinal*size_of<TailRegion>());
    unsafe_position<TailRegion>(target)=TailRegion(end,kind);
}

u64 literal_start(u64 from) on cpu {
    return ((from + 3u64) / 4u64) * 4u64;
}

void literal_padding(u64 base, u64 from, u64 start) on cpu {
    u64 cursor = from;
    while (cursor < start) {
        put_byte(base + cursor, u8(0));
        cursor += 1u64;
    }
}

void write_tail_reference(address code,u64 target,Span fields) on cpu {
    NcTailRefOut output=native_code_reserve_tail_fields(code,target,fields.count);
    u64 source=address_bits(fields.data);
    u64 destination=address_bits(output.fields);
    usize index=0u64;
    while(index<fields.count){
        u64 field=unsafe_position<u64>(unsafe_address(source+index*fields.stride));
        unsafe_position<u64>(unsafe_address(destination+index*size_of<u64>()))=field;
        index+=1u64;
    }
    native_code_publish_tail_ref(output.entry,fields.count);
}

TailLeafStorage reserve_code_leaf(address code,u64 bytes,u64 regions) on cpu {
    NcLeafOut out=native_code_reserve_leaf(code,bytes,regions);
    return TailLeafStorage(out.image,out.unwind,out.regions);
}

void complete_code_tail(address code,CodeTail tail) on cpu {
    native_code_complete_tail(code,NcCodeTail(tail.end,tail.region_count,tail.unwind_bytes,tail.function_end,tail.stack_bytes));
}

void write_code_tail(u64 end,u32 stack_bytes,u64 probe,read LiteralUses literals,Span operations,u8 prolog,
    address code) on cpu {
    address uses = literals.data;
    u64 use_count = literals.count;
    // LiteralUse is four consecutive u64 words. The sorter moves each complete row.
    sort_rows<array<u64,4>>(uses,use_count,address(),c_function(literal_use_before));
    u64 probe_count=u64(probe!=0u64);
    u64 probe_end=end+probe_count*u64(STACK_PROBE_LENGTH);
    u64 first_literal=use_count!=0u64 ? literal_start(probe_end) : probe_end;
    u64 bytes=first_literal-end;
    u64 references=probe_count;
    u64 index=0u64;
    LiteralUse previous=LiteralUse(0u64,0u64,0u64,0u64);
    while(index<use_count){
        LiteralUse item=unsafe_position<LiteralUse>(literal_use_at(uses,index));
        if(index==0u64 || !same_literal(item,previous)){
            bytes+=4u64+item.wide*4u64;
            references+=1u64;
            previous=item;
        }
        index+=1u64;
    }
    // The Win64 header is four bytes, followed by up to six bytes per operation and alignment.
    u64 unwind_capacity=4u64+((6u64*operations.count+3u64)/4u64)*4u64;
    NcTailStorage storage=native_code_reserve_tail(code,bytes,references+u64(first_literal!=probe_end),references,unwind_capacity);
    u64 unwind_bytes=unwind_write(operations.data,operations.count,prolog,storage.unwind);
    u64 count=0u64;
    if(probe!=0u64){
        append_stack_probe(storage.image,end,probe);
        write_tail_reference(code,end,Span(address_of(probe),1u64,size_of<u64>()));
        tail_region(storage.regions,count,probe_end,TailRegionKind::StackProbe);
        count+=1u64;
    }
    u64 base=address_bits(storage.image);
    if(first_literal!=probe_end){
        literal_padding(base,probe_end,first_literal);
        tail_region(storage.regions,count,first_literal,TailRegionKind::Alignment);
        count+=1u64;
    }
    u64 cursor=first_literal;
    index=0u64;
    while(index<use_count){
        u64 first=index;
        address group=literal_use_at(uses,first);
        LiteralUse literal=unsafe_position<LiteralUse>(group);
        u64 start=cursor;
        write_word(base+cursor,u32(literal.bits));
        cursor+=4u64;
        if(literal.wide!=0u64){
            write_word(base+cursor,u32(literal.bits>>32));
            cursor+=4u64;
        }
        while(index<use_count){
            LiteralUse item=unsafe_position<LiteralUse>(literal_use_at(uses,index));
            if(!same_literal(literal,item)){break;}
            patch_relative(unsafe_address(base+item.field),item.field,start);
            index+=1u64;
        }
        address fields=address_of(unsafe_position<LiteralUse>(group).field);
        write_tail_reference(code,start,Span(fields,index-first,size_of<LiteralUse>()));
        tail_region(storage.regions,count,cursor,TailRegionKind::Literal);
        count+=1u64;
    }
    complete_code_tail(code,CodeTail(cursor,count,unwind_bytes,end,stack_bytes));
}

extern "C" ApplicationEntry application_entry(address output) on cpu {
    u64 start = address_bits(output);
    // Four Win64 home slots plus alignment at the process entry.
    u8 frame = u8(40);
    u64 prolog = register_instruction(start, u16(0x83), u8(0), true, u8(5), u8(4));
    put_byte(prolog, frame);
    prolog += 1u64;

    put_byte(prolog, u8(0xe8));
    u64 main_field = prolog + 1u64;
    write_word(main_field, 0);

    // Pass main's return value in ECX to ExitProcess.
    u64 exit = store_bits(main_field + 4u64, move_gpr(u8(1)), u8(0), 4);
    SymbolEncoding call = import_transfer(false, unsafe_address(exit));
    return ApplicationEntry(u32(exit - start + call.length), u32(frame), u32(prolog - start),
                            u32(main_field - start), u32(exit - start + call.field));
}

extern "C" ModuleFactoryCode module_factory_code(u64 bytes, u64 codes, address output) on cpu {
    u64 start = address_bits(output);
    MoveLocation data = MoveLocation(IMAGE_DATA, MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    MoveLocation size = MoveLocation(IMAGE_BYTES, MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    MoveLocation code = MoveLocation(IMAGE_CODE, MOVE_MEMORY, u8(1), NO_INDEX, u8(0));
    MoveLocation count = MoveLocation(IMAGE_CODES, MOVE_MEMORY, u8(1), NO_INDEX, u8(0));

    SymbolEncoding image = symbol_target(false, output);
    u64 cursor = store_bits(start + image.length, data, u8(0), 8);
    cursor = store_bits(move_immediate(cursor, u8(0), bytes, true), size, u8(0), 8);
    u64 ranges = cursor;
    SymbolEncoding table = symbol_target(false, unsafe_address(ranges));
    cursor = store_bits(ranges + table.length, code, u8(0), 8);
    cursor = store_bits(move_immediate(cursor, u8(0), codes, true), count, u8(0), 8);
    cursor = store_bits(cursor, move_gpr(u8(0)), u8(1), 8);
    put_byte(cursor, u8(0xc3));
    return ModuleFactoryCode(cursor + 1u64 - start, image.field, ranges + table.field - start);
}

u64 resource_tail_field(u64 at) on cpu {
    u64 field = jump_field(at);
    write_word(field, 0);
    return field;
}

extern "C" FrameCreateCode frame_create_code(address output) on cpu {
    u64 start = address_bits(output);
    MoveLocation slot = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
    // Move on_error and context ahead of the linker-owned factory table and count.
    u64 cursor = store_bits(start, move_gpr(u8(9)), u8(2), 8);
    cursor = store_bits(cursor, move_gpr(u8(8)), u8(1), 8);
    u64 count_end = load_bits(cursor, u8(2), slot, true);
    u64 factory_end = encode_operand_instruction(count_end, u16(0x8d), u8(0), true, u8(1), slot);
    u64 target = resource_tail_field(factory_end) - start;
    return FrameCreateCode(target + 4u64, factory_end - start - 4u64,
                           count_end - start - 4u64, target);
}

extern "C" ResourceTailCode resource_allocate_code(u32 index, address output) on cpu {
    u64 start = address_bits(output);
    MoveLocation slot = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
    u64 cursor = store_bits(start, move_gpr(u8(9)), u8(8), 4);
    u64 base_end = load_bits(cursor, u8(8), slot, false);
    cursor = base_end;
    if (index != 0) {
        cursor = register_instruction(cursor, u16(0x81), u8(0), false, u8(0), u8(8));
        write_word(cursor, index);
        cursor += 4u64;
    }
    u64 target = resource_tail_field(cursor) - start;
    return ResourceTailCode(target + 4u64, base_end - start - 4u64, target);
}

extern "C" ResourceTailCode task_start_code(address output) on cpu {
    u64 start = address_bits(output);
    MoveLocation slot = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
    // The sixth Win64 argument follows the return address, four home slots and argument five.
    MoveLocation index = MoveLocation(48u64, MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
    u64 base_end = load_bits(start, u8(0), slot, false);
    u64 cursor = encode_operand_instruction(base_end, u16(0x01), u8(0), false, u8(0), index);
    u64 target = resource_tail_field(cursor) - start;
    return ResourceTailCode(target + 4u64, base_end - start - 4u64, target);
}

// These records are the existing blink_run C layout, not program-owned data.
struct ProgramDatasetBinding { u32 handle; u32 offset; };

struct ProgramUniformWord { u32 tag; u64 bits; };

struct ProgramCallLayout {
    u32 frame;
    u32 datasets;
    u32 values;
    u32 textures;
    u64 capacity;
};

ProgramCallLayout program_call_layout(u32 datasets, u32 values, u32 textures) on cpu {
    // Four home slots and the fifth blink_run argument.
    u64 data_start = 40u64;
    u64 values_start = data_start + u64(datasets) * size_of<ProgramDatasetBinding>();
    u64 textures_start = values_start + u64(values) * size_of<ProgramUniformWord>();
    u64 end = textures_start + u64(textures) * 8u64;
    u64 frame = ((end + 7u64) / 16u64) * 16u64 + 8u64;
    u64 arguments = u64(datasets) * 2u64 + u64(values) + u64(textures);
    // Win64 memory displacements and PE relative code addresses are signed 32-bit.
    u64 capacity = 160u64 + u64(datasets) * 32u64 + u64(values) * 48u64 + u64(textures) * 16u64;
    if (frame + arguments * 8u64 + 8u64 > 2147483647u64 || capacity > 2147483647u64) {
        return ProgramCallLayout(0, 0, 0, 0, 0u64);
    }
    return ProgramCallLayout(u32(frame), u32(data_start), u32(values_start), u32(textures_start), capacity);
}

MoveLocation program_argument(u64 slot, u32 frame, bool float_register) on cpu {
    if (slot >= 4u64) { return resource_stack(u64(frame) + 8u64 + slot * 8u64); }
    if (float_register) { return MoveLocation(0u64, MOVE_XMM, u8(slot), NO_INDEX, u8(0)); }
    return move_gpr(argument_gpr(u8(slot)));
}

u64 resource_stack_address(u64 at, u8 register, u32 offset) on cpu {
    return encode_operand_instruction(at, u16(0x8d), u8(0), true, register, resource_stack(u64(offset)));
}

Span program_uniform(Span uniforms, usize index, Host ir) on cpu requires nonzero(ir.inspect) {
    return ir.inspect(node_at(uniforms, index, N_UNIFORM)).first;
}

extern "C" ProgramCallImage emit_program_call(ProgramCallInput input, ProgramCallHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.reserve) {
    usize values = 0u64;
    usize uniform = 0u64;
    while (uniform < input.uniforms.count) {
        values += program_uniform(input.uniforms, uniform, host.ir).count;
        uniform += 1u64;
    }
    if (input.datasets > 4294967295u64 || input.textures > 4294967295u64 || values > 4294967295u64) {
        return ProgramCallImage(ResourceCallCode(0u64, 0, 0), 0u64, 0u64, 0, ResourceCallStatus::NumberRange);
    }
    u32 datasets = u32(input.datasets);
    u32 textures = u32(input.textures);
    ProgramCallLayout layout = program_call_layout(datasets, u32(values), textures);
    if (layout.capacity == 0u64) {
        return ProgramCallImage(ResourceCallCode(0u64, 0, 0), 0u64, 0u64, 0, ResourceCallStatus::StackRange);
    }
    if (input.index > 4294967295u64) {
        return ProgramCallImage(ResourceCallCode(0u64, 0, 0), 0u64, 0u64, 0, ResourceCallStatus::NumberRange);
    }
    u32 program_index = u32(input.index);
    address output = host.reserve(host.code, layout.capacity);
    u64 start = address_bits(output);
    FrameEncoding prolog = allocate_frame(layout.frame, output);
    u64 cursor = start + prolog.length;

    // RCX already holds the Frame. Consume the other incoming registers before replacing them.
    u64 slot = 1u64;
    for (index in 0..datasets) {
        u64 field = u64(layout.datasets) + u64(index) * size_of<ProgramDatasetBinding>();
        cursor = copy_bits(cursor, resource_stack(field), program_argument(slot, layout.frame, false), 4);
        cursor = copy_bits(cursor, resource_stack(field + 4u64), program_argument(slot + 1u64, layout.frame, false), 4);
        slot += 2u64;
    }
    usize value = 0u64;
    uniform = 0u64;
    while (uniform < input.uniforms.count) {
        Span components = program_uniform(input.uniforms, uniform, host.ir);
        usize index = 0u64;
        while (index < components.count) {
            View component = host.ir.inspect(node_at(components, index, N_COMPONENT));
            BuiltinScalar tag = BuiltinScalar(u32(component.c));
            bool floating = tag == BuiltinScalar::F32 || tag == BuiltinScalar::F64;
            u64 field = u64(layout.values) + u64(value) * size_of<ProgramUniformWord>();
            MoveLocation source = program_argument(slot, layout.frame, floating);
            MoveLocation accumulator = move_gpr(u8(0));
            u32 width = u32(component.b);
            if (tag == BuiltinScalar::Bool) {
                cursor += read_scalar_move(accumulator, source, 4, false, true, unsafe_address(cursor));
            } else if (width < 4) {
                cursor = load_extended(cursor, u8(0), source, width, false);
            } else {
                cursor = copy_bits(cursor, accumulator, source, width);
            }
            cursor = store_immediate(cursor, resource_stack(field), u64(u32(tag)), 4);
            cursor = store_bits(cursor, resource_stack(field + 8u64), u8(0), 8);
            slot += 1u64;
            value += 1u64;
            index += 1u64;
        }
        uniform += 1u64;
    }
    for (index in 0..textures) {
        u64 field = u64(layout.textures) + u64(index) * 8u64;
        cursor = copy_bits(cursor, resource_stack(field), program_argument(slot, layout.frame, false), 8);
        slot += 1u64;
    }

    MoveLocation base = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
    cursor = load_bits(cursor, u8(2), base, false);
    u64 base_field = cursor - start - 4u64;
    if (program_index != 0) { cursor = integer_immediate(cursor, u8(0), u8(2), u64(program_index), false); }
    cursor = resource_stack_address(cursor, u8(8), layout.datasets);
    cursor = resource_stack_address(cursor, u8(9), layout.values);
    cursor = resource_stack_address(cursor, u8(0), layout.textures);
    cursor = store_bits(cursor, resource_stack(32u64), u8(0), 8);
    put_byte(cursor, u8(0xe8));
    u64 call_field = cursor + 1u64 - start;
    write_word(cursor + 1u64, 0);
    cursor += 5u64;
    ResourceCallCode body = finish_resource_call(output, cursor, layout.frame, prolog);
    return ProgramCallImage(body, base_field, call_field, layout.frame, ResourceCallStatus::Complete);
}

ResourceCallCode finish_resource_call(address output, u64 at, u32 frame, FrameEncoding prolog) on cpu {
    u64 cursor = at + release_frame(frame, unsafe_address(at));
    put_byte(cursor, u8(0xc3));
    u64 end = cursor + 1u64 - address_bits(output);
    u64 length = end;
    if (prolog.probe_field != 0u64) { length = append_stack_probe(output, end, prolog.probe_field); }
    return ResourceCallCode(length, u32(end), u32(prolog.length));
}

struct CompletionLayout {
    u32 frame;
    u64 capacity;
    u64 interval_bytes;
    ResourceCallStatus status;
};

CompletionField read_completion_field(address fields, u32 index) on cpu {
    return unsafe_position<CompletionField>(unsafe_address(address_bits(fields) + u64(index) * size_of<CompletionField>()));
}

CompletionLimit read_completion_limit(address limits, usize index) on cpu {
    return unsafe_position<CompletionLimit>(unsafe_address(address_bits(limits) + index * size_of<CompletionLimit>()));
}

CompletionInterval read_completion_interval(address intervals, usize index) on cpu {
    return unsafe_position<CompletionInterval>(unsafe_address(address_bits(intervals) + index * size_of<CompletionInterval>()));
}

CompletionLayout completion_layout(address fields, u32 count) on cpu {
    u64 max_limits = 0u64;
    u64 incoming = 32u64;
    u64 capacity = 160u64 + u64(count) * 160u64;
    u64 interval_bytes = 0u64;
    for (index in 0..count) {
        CompletionField field = read_completion_field(fields, index);
        u64 limits = u64(field.limits.count);
        u64 intervals = u64(field.intervals.count);
        if (limits > 4294967295u64 || intervals > 4294967295u64 || interval_bytes > 4294967295u64) {
            return CompletionLayout(0, 0u64, 0u64, ResourceCallStatus::NumberRange);
        }
        interval_bytes += intervals * size_of<CompletionInterval>();
        if (limits > max_limits) { max_limits = limits; }
        capacity += limits * 64u64;
        usize i = 0u64;
        while (i < field.limits.count) {
            usize parameter = read_completion_limit(field.limits.data, i).parameter;
            if (parameter > 4294967295u64) {
                return CompletionLayout(0, 0u64, 0u64, ResourceCallStatus::NumberRange);
            }
            u64 end = 32u64 + u64(parameter) * 8u64;
            if (end > incoming) { incoming = end; }
            i += 1u64;
        }
    }
    // Nine outgoing arguments occupy 72 bytes. Actual limit values follow.
    u64 end = 72u64 + max_limits * 4u64;
    u64 frame = ((end + 7u64) / 16u64) * 16u64 + 8u64;
    if (frame + incoming > 2147483647u64 || capacity > 2147483647u64) {
        return CompletionLayout(0, 0u64, 0u64, ResourceCallStatus::StackRange);
    }
    // A zero-interval call still receives an aligned address in the read-only section.
    if (interval_bytes == 0u64) { interval_bytes = 8u64; }
    return CompletionLayout(u32(frame), capacity, interval_bytes, ResourceCallStatus::Complete);
}

u64 completion_value(u64 at, u64 slot, u64 bits) on cpu {
    u64 cursor = move_immediate(at, u8(0), bits, true);
    return store_bits(cursor, resource_stack(slot), u8(0), 8);
}

u64 completion_limits(u64 at, u64 incoming, CompletionField field) on cpu {
    u64 cursor = register_instruction(at, u16(0x31), u8(0), false, u8(10), u8(10));
    MoveLocation output = MoveLocation(72u64, MOVE_MEMORY, u8(4), u8(10), u8(2));
    usize i = 0u64;
    while (i < field.limits.count) {
        CompletionLimit limit = read_completion_limit(field.limits.data, i);
        u64 input = incoming + 32u64 + u64(limit.parameter) * 8u64;
        cursor = load_bits(cursor, u8(0), resource_stack(input), false);

        u64 omit = 0u64;
        if (limit.distance == 0) {
            // Inclusive u32::MAX has no representable exclusive upper bound.
            cursor = integer_immediate(cursor, u8(0), u8(0), 1u64, false);
            omit = condition_field(cursor, u8(0x82));
            cursor = omit + 4u64;
        } else if (limit.distance > 1) {
            // Exclusive distance saturates at zero.
            cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(11), u8(11));
            cursor = integer_immediate(cursor, u8(5), u8(0), u64(limit.distance - 1), false);
            cursor = register_instruction(cursor, u16(0x420f), u8(0), false, u8(0), u8(11));
        }
        cursor = store_bits(cursor, output, u8(0), 4);
        cursor = integer_immediate(cursor, u8(0), u8(10), 1u64, false);
        if (omit != 0u64) { patch_relative(unsafe_address(omit), omit, cursor); }
        i += 1u64;
    }
    return cursor;
}

extern "C" CompletionImage emit_completion(address fields, u32 count, CompletionHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.relocate) {
    CompletionLayout layout = completion_layout(fields, count);
    if (layout.status != ResourceCallStatus::Complete) {
        return CompletionImage(ResourceCallCode(0u64, 0, 0), 0u64, 0, layout.status);
    }

    CompletionStorage storage = host.reserve(host.output, layout.capacity, layout.interval_bytes, count);
    address output = storage.code;
    u64 start = address_bits(output);
    FrameEncoding prolog = allocate_frame(layout.frame, output);
    u64 cursor = start + prolog.length;
    u64 incoming = u64(layout.frame);
    cursor = store_bits(cursor, resource_stack(incoming + 8u64), u8(1), 8);
    cursor = store_bits(cursor, resource_stack(incoming + 16u64), u8(2), 4);
    cursor = store_bits(cursor, resource_stack(incoming + 24u64), u8(8), 4);
    cursor = store_bits(cursor, resource_stack(incoming + 32u64), u8(9), 4);

    u64 interval_offset = 0u64;
    for (index in 0..count) {
        CompletionField field = read_completion_field(fields, index);
        cursor = completion_limits(cursor, incoming, field);
        cursor = completion_value(cursor, 32u64, u64(field.intervals.count));
        cursor = resource_stack_address(cursor, u8(0), 72);
        cursor = store_bits(cursor, resource_stack(40u64), u8(0), 8);
        cursor = store_bits(cursor, resource_stack(48u64), u8(10), 8);
        cursor = completion_value(cursor, 56u64, field.known_mask);
        cursor = completion_value(cursor, 64u64, field.known_value);
        cursor = load_bits(cursor, u8(1), resource_stack(incoming + 8u64), true);
        cursor = load_bits(cursor, u8(2), resource_stack(incoming + 16u64), false);
        cursor = load_bits(cursor, u8(8), resource_stack(incoming + 24u64), false);
        if (field.offset != 0) { cursor = integer_immediate(cursor, u8(0), u8(8), u64(field.offset), false); }
        MoveLocation address_slot = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
        cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(9), address_slot);
        u64 interval_field = cursor - start - 4u64;
        put_byte(cursor, u8(0xe8));
        u64 call_field = cursor + 1u64 - start;
        write_word(cursor + 1u64, 0);
        cursor += 5u64;
        host.relocate(host.output, interval_field, call_field, u32(interval_offset));
        usize i = 0u64;
        while (i < field.intervals.count) {
            CompletionInterval interval = read_completion_interval(field.intervals.data, i);
            u64 at = address_bits(storage.intervals) + interval_offset;
            write_word(at, u32(interval.lower));
            write_word(at + 4u64, u32(interval.lower >> 32));
            write_word(at + 8u64, u32(interval.upper));
            write_word(at + 12u64, u32(interval.upper >> 32));
            interval_offset += size_of<CompletionInterval>();
            i += 1u64;
        }
    }
    if (interval_offset == 0u64) {
        write_word(address_bits(storage.intervals), 0);
        write_word(address_bits(storage.intervals) + 4u64, 0);
    }
    ResourceCallCode code = finish_resource_call(output, cursor, layout.frame, prolog);
    return CompletionImage(code, layout.interval_bytes, layout.frame, ResourceCallStatus::Complete);
}

LibraryEntryCode library_call(address output, u64 at, u32 frame, FrameEncoding prolog, u64 host_slot) on cpu {
    let start=address_bits(output);
    let rip=MoveLocation(0u64,MOVE_IMMEDIATE,u8(0),NO_INDEX,u8(0));
    let loaded=encode_operand_instruction(at,u16(0x8d),u8(0),true,u8(0),rip);
    let call=store_bits(loaded,resource_stack(host_slot),u8(0),8);
    put_byte(call,u8(0xe8));
    write_word(call+1u64,0);
    let body=finish_resource_call(output,call+5u64,frame,prolog);
    return LibraryEntryCode(body.length,body.function_end,body.prolog,frame,call+1u64-start,loaded-start-4u64);
}

extern "C" LibraryCreateCode library_create_code(u32 has_cpu, u32 has_gpu, u32 has_factories, address output) on cpu {
    u64 start = address_bits(output);
    u32 frame = 72;
    FrameEncoding prolog = allocate_frame(frame, output);
    u64 cursor = start + prolog.length;
    // Keep the host's out/error/capacity before reusing RDX, R8 and R9.
    cursor = store_bits(cursor, resource_stack(40u64), u8(2), 8);
    cursor = store_bits(cursor, resource_stack(48u64), u8(8), 8);
    cursor = store_bits(cursor, resource_stack(56u64), u8(9), 8);

    MoveLocation rip = MoveLocation(0u64, MOVE_IMMEDIATE, u8(0), NO_INDEX, u8(0));
    u64 cpu = 0u64;
    u64 gpu = 0u64;
    u64 factories = 0u64;
    u64 count = 0u64;
    if (has_cpu != 0) {
        cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(2), rip);
        cpu = cursor - start - 4u64;
    } else {
        cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(2), u8(2));
    }
    if (has_gpu != 0) {
        cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(8), rip);
        gpu = cursor - start - 4u64;
    } else {
        cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(8), u8(8));
    }
    if (has_factories != 0) {
        cursor = encode_operand_instruction(cursor, u16(0x8d), u8(0), true, u8(9), rip);
        factories = cursor - start - 4u64;
        cursor = load_bits(cursor, u8(0), rip, true);
        count = cursor - start - 4u64;
    } else {
        cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(9), u8(9));
        cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(0), u8(0));
    }
    cursor = store_bits(cursor, resource_stack(32u64), u8(0), 8);
    return LibraryCreateCode(library_call(output, cursor, frame, prolog, 64u64), cpu, gpu, factories, count);
}

struct LibraryBuffer { address data; u32 count; };

extern "C" LibraryRunLayout library_run_layout(u32 datasets, u32 dataset_addresses, u32 uniforms) on cpu {
    // Home slots and two stack arguments, followed by the borrowed arrays.
    u64 uniform_start = 48u64 + u64(datasets) * size_of<LibraryBuffer>();
    u64 end = uniform_start + u64(uniforms) * 8u64;
    u64 frame = ((end + 7u64) / 16u64) * 16u64 + 8u64;
    u64 arguments = 3u64 + u64(datasets) + u64(dataset_addresses) + u64(uniforms);
    u64 capacity = 160u64 + u64(datasets) * 32u64 + u64(uniforms) * 16u64;
    if (frame + arguments * 8u64 > 2147483647u64 || capacity > 2147483647u64) {
        return LibraryRunLayout(0, 0, 0u64);
    }
    return LibraryRunLayout(u32(frame), u32(uniform_start), capacity);
}

extern "C" LibraryEntryCode library_run_code(LibraryRunLayout layout, address dataset_addresses,
    u32 datasets, u32 uniforms, address output) on cpu {
    u64 start = address_bits(output);
    FrameEncoding prolog = allocate_frame(layout.frame, output);
    u64 cursor = start + prolog.length;
    u64 slot = 1u64;
    for (index in 0..datasets) {
        u64 offset = 48u64 + u64(index) * size_of<LibraryBuffer>();
        u8 has_address = unsafe_position<u8>(unsafe_address(address_bits(dataset_addresses) + u64(index)));
        if (has_address != u8(0)) {
            cursor = copy_bits(cursor, resource_stack(offset), program_argument(slot, layout.frame, false), 8);
            slot += 1u64;
        } else {
            cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(0), u8(0));
            cursor = store_bits(cursor, resource_stack(offset), u8(0), 8);
        }
        cursor = copy_bits(cursor, resource_stack(offset + 8u64), program_argument(slot, layout.frame, false), 4);
        slot += 1u64;
    }
    for (index in 0..uniforms) {
        u64 offset = u64(layout.uniforms) + u64(index) * 8u64;
        cursor = copy_bits(cursor, resource_stack(offset), program_argument(slot, layout.frame, false), 8);
        slot += 1u64;
    }
    cursor = copy_bits(cursor, resource_stack(32u64), program_argument(slot + 1u64, layout.frame, false), 8);
    cursor = copy_bits(cursor, move_gpr(u8(9)), program_argument(slot, layout.frame, false), 8);
    cursor = resource_stack_address(cursor, u8(2), 48);
    cursor = resource_stack_address(cursor, u8(8), layout.uniforms);
    return library_call(output, cursor, layout.frame, prolog, 40u64);
}

extern "C" LibraryDestroyCode library_destroy_code(address output) on cpu {
    let start=address_bits(output);
    let rip=MoveLocation(0u64,MOVE_IMMEDIATE,u8(0),NO_INDEX,u8(0));
    let loaded=encode_operand_instruction(start,u16(0x8d),u8(0),true,u8(2),rip);
    let call=resource_tail_field(loaded)-start;
    return LibraryDestroyCode(call+4u64,call,loaded-start-4u64);
}

MoveLocation output_stack(u64 offset) on cpu {
    return MoveLocation(offset, MOVE_MEMORY, u8(4), NO_INDEX, u8(0));
}

u64 output_address(u64 at, u8 register, u64 offset) on cpu {
    return encode_operand_instruction(at, u16(0x8d), u8(0), true, register, output_stack(offset));
}

void patch_output_jump(u64 field, u64 target) on cpu {
    patch_relative(unsafe_address(field), field, target);
}

extern "C" PrintEncoding print_helper(u32 scalar_code, address output, address unwind) on cpu {
    ScalarEncoding scalar = scalar_encoding(scalar_code);
    u64 start = address_bits(output);
    bool signed = scalar.kind == ScalarKind::Signed;
    bool wide = scalar.width == 64;
    bool floating = scalar.kind == ScalarKind::Float;
    u32 frame = floating ? 120 : (signed ? 80 : 88);
    u64 cursor = start;
    cursor += stack_register(u8(3), false, unsafe_address(cursor)); // RBX
    Operation rbx = Operation(u8(cursor - start), u8(3), u16(0), 0);
    cursor += stack_register(u8(6), false, unsafe_address(cursor)); // RSI
    Operation rsi = Operation(u8(cursor - start), u8(6), u16(0), 0);
    Operation rdi = Operation(u8(0), u8(7), u16(0), 0);
    if (signed) {
        cursor += stack_register(u8(7), false, unsafe_address(cursor));
        rdi.offset = u8(cursor - start);
    }
    cursor = register_instruction(cursor, u16(0x83), u8(0), true, u8(5), u8(4));
    put_byte(cursor, u8(frame));
    cursor += 1u64;
    u8 prolog = u8(cursor - start);
    Operation allocation = Operation(prolog, u8(0), u16(1), frame);
    array<Operation,4> operations = array<Operation,4>(rbx, rsi, signed ? rdi : allocation, allocation);
    u64 unwind_length = unwind_write(address_of(operations), signed ? 4u64 : 3u64, prolog, unwind);

    u64 locale_failure = 0u64;
    u64 format_failure = 0u64;
    u32 create = 0;
    u32 format = 0;
    u32 destroy = 0;
    if (floating) {
        // The print intrinsic passes the original bits in RCX. C's %g receives a double.
        cursor = register_instruction(cursor, u16(0x6e0f), u8(0x66), wide, u8(0), u8(1));
        if (!wide) {
            cursor = register_instruction(cursor, u16(0x5a0f), u8(0xf3), false, u8(0), u8(0));
        }
        cursor = encode_operand_instruction(cursor, u16(0x110f), u8(0xf2), false, u8(0), output_stack(56u64));
        cursor = store_immediate(cursor, output_stack(64u64), 67u64, 2); // "C"
        // "%.17g\n" or "%.9g\n", followed by NUL.
        cursor = store_immediate(cursor, output_stack(72u64), wide ? 0x37312e25u64 : 0x67392e25u64, 4);
        cursor = store_immediate(cursor, output_stack(76u64), wide ? 0x0a67u64 : 10u64, 4);
        cursor = move_immediate(cursor, u8(1), 4u64, false); // LC_NUMERIC
        cursor = output_address(cursor, u8(2), 64u64);
        SymbolEncoding call = import_transfer(false, unsafe_address(cursor));
        create = u32(cursor - start + call.field);
        cursor += call.length;
        cursor = register_instruction(cursor, u16(0x85), u8(0), true, u8(0), u8(0));
        locale_failure = condition_field(cursor, u8(0x84));
        cursor = store_bits(locale_failure + 4u64, move_gpr(u8(6)), u8(0), 8);
        cursor = move_immediate(cursor, u8(1), 2u64, false);
        cursor = output_address(cursor, u8(2), 80u64);
        cursor = move_immediate(cursor, u8(8), 32u64, false);
        cursor = output_address(cursor, u8(9), 72u64);
        cursor = store_bits(cursor, output_stack(32u64), u8(6), 8);
        cursor = output_address(cursor, u8(0), 56u64);
        cursor = store_bits(cursor, output_stack(40u64), u8(0), 8);
        call = import_transfer(false, unsafe_address(cursor));
        format = u32(cursor - start + call.field);
        cursor += call.length;
        cursor = store_bits(cursor, move_gpr(u8(3)), u8(0), 4);
        cursor = store_bits(cursor, move_gpr(u8(1)), u8(6), 8);
        call = import_transfer(false, unsafe_address(cursor));
        destroy = u32(cursor - start + call.field);
        cursor += call.length;
        cursor = register_instruction(cursor, u16(0x85), u8(0), false, u8(3), u8(3));
        format_failure = condition_field(cursor, u8(0x88));
        cursor = output_address(format_failure + 4u64, u8(6), 80u64);
    } else if (scalar.kind == ScalarKind::Boolean) {
        cursor = register_instruction(cursor, u16(0x85), u8(0), false, u8(1), u8(1));
        u64 no = condition_field(cursor, u8(0x84));
        cursor = store_immediate(no + 4u64, output_stack(48u64), 0x65757274u64, 4); // "true"
        cursor = store_immediate(cursor, output_stack(52u64), 10u64, 1);
        cursor = move_immediate(cursor, u8(3), 5u64, false);
        u64 end = jump_field(cursor);
        patch_output_jump(no, end + 4u64);
        cursor = store_immediate(end + 4u64, output_stack(48u64), 0x736c6166u64, 4); // "fals"
        cursor = store_immediate(cursor, output_stack(52u64), 0x0a65u64, 2);
        cursor = move_immediate(cursor, u8(3), 6u64, false);
        patch_output_jump(end, cursor);
        cursor = output_address(cursor, u8(6), 48u64);
    } else {
        u32 width = wide ? 8 : 4;
        cursor = store_bits(cursor, move_gpr(u8(0)), u8(1), width);
        if (signed) {
            cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(7), u8(7));
            cursor = register_instruction(cursor, u16(0x85), u8(0), wide, u8(0), u8(0));
            u64 positive = condition_field(cursor, u8(0x89));
            cursor = register_instruction(positive + 4u64, u16(0xf7), u8(0), wide, u8(3), u8(0));
            cursor = move_immediate(cursor, u8(7), 1u64, false);
            patch_output_jump(positive, cursor);
        }
        MoveLocation digit = MoveLocation(0u64, MOVE_MEMORY, u8(6), NO_INDEX, u8(0));
        cursor = output_address(cursor, u8(6), wide ? 72u64 : 64u64);
        cursor = store_immediate(cursor, digit, 10u64, 1);
        cursor = move_immediate(cursor, u8(3), 1u64, false);
        cursor = move_immediate(cursor, u8(1), 10u64, false);
        // Convert the unsigned magnitude backwards into the existing stack buffer.
        u64 begin = cursor;
        cursor = register_instruction(cursor, u16(0x31), u8(0), false, u8(2), u8(2));
        cursor = register_instruction(cursor, u16(0xf7), u8(0), wide, u8(6), u8(1));
        cursor = register_instruction(cursor, u16(0x80), u8(0), false, u8(0), u8(2));
        put_byte(cursor, u8(48));
        cursor = register_instruction(cursor + 1u64, u16(0xff), u8(0), true, u8(1), u8(6));
        // MOV [RSI],DL. No REX prefix is needed for DL.
        put_byte(cursor, u8(0x88));
        put_byte(cursor + 1u64, u8(0x16));
        cursor = register_instruction(cursor + 2u64, u16(0xff), u8(0), false, u8(0), u8(3));
        cursor = register_instruction(cursor, u16(0x85), u8(0), wide, u8(0), u8(0));
        u64 back = condition_field(cursor, u8(0x85));
        patch_output_jump(back, begin);
        cursor = back + 4u64;
        if (signed) {
            cursor = register_instruction(cursor, u16(0x85), u8(0), false, u8(7), u8(7));
            u64 positive = condition_field(cursor, u8(0x84));
            cursor = register_instruction(positive + 4u64, u16(0xff), u8(0), true, u8(1), u8(6));
            cursor = store_immediate(cursor, digit, 45u64, 1);
            cursor = register_instruction(cursor, u16(0xff), u8(0), false, u8(0), u8(3));
            patch_output_jump(positive, cursor);
        }
    }

    cursor = move_immediate(cursor, u8(1), 0xfffffff5u64, false); // STD_OUTPUT_HANDLE
    SymbolEncoding call = import_transfer(false, unsafe_address(cursor));
    u32 handle = u32(cursor - start + call.field);
    cursor += call.length;
    cursor = store_bits(cursor, move_gpr(u8(1)), u8(0), 8);
    cursor = store_bits(cursor, move_gpr(u8(2)), u8(6), 8);
    cursor = store_bits(cursor, move_gpr(u8(8)), u8(3), 4);
    cursor = output_address(cursor, u8(9), 44u64);
    cursor = encode_operand_instruction(cursor, u16(0xc7), u8(0), true, u8(0), output_stack(32u64));
    write_word(cursor, 0); // lpOverlapped
    cursor += 4u64;
    call = import_transfer(false, unsafe_address(cursor));
    u32 write = u32(cursor - start + call.field);
    cursor += call.length;
    cursor = register_instruction(cursor, u16(0x85), u8(0), false, u8(0), u8(0));
    u64 write_failure = condition_field(cursor, u8(0x84));
    cursor = encode_operand_instruction(write_failure + 4u64, u16(0x39), u8(0), false, u8(3), output_stack(44u64));
    // SETE AL; MOVZX EAX,AL.
    put_byte(cursor, u8(0x0f));
    put_byte(cursor + 1u64, u8(0x94));
    put_byte(cursor + 2u64, u8(0xc0));
    put_byte(cursor + 3u64, u8(0x0f));
    put_byte(cursor + 4u64, u8(0xb6));
    put_byte(cursor + 5u64, u8(0xc0));
    u64 finish = jump_field(cursor + 6u64);
    u64 failure = finish + 4u64;
    if (floating) {
        patch_output_jump(locale_failure, failure);
        patch_output_jump(format_failure, failure);
    }
    patch_output_jump(write_failure, failure);
    cursor = register_instruction(failure, u16(0x31), u8(0), false, u8(0), u8(0));
    patch_output_jump(finish, cursor);
    cursor = register_instruction(cursor, u16(0x83), u8(0), true, u8(0), u8(4));
    put_byte(cursor, u8(frame));
    cursor += 1u64;
    if (signed) { cursor += stack_register(u8(7), true, unsafe_address(cursor)); }
    cursor += stack_register(u8(6), true, unsafe_address(cursor));
    cursor += stack_register(u8(3), true, unsafe_address(cursor));
    put_byte(cursor, u8(0xc3));
    return PrintEncoding(u32(cursor + 1u64 - start), u32(unwind_length),
        frame + (signed ? 24 : 16), create, format, destroy, handle, write);
}
