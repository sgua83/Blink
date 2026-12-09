module codec.type_layout;
import codec.ir_dataflow;
import codec.scalar_ranges;
import blink.windows.native_error;
import blink.windows.native_rows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
const u32 LAYOUT_HEAP_EXCEPTIONS = 4;

address layout_heap_resize(address current, usize bytes) on cpu {
    handle heap = GetProcessHeap();
    return current == address()
        ? HeapAlloc(heap, LAYOUT_HEAP_EXCEPTIONS, bytes)
        : HeapReAlloc(heap, LAYOUT_HEAP_EXCEPTIONS, current, bytes);
}

void layout_heap_release(address data) on cpu {
    if (data != address()) { HeapFree(GetProcessHeap(), 0, data); }
}

extern "C" u32 mip_level_count(MipExtent base) on cpu {
    u32 side = max(base.width, max(base.height, base.depth));
    u32 levels = 0;
    while (side != 0) {
        side = side >> 1;
        levels += 1;
    }
    return levels;
}

extern "C" MipExtent mip_extent(MipExtent base, u32 level) on cpu {
    return MipExtent(max(base.width >> level, 1), max(base.height >> level, 1),
        max(base.depth >> level, 1));
}

extern "C" u64 staged_image_mips(MipExtent base, u32 levels, u64 texel_bytes, u32 alignment,
    address context, cfn<void,address,u32,StagedImageMip> record) on cpu
    requires nonzero(alignment) requires nonzero(record) {
    u64 end = 0u64;
    for (level in 0..levels) {
        MipExtent extent = mip_extent(base, level);
        u64 bytes = u64(extent.width) * u64(extent.height) * u64(extent.depth) * texel_bytes;
        u64 offset = round_size(end, alignment);
        record(context, level, StagedImageMip(extent, offset, bytes));
        end = offset + bytes;
    }
    return end;
}

extern "C" ImageRowsStatus image_rows_status(u64 first, u32 width, u32 height, u32 row_stride, u32 count) on cpu {
    if (row_stride < width) { return ImageRowsStatus::RowStride; }
    u64 length = u64(height - 1) * u64(row_stride) + u64(width);
    if (first > u64(count) || length > u64(count) - first) { return ImageRowsStatus::Range; }
    return ImageRowsStatus::Valid;
}

extern "C" void image_page_regions(ImagePageSource source, address context,
    cfn<void,address,ImagePageRegion> record) on cpu
    requires nonzero(source.page_records) requires nonzero(source.row_stride) requires nonzero(record) {
    u64 count = u64(source.count);
    u64 page_records = u64(source.page_records);
    // A valid copy only reaches page indices below the total nonempty record count.
    u64 previous_page = count;
    u32 row = 0;
    u32 column = 0;
    while (row < source.height) {
        u64 pixel = source.first + u64(row) * u64(source.row_stride) + u64(column);
        u64 page = pixel / page_records;
        u64 page_start = page * page_records;
        u64 offset = pixel - page_start;
        u64 available = min(page_records, count - page_start) - offset;
        u32 width = u32(min(u64(source.width - column), available));
        u32 rows = 1;
        if (column == 0 && width == source.width) {
            u64 whole_rows = (available - u64(width)) / u64(source.row_stride) + 1u64;
            rows = u32(min(u64(source.height - row), whole_rows));
        }
        record(context, ImagePageRegion(offset * u64(source.texel_bytes), u32(page),
            page != previous_page ? 1 : 0, rows > 1 ? source.row_stride : 0, column, row, width, rows));
        previous_page = page;
        column += width;
        if (column == source.width) {
            column = 0;
            row += rows;
        }
    }
}

extern "C" void describe_cpu_textures(usize count, CpuTextureSource source, address descriptions, address levels)
    on cpu requires nonzero(source.shape) requires nonzero(source.mip) {
    usize level_index = 0u64;
    usize texture = 0u64;
    while (texture < count) {
        CpuTextureShape shape = source.shape(source.context, texture);
        address first_mip = unsafe_address(address_bits(levels) + level_index * size_of<CpuTextureLevel>());
        for (mip in 0..shape.levels) {
            address slot = unsafe_address(address_bits(levels) + level_index * size_of<CpuTextureLevel>());
            unsafe_position<CpuTextureLevel>(slot) = source.mip(source.context, texture, mip);
            level_index += 1u64;
        }
        u32 bits = shape.repeat_u | (shape.repeat_v << 1) | (shape.repeat_w << 2);
        address output = unsafe_address(address_bits(descriptions) + texture * size_of<CpuTextureDescription>());
        unsafe_position<CpuTextureDescription>(output) = CpuTextureDescription(shape.levels, bits, first_mip, shape.format);
        texture += 1u64;
    }
}

extern "C" u64 tile_scratch_bytes(u32 width, Span code, Span registers, Host host) on cpu
    requires nonzero(host.inspect) {
    u32 lane_bytes = 0;
    usize at = 0u64;
    while (at < code.count) {
        View instruction = host.inspect(Node(span_item(code, at), N_INSTRUCTION));
        if (instruction.tag == OP_TILE_COLLECTIVE) {
            u32 bytes = 0;
            usize index = 0u64;
            while (index < instruction.first.count) {
                u32 scalar = register_scalar(registers, span_word(instruction.first, index), host);
                u32 field = ((scalar_storage_bits(scalar) / 8 + 3) / 4) * 4;
                bytes = u32(instruction.b) == u32(CollectiveOperation::Sum) ? max(bytes, field) : bytes + field;
                index += 1u64;
            }
            lane_bytes = max(lane_bytes, bytes);
        }
        at += 1u64;
    }
    u64 lanes = 1u64;
    while (lanes < u64(width)) { lanes *= 2u64; }
    return lanes * u64(lane_bytes);
}

extern "C" VectorLayout vector(u32 scalar_size, u32 scalar_alignment, u64 count) on cpu {
    u32 lanes = count == 2 ? 2 : 4;
    return VectorLayout(u64(scalar_size) * count, scalar_alignment * lanes);
}

u64 round_size(u64 size, u32 alignment) on cpu requires nonzero(alignment) {
    u64 remainder = size % u64(alignment);
    if (remainder == 0) {
        return size;
    }
    return size + u64(alignment) - remainder;
}

extern "C" u64 natural_size(u32 size, u32 alignment) on cpu requires nonzero(alignment) {
    return round_size(u64(size), alignment);
}

extern "C" FieldPlacement place(u32 size, u32 alignment, u32 field_size, u32 field_alignment)
    on cpu requires nonzero(field_alignment) {
    u64 offset = natural_size(size, field_alignment);
    u32 record_alignment = alignment;
    if (field_alignment > alignment) {
        record_alignment = field_alignment;
    }
    return FieldPlacement(offset, offset + u64(field_size), record_alignment);
}

extern "C" bool accepts_stride(u32 size, u32 alignment, u32 stride)
    on cpu requires nonzero(alignment) {
    return stride >= size && stride % alignment == 0;
}

extern "C" ArrayLayout fixed_array(u32 element_size, u32 alignment, u32 count)
    on cpu requires nonzero(alignment) {
    u64 stride = natural_size(element_size, alignment);
    return ArrayLayout(stride * u64(count), stride);
}

extern "C" VariantLayout tagged_variant(u32 payload_size, u32 payload_alignment) on cpu {
    u32 alignment = 4;
    if (payload_alignment > alignment) {
        alignment = payload_alignment;
    }
    return VariantLayout(u64(alignment) + natural_size(payload_size, alignment), alignment);
}

extern "C" u64 task_wait_size(u32 size, u32 alignment, usize sources) on cpu requires nonzero(alignment) {
    if (sources == 0u64) { return u64(size); }
    return round_size(u64(size) + sources * size_of<u32>(), alignment);
}

extern "C" FieldPlacement task_completion(u32 size, u32 payload_alignment, u32 header_size, u32 header_alignment)
    on cpu requires nonzero(header_alignment) {
    u32 alignment = header_alignment;
    if (payload_alignment > alignment) { alignment = payload_alignment; }
    u64 offset = natural_size(header_size, alignment);
    return FieldPlacement(offset, round_size(offset + u64(size), alignment), alignment);
}

extern "C" u32 contains(address value, Property property, TypeHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) {
    TypeNode node=host.inspect(value);
    bool task=node.task!=0;
    bool owner=task || node.cleanup!=0;
    if ((property==Property::Dataset && node.dataset!=0)
        || (property==Property::Resources && (owner || node.dataset!=0))
        || (property==Property::Arrays && node.array!=0)
        || (property==Property::Views && node.view!=0)
        || (property==Property::Borrows && (task || node.address!=0 || node.view!=0))
        || (property==Property::Task && task)) {
        return 1;
    }
    usize i=0u64;
    while (i<node.variants) {
        if (contains(host.child(value,Child::Variant,i),property,host)!=0) { return 1; }
        i+=1u64;
    }
    if (node.array!=0 && node.count!=0
        && contains(host.child(value,Child::Array,0u64),property,host)!=0) { return 1; }
    i=0u64;
    while (i<node.fields) {
        if (contains(host.child(value,Child::Field,i),property,host)!=0) { return 1; }
        i+=1u64;
    }
    return 0;
}

u32 numeric_node(address value,NumericNode node,NumericHost host) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.inspect) requires nonzero(host.scalar) {
    if(node.function!=0){return 0;}
    BuiltinType name=recognize(node.name,u64(node.length));
    if(name.kind==BuiltinKind::Handle||name.kind==BuiltinKind::Address){return 0;}
    if(node.enumeration!=0||node.variants!=0u64||node.view!=0||node.array!=0
        ||node.fields!=0u64||node.components==0u64){return 0;}
    usize index=0u64;
    while(index<node.components){
        if(host.scalar(value,index)==u32(BuiltinScalar::Bool)){return 0;}
        index+=1u64;
    }
    return contains(value,Property::Resources,host.types)==0 ? 1 : 0;
}

extern "C" u32 numeric(address value,NumericHost host) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.inspect) requires nonzero(host.scalar) {
    return numeric_node(value,host.inspect(value),host);
}

extern "C" IndexedType indexed_type(address value,NumericHost host) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.inspect) requires nonzero(host.scalar) {
    NumericNode node=host.inspect(value);
    if(node.array!=0){
        TypeNode array=host.types.inspect(value);
        return IndexedType(host.types.child(value,Child::Array,0u64),array.count,IndexedKind::Array);
    }
    if(node.components>1u64 && numeric_node(value,node,host)!=0){
        return IndexedType(address(),u32(node.components),IndexedKind::Vector);
    }
    return IndexedType(address(),0,IndexedKind::None);
}

struct TaskOwnerFlags { Text markers; usize stride; };

bool emit_task_owner(address value, u32 base, TaskOwnerFlags flags, inout usize index,
    address context, cfn<void,address,u32,address> emit) on cpu requires nonzero(emit) {
    if (flags.markers.bytes != address()) {
        if (index >= flags.markers.length) { return false; }
        let ready = path_byte(flags.markers, index) != 0;
        index += flags.stride;
        if (!ready) { return true; }
    }
    emit(context, base, value);
    return true;
}

bool walk_task_output_owners(address value, u32 base, FieldHost host, TaskOwnerFlags flags,
    inout usize index, address context, cfn<void,address,u32,address> emit) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.part) requires nonzero(emit) {
    TypeNode node=host.types.inspect(value);
    if (node.task!=0 || node.cleanup!=0 || node.dataset!=0) {
        return emit_task_owner(value,base,flags,index,context,emit);
    }
    if (node.variants!=0u64) {
        if (contains(value,Property::Resources,host.types)==0) { return true; }
        return emit_task_owner(value,base,flags,index,context,emit);
    }
    if (node.array!=0) {
        if (node.count==0) { return true; }
        address element=host.types.child(value,Child::Array,0u64);
        if (contains(element,Property::Resources,host.types)==0) { return true; }
    }
    usize count=node.array!=0 ? usize(node.count) : node.fields;
    usize i=0u64;
    while (i<count) {
        TypePart part=host.part(value,i);
        if (!walk_task_output_owners(part.value,base+part.offset,host,flags,index,context,emit)) { return false; }
        i+=1u64;
    }
    return true;
}

extern "C" void task_output_owners(address value, u32 base, FieldHost host, address context,
    cfn<void,address,u32,address> emit) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.part) requires nonzero(emit) {
    usize index = 0u64;
    walk_task_output_owners(value,base,host,TaskOwnerFlags(Text(address(),0u64),0u64),index,context,emit);
}

u8 path_byte(Text text, usize index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(text.bytes)+u64(index)));
}
bool same_name(Text a, Text b) on cpu {
    if (a.length!=b.length) { return false; }
    usize i=0u64;
    while (i<a.length) {
        if (path_byte(a,i)!=path_byte(b,i)) { return false; }
        i+=1u64;
    }
    return true;
}
PathEntry named_entry(address value, Text name, Child kind, usize count,
    cfn<PathEntry,address,Child,usize> ensures memory(read) entry) on cpu requires nonzero(entry) {
    usize index=0u64;
    while (index<count) {
        PathEntry candidate=entry(value,kind,index);
        if (same_name(name,candidate.name)) { return candidate; }
        index+=1u64;
    }
    return PathEntry(Text(address(),0u64),TypePart(address(),0),0);
}

extern "C" TypePart field(address value, Text path, address words, usize word_count,
    u32 active, PathHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.part)
    requires nonzero(host.entry) requires nonzero(host.tag) {
    TypePart missing=TypePart(unsafe_address(0u64),0);
    address current=value;
    u32 offset=0;
    usize begin=0u64;
    while (true) {
        usize end=begin;
        while (end<path.length && path_byte(path,end)!=46) { end+=1u64; }
        usize split=begin;
        while (split<end && path_byte(path,split)!=91) { split+=1u64; }
        if (split!=begin) {
            Text name=Text(unsafe_address(address_bits(path.bytes)+u64(begin)),split-begin);
            TypeNode node=host.fields.types.inspect(current);
            bool variant=node.variants!=0u64;
            usize count=variant ? node.variants : node.fields;
            PathEntry selected=named_entry(current,name,variant ? Child::Variant : Child::Field,count,host.entry);
            if (address_bits(selected.part.value)==0u64) { return missing; }
            if (variant && active!=0) {
                usize at=usize(offset/4);
                if (at>=word_count) { return missing; }
                u32 bits=unsafe_position<u32>(unsafe_address(address_bits(words)+u64(at)*4u64));
                if (host.tag(current,bits)!=selected.discriminant) { return missing; }
            }
            offset+=selected.part.offset;
            current=selected.part.value;
        } else if (split==end) { return missing; }
        usize cursor=split;
        while (cursor<end) {
            if (path_byte(path,cursor)!=91) { return missing; }
            usize close=cursor+1u64;
            while (close<end && path_byte(path,close)!=93) { close+=1u64; }
            if (close==end) { return missing; }
            ParsedNumber number=decimal_number(unsafe_address(address_bits(path.bytes)+u64(cursor)+1u64),u64(close-cursor-1u64),4294967295u64);
            if (number.error!=NumberError::None) { return missing; }
            TypeNode node=host.fields.types.inspect(current);
            if (node.array==0 || number.value>=u64(node.count)) { return missing; }
            TypePart part=host.fields.part(current,usize(number.value));
            offset+=part.offset;
            current=part.value;
            cursor=close+1u64;
        }
        if (end==path.length) { break; }
        begin=end+1u64;
    }
    return TypePart(current,offset);
}


extern "C" void linear_positions(u32 base, u32 stride, u64 count, address context,
    cfn<void,address,u64,u32> emit) on cpu requires nonzero(emit) {
    u64 index = 0u64;
    while (index < count) {
        emit(context, index, base + u32(index) * stride);
        index += 1u64;
    }
}

void store_label<const N:u32 in {2,3,4,5,6,7}>(address data, read array<u8,N> name) on cpu {
    for (index in 0..N) {
        unsafe_position<u8>(unsafe_address(address_bits(data) + u64(index))) = name[index];
    }
}

usize scalar_label(address data, BuiltinScalar scalar) on cpu {
    if (scalar == BuiltinScalar::F32) { store_label(data, "f32"); return 3u64; }
    if (scalar == BuiltinScalar::U32) { store_label(data, "u32"); return 3u64; }
    if (scalar == BuiltinScalar::I32) { store_label(data, "i32"); return 3u64; }
    if (scalar == BuiltinScalar::Bool) { store_label(data, "bool"); return 4u64; }
    if (scalar == BuiltinScalar::U64) { store_label(data, "u64"); return 3u64; }
    if (scalar == BuiltinScalar::I64) { store_label(data, "i64"); return 3u64; }
    if (scalar == BuiltinScalar::F64) { store_label(data, "f64"); return 3u64; }
    if (scalar == BuiltinScalar::U8) { store_label(data, "u8"); return 2u64; }
    if (scalar == BuiltinScalar::I8) { store_label(data, "i8"); return 2u64; }
    if (scalar == BuiltinScalar::U16) { store_label(data, "u16"); return 3u64; }
    store_label(data, "i16");
    return 3u64;
}

usize label_number(address data, usize index, usize value) on cpu {
    array<u8,20> digits = array<u8,20>(u8(0));
    u32 first = 20;
    usize pending = value;
    usize output = index;
    while (true) {
        first -= 1;
        unsafe_position<u8>(unsafe_address(address_bits(address_of(digits[0])) + u64(first))) =
            u8(48u64 + pending % 10u64);
        pending /= 10u64;
        if (pending == 0u64) { break; }
    }
    for (byte in first..20) {
        unsafe_position<u8>(unsafe_address(address_bits(data) + output)) = digits[byte];
        output += 1u64;
    }
    return output;
}

usize vector_label(address data, BuiltinScalar scalar, usize count) on cpu {
    if (count == 1u64) { return scalar_label(data, scalar); }
    usize prefix;
    if (scalar == BuiltinScalar::F32) {
        store_label(data, "float");
        prefix = 5u64;
    } else if (scalar == BuiltinScalar::U32) {
        store_label(data, "uint");
        prefix = 4u64;
    } else if (scalar == BuiltinScalar::I32) {
        store_label(data, "int");
        prefix = 3u64;
    } else if (scalar == BuiltinScalar::Bool) {
        store_label(data, "bool");
        prefix = 4u64;
    } else {
        prefix = scalar_label(data, scalar);
        unsafe_position<u8>(unsafe_address(address_bits(data) + prefix)) = u8(120);
        prefix += 1u64;
    }
    return label_number(data, prefix, count);
}

VectorLayout lane_layout(BuiltinScalar scalar, usize count) on cpu {
    u32 bytes = scalar_storage_bits(u32(scalar)) / 8;
    return count == 1u64 ? VectorLayout(u64(bytes), bytes) : vector(bytes, bytes, count);
}

void emit_numeric(address value, Text name, BuiltinScalar scalar, usize count, ValueLayoutSink sink) on cpu
    requires nonzero(sink.begin) requires nonzero(sink.scalar) {
    VectorLayout shape = lane_layout(scalar, count);
    sink.begin(value, name, u32(shape.size), shape.alignment);
    u32 bytes = scalar_storage_bits(u32(scalar)) / 8;
    usize index = 0u64;
    while (index < count) {
        sink.scalar(value, scalar, u32(index) * bytes);
        index += 1u64;
    }
}

void emit_vector(address value, BuiltinScalar scalar, usize count, ValueLayoutSink sink) on cpu
    requires nonzero(sink.begin) requires nonzero(sink.scalar) {
    array<u8,32> label = array<u8,32>(u8(0));
    address name = address_of(label[0]);
    emit_numeric(value, Text(name, vector_label(name, scalar, count)), scalar, count, sink);
}

void emit_matrix(address value, usize rows, usize columns, ValueLayoutSink sink) on cpu
    requires nonzero(sink.begin) requires nonzero(sink.scalar) requires nonzero(sink.field)
    requires nonzero(sink.finish) {
    array<u8,48> label = array<u8,48>(u8(0));
    address name = address_of(label[0]);
    store_label(name, "float");
    usize separator = label_number(name, 5u64, rows);
    unsafe_position<u8>(unsafe_address(address_bits(name) + separator)) = u8(120);
    usize length = label_number(name, separator + 1u64, columns);
    VectorLayout row = lane_layout(BuiltinScalar::F32, columns);
    u32 alignment = columns == 1u64 ? 4 : (columns == 2u64 ? 8 : 16);
    ArrayLayout layout = fixed_array(u32(row.size), alignment, u32(rows));
    sink.begin(value, Text(name, length), u32(layout.size), row.alignment);
    usize index = 0u64;
    while (index < rows) {
        label[0] = u8(114);
        usize field_length = label_number(name, 1u64, index);
        address field = sink.field(value, Text(name, field_length), u32(index) * u32(layout.stride));
        emit_vector(field, BuiltinScalar::F32, columns, sink);
        index += 1u64;
    }
    sink.finish(value);
}

void ray_field<const N:u32 in {6,7,8,9,11,15}>(address value, ValueLayoutSink sink,
    read array<u8,N> name, u32 offset, BuiltinScalar scalar, u32 rows, u32 columns) on cpu
    requires nonzero(sink.begin) requires nonzero(sink.scalar) requires nonzero(sink.field)
    requires nonzero(sink.finish) {
    address field = sink.field(value, Text(address_of(name[0]), u64(N)), offset);
    if (rows == 1) {
        emit_vector(field, scalar, u64(columns), sink);
    } else {
        emit_matrix(field, u64(rows), u64(columns), sink);
    }
}

void emit_ray_hit(address value, ValueLayoutSink sink) on cpu
    requires nonzero(sink.begin) requires nonzero(sink.scalar) requires nonzero(sink.field)
    requires nonzero(sink.finish) {
    array<u8,6> label = "RayHit";
    sink.begin(value, Text(address_of(label[0]), 6u64), 176, 16);
    ray_field(value, sink, "exists", 0, BuiltinScalar::Bool, 1, 1);
    ray_field(value, sink, "distance", 4, BuiltinScalar::F32, 1, 1);
    ray_field(value, sink, "barycentric", 8, BuiltinScalar::F32, 1, 2);
    ray_field(value, sink, "instance", 16, BuiltinScalar::U32, 1, 1);
    ray_field(value, sink, "primitive", 20, BuiltinScalar::U32, 1, 1);
    ray_field(value, sink, "vertex0", 32, BuiltinScalar::F32, 1, 3);
    ray_field(value, sink, "vertex1", 48, BuiltinScalar::F32, 1, 3);
    ray_field(value, sink, "vertex2", 64, BuiltinScalar::F32, 1, 3);
    ray_field(value, sink, "object_to_world", 80, BuiltinScalar::F32, 3, 4);
    ray_field(value, sink, "world_to_object", 128, BuiltinScalar::F32, 3, 4);
    sink.finish(value);
}

extern "C" u32 intrinsic_value(BuiltinLayout layout, BuiltinScalar scalar, usize rows, usize columns,
    address value, ValueLayoutSink sink) on cpu
    requires nonzero(sink.begin) requires nonzero(sink.scalar) requires nonzero(sink.field)
    requires nonzero(sink.finish) {
    if (layout == BuiltinLayout::None) { return 0; }
    if (layout == BuiltinLayout::Matrix) {
        emit_matrix(value, rows, columns, sink);
    } else if (layout == BuiltinLayout::RayHit) {
        emit_ray_hit(value, sink);
    } else if (layout == BuiltinLayout::Address) {
        array<u8,7> label = "address";
        emit_numeric(value, Text(address_of(label[0]), 7u64), BuiltinScalar::U64, 1u64, sink);
    } else if (layout == BuiltinLayout::Handle) {
        array<u8,6> label = "handle";
        emit_numeric(value, Text(address_of(label[0]), 6u64), BuiltinScalar::U32, 2u64, sink);
    } else {
        emit_vector(value, scalar, columns, sink);
    }
    return 1;
}

extern "C" address field_layout_at(address value, u32 offset, address expected, PathHost host,
    cfn<u32,address,address> ensures memory(read) equal) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.entry) requires nonzero(equal) {
    if (offset == 0 && equal(value, expected) != 0) { return value; }
    TypeNode node = host.fields.types.inspect(value);
    usize index = 0u64;
    while (index < node.fields) {
        TypePart part = host.entry(value, Child::Field, index).part;
        if (part.offset <= offset) {
            address selected = field_layout_at(part.value, offset - part.offset, expected, host, equal);
            if (address_bits(selected) != 0u64) { return selected; }
        }
        index += 1u64;
    }
    return address();
}

struct FirstBinding { u64 key; usize entry; };
struct FirstBindings { address buckets; usize slots; };

address first_binding_address(FirstBindings fixed, usize slot) on cpu {
    return unsafe_address(address_bits(fixed.buckets) + slot * size_of<FirstBinding>());
}

u64 fixed_length_key(Span buffers, usize index, Host source) on cpu requires nonzero(source.inspect) {
    let selected = SpanIndex(buffers, index);
    let count = source.inspect(Node(address_of(selected), N_LENGTH_BUFFER));
    // The zero key represents a dynamic length. Fixed zero has a real key.
    return count.tag == 0 ? 0u64 : count.a + 1u64;
}

usize first_binding_slots(usize count) on cpu {
    usize slots = 2u64;
    while (slots / 2u64 < count) { slots *= 2u64; }
    return slots;
}

void initialize_first_bindings(FirstBindings map) on cpu {
    usize index = 0u64;
    while (index < map.slots) {
        unsafe_position<FirstBinding>(first_binding_address(map, index)).entry = 0u64;
        index += 1u64;
    }
}

address first_binding_entry(FirstBindings map, u64 key) on cpu {
    let mask = map.slots - 1u64;
    let hash = (key ^ (key >> 16u64)) * 0x9e3779b1u64;
    usize slot = (hash ^ (hash >> 32u64)) & mask;
    while (true) {
        let bucket = first_binding_address(map, slot);
        let entry = unsafe_position<FirstBinding>(bucket);
        if (entry.entry == 0u64 || entry.key == key) { return bucket; }
        slot = (slot + 1u64) & mask;
    }
}

usize first_binding(FirstBindings map, u64 key, usize new_binding) on cpu {
    let bucket = first_binding_entry(map, key);
    let entry = unsafe_position<FirstBinding>(bucket).entry;
    if (entry == 0u64) {
        unsafe_position<FirstBinding>(bucket) = FirstBinding(key, new_binding + 1u64);
        return new_binding;
    }
    return entry - 1u64;
}

usize count_member(FirstBindings fixed, usize binding, u64 key) on cpu {
    return key == 0u64 ? binding : first_binding(fixed, key, binding);
}

address parent_slot(address parents, u64 item) on cpu {
    return unsafe_address(address_bits(parents) + item * 8u64);
}

// Roots carry a negative membership count. Other entries name their parent.
u64 length_root(address parents, u64 item) on cpu {
    u64 current = item;
    i64 parent = unsafe_position<i64>(parent_slot(parents, current));
    while (parent >= i64(0)) {
        u64 next = u64(parent);
        i64 ancestor = unsafe_position<i64>(parent_slot(parents, next));
        if (ancestor < i64(0)) { return next; }
        unsafe_position<i64>(parent_slot(parents, current)) = ancestor;
        current = u64(ancestor);
        parent = unsafe_position<i64>(parent_slot(parents, current));
    }
    return current;
}

void merge_lengths(address parents, u64 left, u64 right) on cpu {
    u64 first = length_root(parents, left);
    u64 second = length_root(parents, right);
    if (first == second) { return; }
    address a = parent_slot(parents, first);
    address b = parent_slot(parents, second);
    i64 a_members = unsafe_position<i64>(a);
    i64 b_members = unsafe_position<i64>(b);
    if (a_members <= b_members) {
        unsafe_position<i64>(a) = a_members + b_members;
        unsafe_position<i64>(b) = i64(first);
    } else {
        unsafe_position<i64>(b) = a_members + b_members;
        unsafe_position<i64>(a) = i64(second);
    }
}

extern "C" u32 same_length(LengthQuery query, Host source) on cpu
    requires nonzero(source.inspect) {
    if (query.left == query.right) { return 1; }
    let left = fixed_length_key(query.buffers, query.left, source);
    let right = fixed_length_key(query.buffers, query.right, source);
    if (left != 0u64 && left == right) { return 1; }
    if (query.relations.count == 0u64) { return 0; }

    // Only the queried bindings and the endpoints of explicit edges can introduce keys.
    let endpoints = min(query.buffers.count, 2u64 * (query.relations.count + 1u64));
    let slots = first_binding_slots(endpoints);
    let bucket_words = size_of<FirstBinding>() / size_of<u64>();
    let parents = layout_heap_resize(address(), (query.buffers.count + slots * bucket_words) * size_of<u64>());
    let fixed = FirstBindings(parent_slot(parents, query.buffers.count), slots);
    usize index = 0u64;
    while (index < query.buffers.count) {
        unsafe_position<i64>(parent_slot(parents, index)) = i64(0) - i64(1);
        index += 1u64;
    }
    initialize_first_bindings(fixed);

    let first = count_member(fixed, query.left, left);
    let second = count_member(fixed, query.right, right);
    index = 0u64;
    while (index < query.relations.count) {
        let relation = source.inspect(Node(span_item(query.relations, index), N_LENGTH_RELATION));
        let a = count_member(fixed, relation.a, fixed_length_key(query.buffers, relation.a, source));
        let b = count_member(fixed, relation.b, fixed_length_key(query.buffers, relation.b, source));
        merge_lengths(parents, a, b);
        index += 1u64;
    }
    let result = u32(length_root(parents, first) == length_root(parents, second));
    layout_heap_release(parents);
    return result;
}

enum StageOperation : u32 {
    CustomScan = 3; CustomSegmentedReduce = 4; SegmentedReduce = 5;
    ScanExclusive = 6; Compact = 7; StableSort = 8;
};

bool sorting_operation(View operation) on cpu {
    return operation.tag == u32(StageOperation::StableSort);
}

void record_device_slots(inout DeviceSlotNeeds needs, View stage, View operation) on cpu {
    bool scan = operation.tag == u32(StageOperation::CustomScan)
        || operation.tag == u32(StageOperation::CustomSegmentedReduce)
        || operation.tag == u32(StageOperation::SegmentedReduce)
        || operation.tag == u32(StageOperation::ScanExclusive);
    needs.selection = needs.selection || stage.b != 0u64;
    needs.prefix = needs.prefix || stage.a != 0u64 || stage.b != 0u64;
    needs.intermediate = needs.intermediate || scan || stage.b != 0u64
        || operation.tag == u32(StageOperation::Compact) || sorting_operation(operation);
    needs.in_place_scan = needs.in_place_scan || (scan && operation.a == operation.b);
}

ExecutionBuffers finish_device_slots(DeviceSlotNeeds needs, usize buffers) on cpu {
    usize summary = needs.intermediate ? 1u64 : 0u64;
    // An in-place scan takes the slot after the selection slot.
    usize auxiliary = needs.in_place_scan ? summary + 3u64
        : summary + (needs.prefix ? 1u64 : 0u64) + (needs.selection ? 1u64 : 0u64);
    return ExecutionBuffers(buffers + summary, auxiliary);
}

extern "C" ExecutionBuffers device_slots(Span stages, usize buffers, Host host) on cpu
    requires nonzero(host.inspect) {
    DeviceSlotNeeds needs = DeviceSlotNeeds(false, false, false, false);
    usize index = 0u64;
    while (index < stages.count) {
        View stage = host.inspect(Node(span_item(stages, index), N_STAGE));
        record_device_slots(needs, stage, host.inspect(stage.left));
        index += 1u64;
    }
    return finish_device_slots(needs, buffers);
}

extern "C" u32 program_sorting(Span stages, Host host) on cpu requires nonzero(host.inspect) {
    usize index = 0u64;
    while (index < stages.count) {
        View stage = host.inspect(Node(span_item(stages, index), N_STAGE));
        if (sorting_operation(host.inspect(stage.left))) { return 1; }
        index += 1u64;
    }
    return 0;
}

extern "C" u32 tile_uses(Span code, u32 has_tiles, Host host,
    address output, cfn<void,address,usize> include) on cpu
    requires nonzero(host.inspect) requires nonzero(include) {
    bool collect = output != address();
    bool found = false;
    usize index = 0u64;
    while (index < code.count) {
        View instruction = host.inspect(Node(span_item(code, index), N_INSTRUCTION));
        let kind = instruction.tag;
        bool uses = kind == OP_TILE_BARRIER || kind == OP_TILE_PUBLISH || kind == OP_TILE_LENGTH || kind == OP_TILE_LANE
            || ((kind == OP_APPEND || kind == OP_SUBGROUP) && has_tiles != 0);
        if (kind == OP_TILE_LOAD || kind == OP_TILE_COLLECTIVE) {
            uses = true;
            if (collect && (kind == OP_TILE_LOAD || instruction.first.count != 0u64)) {
                include(output, kind == OP_TILE_LOAD ? instruction.b : instruction.a);
            }
        } else if (kind == OP_ATOMIC || kind == OP_LOAD_INDEXED) {
            View source = host.inspect(instruction.left);
            uses = source.tag == INDEXED_TILE;
            if (collect && uses) { include(output, source.a); }
        } else if (kind == OP_SCOPE || kind == OP_BRANCH || kind == OP_LOOP_VALUE) {
            u32 first = tile_uses(instruction.first, has_tiles, host, output, include);
            if (first != 0 && !collect) { return 1; }
            u32 second = tile_uses(instruction.second, has_tiles, host, output, include);
            uses = first != 0 || second != 0;
        }
        if (uses && !collect) { return 1; }
        found = found || uses;
        index += 1u64;
    }
    return u32(found);
}

const u32 SUBGROUP_OPERATIONS=8388607;
const u32 SUBGROUP_VOTE=48;
const u32 SUBGROUP_BALLOT=448;
const u32 SUBGROUP_SHUFFLE=1536;
const u32 SUBGROUP_RELATIVE=6144;
const u32 SUBGROUP_ARITHMETIC=8380416;

extern "C" SubgroupFlags subgroup_flags(u32 used) on cpu {
 return SubgroupFlags(
  u32((used&SUBGROUP_OPERATIONS)!=0),u32((used&SUBGROUP_VOTE)!=0),
  u32((used&SUBGROUP_ARITHMETIC)!=0),u32((used&SUBGROUP_BALLOT)!=0),
  u32((used&SUBGROUP_SHUFFLE)!=0),u32((used&SUBGROUP_RELATIVE)!=0),
  u32((used&SUBGROUP_EXTENDED)!=0));
}

const usize CLOSEST_RAY_FIELDS = 39u64;
struct RayRows { Span span; usize capacity; usize closest; };
struct RayRegisterSet { address data; usize slots; };

address span_item(Span span, usize index) on cpu {
    return unsafe_address(address_bits(span.data)+index*span.stride);
}

usize span_word(Span words, usize index) on cpu {
    return unsafe_position<usize>(span_item(words,index));
}

u32 float_kind(u32 kind) on cpu { return u32(1)<<kind; }
bool floating_scalar(u32 scalar) on cpu {
 return scalar==u32(BuiltinScalar::F32) || scalar==u32(BuiltinScalar::F64);
}
u32 float_instruction_remaining(View value,Span registers,u32 requested,Host host) on cpu
 requires nonzero(host.inspect) {
 u32 remaining=requested;
 if(value.tag==OP_MATH && value.b!=0u64 && value.d!=0u64) {
  remaining&=~float_kind(register_scalar(registers,value.a,host));
 }else if(value.tag==OP_BINARY && value.d!=0u64) {
  remaining&=~float_kind(register_scalar(registers,value.b,host));
 }else if(value.tag==OP_CAST) {
  u32 source=register_scalar(registers,value.b,host);
  if(floating_scalar(source)) {
   u32 target=register_scalar(registers,value.a,host);
   if(floating_scalar(target) || target==u32(BuiltinScalar::Bool)) {
    remaining&=~(float_kind(target)^float_kind(source));
   }
  }
 }else if(value.tag==OP_TILE_COLLECTIVE) {
  usize result=0u64;
  while(result<value.first.count && remaining!=0) {
   remaining&=~float_kind(register_scalar(registers,span_word(value.first,result),host));
   result+=1u64;
  }
 }
 return remaining;
}

u32 float_value_remaining(Node source,u32 requested,Host host) on cpu
 requires nonzero(host.inspect) {
 if(requested==0){return 0;}
 View value=host.inspect(source);
 return code_requirements_for<0>(value.first,value.second,host,CodeRequirements(0,0,requested)).remaining_floats;
}

extern "C" u32 float_operation_remaining(View operation,u32 requested,Host host) on cpu
 requires nonzero(host.inspect) {
 if(requested==0){return 0;}
 u32 remaining=requested;
 if(operation.tag==1 || operation.tag==5 || operation.tag==6) {
  remaining&=~float_kind(host.inspect(operation.left).tag);
 }else if(operation.tag==2 || operation.tag==3 || operation.tag==4) {
  View custom=host.inspect(operation.left);
  remaining=float_value_remaining(custom.left,remaining,host);
  remaining=float_value_remaining(custom.right,remaining,host);
  if(custom.first.count!=0u64) {
   remaining=float_value_remaining(Node(span_item(custom.first,0u64),N_VALUE_CODE),remaining,host);
  }
 }
 return remaining;
}

const u32 CODE_SUBGROUPS=1;
const u32 CODE_SUBGROUP_WIDTHS=2;
const u32 CODE_ATOMICS=4;
const u32 CODE_APPEND_ONLY=8;

CodeRequirements code_requirements_for<const Queries:u32>(Span code,Span registers,Host host,CodeRequirements initial) on cpu
 requires nonzero(host.inspect) {
 CodeRequirements facts=initial;
 usize index=0u64;
 while(index<code.count &&
       ((Queries&CODE_SUBGROUPS)!=0 || ((Queries&CODE_ATOMICS)!=0 && facts.atomic64!=3) ||
        ((Queries&CODE_APPEND_ONLY)!=0 && (facts.subgroup&SUBGROUP_APPEND)==0) || facts.remaining_floats!=0)) {
  View value=host.inspect(Node(span_item(code,index),N_INSTRUCTION));
  if(value.tag==OP_SCOPE || value.tag==OP_BRANCH || value.tag==OP_LOOP_VALUE) {
   facts=code_requirements_for<Queries>(value.first,registers,host,facts);
   facts=code_requirements_for<Queries>(value.second,registers,host,facts);
  }else if(value.tag==OP_SUBGROUP) {
   if((Queries&CODE_SUBGROUPS)!=0){facts.subgroup|=1<<u32(value.c);}
   bool width=(Queries&CODE_SUBGROUP_WIDTHS)!=0 && (facts.subgroup&SUBGROUP_EXTENDED)==0;
   // Sum, ExclusiveSum, Min and Max share the result register used by the width query.
   bool floating=facts.remaining_floats!=0 && value.c>=13u64 && value.c<=16u64;
   if(width || floating) {
    u32 scalar=register_scalar(registers,value.a,host);
    if(width && scalar_storage_bits(scalar)!=32){facts.subgroup|=SUBGROUP_EXTENDED;}
    if(floating){facts.remaining_floats&=~float_kind(scalar);}
   }
  }else if((Queries&CODE_SUBGROUPS)!=0 && value.tag==OP_APPEND) {
   facts.subgroup|=SUBGROUP_APPEND|APPEND_OPERATIONS;
  }else if((Queries&CODE_APPEND_ONLY)!=0 && value.tag==OP_APPEND) {
   facts.subgroup|=SUBGROUP_APPEND;
  }else if((Queries&CODE_ATOMICS)!=0 && facts.atomic64!=3 && value.tag==OP_ATOMIC && value.b==8u64) {
   View target=host.inspect(value.left);
   if(target.tag==0){facts.atomic64|=1;}else if(target.tag==3){facts.atomic64|=2;}
  }else if(facts.remaining_floats!=0) {
   facts.remaining_floats=float_instruction_remaining(value,registers,facts.remaining_floats,host);
  }
  index+=1u64;
 }
 return facts;
}

extern "C" CodeRequirements code_requirements(Span code, Span registers, Host host, CodeRequirements initial, CodeQuery query) on cpu
    requires nonzero(host.inspect) {
    if(query==CodeQuery::Program){return code_requirements_for<7>(code,registers,host,initial);}
    if(query==CodeQuery::Shader){return code_requirements_for<5>(code,registers,host,initial);}
    if(query==CodeQuery::Atomics){return code_requirements_for<4>(code,registers,host,initial);}
    return code_requirements_for<0>(code,registers,host,initial);
}

extern "C" u32 float_preserve(Node source,u32 requested,Host host) on cpu
    requires nonzero(host.inspect) {
    View stage=host.inspect(source);
    let remaining=float_operation_remaining(host.inspect(stage.left),requested,host);
    let facts=code_requirements_for<0>(stage.first,stage.second,host,CodeRequirements(0,0,remaining));
    return requested^facts.remaining_floats;
}

void add_ray_row(inout RayRows rows, Span fields, bool closest) on cpu {
    usize index=rows.span.count;
    let stride=size_of<RayQuery>();
    if (index==rows.capacity) {
        let capacity=max(8u64,rows.capacity*2u64);
        rows.span.data=layout_heap_resize(rows.span.data,capacity*stride);
        rows.capacity=capacity;
    }
    unsafe_position<RayQuery>(span_item(rows.span,index))=RayQuery(fields,span_word(fields,0u64),u32(index),0);
    rows.span.count=index+1u64;
    rows.closest+=u64(closest);
}

bool ray_block(u32 tag) on cpu {
    return tag==OP_SCOPE || tag==OP_BRANCH || tag==OP_LOOP_VALUE;
}

View ray_instruction(Span code, usize index, Host source) on cpu requires nonzero(source.inspect) {
    return source.inspect(Node(span_item(code,index),N_INSTRUCTION));
}

void scan_ray_rows(Span code, Host source, bool closest_only,
    inout RayRows rows) on cpu requires nonzero(source.inspect) {
    usize index=0u64;
    while (index<code.count) {
        let node=ray_instruction(code,index,source);
        if (node.tag==OP_RAY_QUERY) {
            let closest=node.first.count==CLOSEST_RAY_FIELDS;
            if (closest || !closest_only) { add_ray_row(rows,node.first,closest); }
        } else if (ray_block(node.tag)) {
            scan_ray_rows(node.first,source,closest_only,rows);
            scan_ray_rows(node.second,source,closest_only,rows);
        }
        index+=1u64;
    }
}

RayRows collect_ray_rows(RayCode code, Host source, bool closest_only) on cpu
    requires nonzero(source.inspect) {
    RayRows rows=RayRows(Span(address(),0u64,size_of<RayQuery>()),0u64,0u64);
    for (part in 0..4) {
        scan_ray_rows(code.parts[part],source,closest_only,rows);
    }
    return rows;
}

address ray_register_key(RayRegisterSet list, usize slot) on cpu {
    return unsafe_address(address_bits(list.data)+slot*size_of<usize>());
}

address ray_register_state(RayRegisterSet list, usize slot) on cpu {
    return unsafe_address(address_bits(ray_register_key(list,list.slots))+slot);
}

usize ray_register_slot(RayRegisterSet list, usize reg) on cpu {
    let mask=list.slots-1u64;
    let hash=(reg^(reg>>32u64))*0x9e3779b97f4a7c15u64;
    usize slot=(hash^(hash>>32u64))&mask;
    while (unsafe_position<u8>(ray_register_state(list,slot))!=0) {
        if (unsafe_position<usize>(ray_register_key(list,slot))==reg) { return slot; }
        slot=(slot+1u64)&mask;
    }
    return slot;
}

usize ray_registry_bytes(usize slots) on cpu {
    return slots*(size_of<usize>()+size_of<u8>());
}

RayRegisterSet build_ray_registers(RayRows rows) on cpu {
    let fields=rows.closest*CLOSEST_RAY_FIELDS;
    usize slots=2u64;
    while (slots/2u64<fields) {
        slots*=2u64;
    }
    let list=RayRegisterSet(layout_heap_resize(address(),ray_registry_bytes(slots)),slots);
    usize slot=0u64;
    while (slot<slots) {
        unsafe_position<u8>(ray_register_state(list,slot))=u8(0);
        slot+=1u64;
    }
    usize index=0u64;
    while (index<rows.span.count) {
        let result=unsafe_position<RayQuery>(span_item(rows.span,index)).fields;
        if (result.count==CLOSEST_RAY_FIELDS) {
            usize field=0u64;
            while (field<result.count) {
                let reg=span_word(result,field);
                let key=ray_register_slot(list,reg);
                unsafe_position<usize>(ray_register_key(list,key))=reg;
                unsafe_position<u8>(ray_register_state(list,key))=u8(1);
                field+=1u64;
            }
        }
        index+=1u64;
    }
    return list;
}

extern "C" u32 mark_ray_register(address context, usize reg) on cpu {
    let list=unsafe_position<RayRegisterSet>(context);
    let mark=ray_register_state(list,ray_register_slot(list,reg));
    if (unsafe_position<u8>(mark)!=0) { unsafe_position<u8>(mark)=u8(2); }
    return 1;
}

void mark_ray_operands(Span code, Host source, address registers) on cpu
    requires nonzero(source.inspect) {
    usize index=0u64;
    while (index<code.count) {
        let node=ray_instruction(code,index,source);
        visit_instruction(node,source,registers,c_function(mark_ray_register));
        if (ray_block(node.tag)) {
            mark_ray_operands(node.first,source,registers);
            mark_ray_operands(node.second,source,registers);
        }
        index+=1u64;
    }
}

RayRegisterSet ray_register_usage(RayCode code, RayRows rows, Host source) on cpu
    requires nonzero(source.inspect) {
    let list=build_ray_registers(rows);
    for (part in 0..4) {
        mark_ray_operands(code.parts[part],source,address_of(list));
    }
    return list;
}

bool ray_fields_used(Span fields, usize start, usize end, RayRegisterSet registers) on cpu {
    usize field=start;
    while (field<end) {
        let slot=ray_register_slot(registers,span_word(fields,field));
        if (unsafe_position<u8>(ray_register_state(registers,slot))==2) { return true; }
        field+=1u64;
    }
    return false;
}

u32 shader_ray_fields(Span rows, RayRegisterSet registers) on cpu {
    u32 position_fetch=0;
    usize index=0u64;
    while (index<rows.count) {
        let address_row=span_item(rows,index);
        RayQuery row=unsafe_position<RayQuery>(address_row);
        if (row.fields.count==CLOSEST_RAY_FIELDS) {
            if (ray_fields_used(row.fields,6u64,15u64,registers)) { row.used|=RAY_POSITIONS; }
            if (ray_fields_used(row.fields,15u64,27u64,registers)) { row.used|=RAY_OBJECT_TO_WORLD; }
            if (ray_fields_used(row.fields,27u64,39u64,registers)) { row.used|=RAY_WORLD_TO_OBJECT; }
            position_fetch|=row.used&RAY_POSITIONS;
            unsafe_position<RayQuery>(address_row)=row;
        }
        index+=1u64;
    }
    return position_fetch;
}

extern "C" RayUsage shader_ray_usage(RayCode code, Host source) on cpu
    requires nonzero(source.inspect) {
    let rows=collect_ray_rows(code,source,false);
    if (rows.closest==0u64) { return RayUsage(rows.span,0); }
    let registers=ray_register_usage(code,rows,source);
    let position_fetch=shader_ray_fields(rows.span,registers);
    layout_heap_release(registers.data);
    return RayUsage(rows.span,position_fetch);
}

u32 select_ray_results(Span rows, Span ranges, RayRegisterSet registers,
    cfn<RayResultRange,Span,usize> ensures memory(read) range_at, address context, cfn<u32,address,usize,usize> visit) on cpu requires nonzero(range_at) requires nonzero(visit) {
    usize index=0u64;
    while (index<rows.count) {
        let row=unsafe_position<RayQuery>(span_item(rows,index));
        usize group=0u64;
        while (group<ranges.count) {
            let range=range_at(ranges,group);
            let start=range.start;
            let end=range.end;
            if (start>end || end>row.fields.count) { return 2; }
            if (ray_fields_used(row.fields,start,end,registers) && visit(context,group,row.result)==0) { return 0; }
            group+=1u64;
        }
        index+=1u64;
    }
    return 1;
}

extern "C" u32 visit_ray_results(RayCode code, Span ranges, Host source,
    cfn<RayResultRange,Span,usize> ensures memory(read) range_at, address context, cfn<u32,address,usize,usize> visit) on cpu
    requires nonzero(source.inspect)
    requires nonzero(range_at) requires nonzero(visit) {
    let rows=collect_ray_rows(code,source,true);
    if (rows.span.count==0u64) { return 1; }
    let registers=ray_register_usage(code,rows,source);
    let result=select_ray_results(rows.span,ranges,registers,range_at,context,visit);
    layout_heap_release(registers.data);
    layout_heap_release(rows.span.data);
    return result;
}

extern "C" u32 subgroup_uses(Node source, u32 append_only, Host host) on cpu
    requires nonzero(host.inspect) {
    View stage = host.inspect(source);
    let initial = CodeRequirements(0, 0, 0);
    if (append_only != 0) {
        return code_requirements_for<8>(stage.first, stage.second, host, initial).subgroup;
    }
    return code_requirements_for<1>(stage.first, stage.second, host, initial).subgroup;
}

extern "C" u32 program_subgroup_uses(Span stages, u32 append_only, Host host) on cpu
    requires nonzero(host.inspect) {
    CodeRequirements facts = CodeRequirements(0, 0, 0);
    usize index = 0u64;
    while (index < stages.count && (append_only == 0 || facts.subgroup == 0)) {
        View stage = host.inspect(Node(span_item(stages, index), N_STAGE));
        if (append_only != 0) {
            facts = code_requirements_for<8>(stage.first, stage.second, host, facts);
        } else {
            facts = code_requirements_for<3>(stage.first, stage.second, host, facts);
        }
        index += 1u64;
    }
    return facts.subgroup;
}

struct TileGroupBuffer { address data; usize count; usize capacity; };

address tile_group_at(address groups,usize index) on cpu {
 return unsafe_address(address_bits(groups)+u64(index)*size_of<TileGroup>());
}

void add_tile_group(inout TileGroupBuffer groups,TileGroup next) on cpu {
 TileGroup current=next;
 usize kept=0u64;
 usize read=0u64;
 while(read<groups.count) {
  TileGroup prior=unsafe_position<TileGroup>(tile_group_at(groups.data,read));
  if(prior.storage==current.storage && prior.owner==current.owner
      && max(prior.first,current.first)<min(prior.end,current.end)) {
   current.first=min(prior.first,current.first);
   current.end=max(prior.end,current.end);
  }else{
   unsafe_position<TileGroup>(tile_group_at(groups.data,kept))=prior;
   kept+=1u64;
  }
  read+=1u64;
 }
 if(kept==groups.capacity) {
  groups.capacity=max(8u64,groups.capacity*2u64);
  groups.data=layout_heap_resize(groups.data,groups.capacity*size_of<TileGroup>());
 }
 unsafe_position<TileGroup>(tile_group_at(groups.data,kept))=current;
 groups.count=kept+1u64;
}

struct StorageTile { u64 storage; usize owner; u32 start; u32 bytes; Span components; };

StorageTile storage_tile(StorageHost host, usize index) on cpu
    requires nonzero(host.fields.inspect) {
    let tile_index = SpanIndex(host.tiles, index);
    View tile = host.fields.inspect(Node(address_of(tile_index), N_TILE_AT));
    return StorageTile(u64(tile.tag), tile.tag == 0 ? tile.a : index, u32(tile.b), u32(tile.c), tile.first);
}

void shared_parts(StorageTile tile,u32 byte,u32 bytes,i64 phase,StorageOutput output) on cpu
 requires nonzero(output.read) {
 u32 part=0;
 while(part<(bytes+3)/4) {
  output.read(output.context,tile.storage,tile.owner,tile.start+byte+part*4,phase);
  part+=1;
 }
}


void storage_components(StorageTile tile, Host host, i64 phase,
    inout TileGroupBuffer groups, StorageOutput output) on cpu
    requires nonzero(host.inspect) requires nonzero(output.read) {
    usize component = 0u64;
    while (component < tile.components.count) {
        View field = host.inspect(Node(span_item(tile.components, component), N_COMPONENT));
        shared_parts(tile, u32(field.a), u32(field.b), phase, output);
        component += 1u64;
    }
    if (phase >= i64(0)) {
        u32 first = tile.start / 4;
        u32 count = u32((u64(tile.bytes) + u64(tile.start % 4) + 3u64) / 4u64);
        add_tile_group(groups, TileGroup(tile.storage, tile.owner, first, first + count));
    }
}

u32 storage_visit(Span code, StorageHost host, i64 first_phase, bool root,
    inout TileGroupBuffer groups, StorageOutput output) on cpu
    requires nonzero(host.fields.inspect) requires nonzero(output.read) {
    i64 phase = first_phase;
    u32 preserve = 0;
    usize index = 0u64;
    while (index < code.count) {
        View inst = host.fields.inspect(Node(span_item(code, index), N_INSTRUCTION));
        if (inst.tag == OP_TILE_LOAD) {
            StorageTile tile = storage_tile(host, inst.b);
            u32 scalar = register_scalar(host.registers, inst.a, host.fields);
            shared_parts(tile, u32(inst.d), scalar_storage_bits(scalar) / 8, phase, output);
        } else if (inst.tag == OP_LOAD_INDEXED || inst.tag == OP_ATOMIC) {
            View source = host.fields.inspect(inst.left);
            if (source.tag == INDEXED_TILE) {
                StorageTile tile = storage_tile(host, source.a);
                if (inst.tag == OP_ATOMIC && inst.second.count == 0u64) {
                    shared_parts(tile, u32(inst.a), u32(inst.b), phase, output);
                } else {
                    storage_components(tile, host.fields, phase, groups, output);
                }
            }
        } else if (inst.tag == OP_TILE_COLLECTIVE) {
            StorageTile tile = storage_tile(host, inst.a);
            usize result = 0u64;
            while (result < inst.first.count) {
                u32 scalar = register_scalar(host.registers, span_word(inst.first, result), host.fields);
                u32 byte = unsafe_position<u32>(span_item(inst.second, result));
                shared_parts(tile, byte, scalar_storage_bits(scalar) / 8, root ? phase : -i64(1), output);
                result += 1u64;
            }
        } else if (inst.tag == OP_SCOPE || inst.tag == OP_BRANCH || inst.tag == OP_LOOP_VALUE) {
            preserve |= storage_visit(inst.first, host, phase, false, groups, output);
            preserve |= storage_visit(inst.second, host, phase, false, groups, output);
        } else if (inst.tag == OP_APPEND || inst.tag == OP_SUBGROUP) {
            preserve = 1;
        }
        if (root && phase >= i64(0)) {
            if (inst.tag == OP_TILE_PUBLISH) {
                address target = unsafe_address(address_bits(output.publication_phases)
                    + u64(inst.a) * size_of<i64>());
                unsafe_position<i64>(target) = phase;
            }
            if (inst.tag == OP_TILE_PUBLISH || inst.tag == OP_TILE_COLLECTIVE || inst.tag == OP_TILE_BARRIER) {
                phase += i64(1);
            }
        }
        index += 1u64;
    }
    return preserve;
}

extern "C" StorageFacts storage_facts(Span code, StorageHost host, i64 phase, StorageOutput output) on cpu
    requires nonzero(host.fields.inspect) requires nonzero(output.read) {
    TileGroupBuffer groups = TileGroupBuffer(address(), 0u64, 0u64);
    u32 preserve = storage_visit(code, host, phase, true, groups, output);
    return StorageFacts(preserve, groups.data, groups.count);
}

extern "C" void release_tile_groups(address groups) on cpu { layout_heap_release(groups); }

address execution_argument_word(address words, usize index) on cpu {
    return unsafe_address(address_bits(words) + index * 4u64);
}

// Resource-call Value is the C ABI tag followed by its aligned scalar union.
struct ResourceValue { u32 scalar; u64 payload; };

address resource_value_payload(address value) on cpu {
    // The payload is a C union, so its address has no single scalar type.
    return unsafe_address(address_bits(value) + size_of<u64>());
}

extern "C" ExecutionArgumentScalar read_execution_value(address value) on cpu {
    let scalar = unsafe_position<ResourceValue>(value).scalar;
    let payload = resource_value_payload(value);
    let width = scalar_storage_bits(scalar) / 8;
    u64 bits = 0u64;
    if (scalar == u32(BuiltinScalar::Bool) || width == 1) {
        bits = u64(unsafe_position<u8>(payload));
    } else if (width == 2) {
        bits = u64(unsafe_position<u16>(payload));
    } else if (width == 4) {
        bits = u64(unsafe_position<u32>(payload));
    } else {
        bits = unsafe_position<u64>(payload);
    }
    return ExecutionArgumentScalar(bits, scalar, width);
}

u64 read_packed_value(address data, u32 width) on cpu {
    u64 bits = 0u64;
    for (byte in 0..width) {
        let source = unsafe_address(address_bits(data) + u64(byte));
        bits = bits | (u64(unsafe_position<u8>(source)) << (u64(byte) * 8u64));
    }
    return bits;
}

extern "C" void encode_packed_uniform(address data, PackedValueLayout layout, address output) on cpu
    requires nonzero(layout.field) {
    usize index = 0u64;
    while (index < layout.count) {
        let field = layout.field(layout.fields, index);
        let target = unsafe_address(address_bits(output) + index * size_of<ResourceValue>());
        let source = unsafe_address(address_bits(data) + u64(field.offset));
        let width = scalar_storage_bits(field.scalar) / 8;
        let payload = resource_value_payload(target);
        let bits = read_packed_value(source, width);
        unsafe_position<ResourceValue>(target).scalar = field.scalar;
        if (field.scalar == u32(BuiltinScalar::Bool)) {
            unsafe_position<u8>(payload) = bits != 0u64 ? u8(1) : u8(0);
        } else if (width == 1) {
            unsafe_position<u8>(payload) = u8(bits);
        } else if (width == 2) {
            unsafe_position<u16>(payload) = u16(bits);
        } else if (width == 4) {
            unsafe_position<u32>(payload) = u32(bits);
        } else {
            unsafe_position<u64>(payload) = bits;
        }
        index += 1u64;
    }
}

extern "C" void copy_record_fields(address source, address target, usize records,
    usize source_stride, usize target_stride,
    PackedValueLayout layout) on cpu requires nonzero(layout.field) {
    if (records == 0u64) { return; }
    usize index = 0u64;
    while (index < layout.count) {
        let field = layout.field(layout.fields, index);
        let width = scalar_storage_bits(field.scalar) / 8;
        usize record = 0u64;
        while (record < records) {
            let input_record = address_bits(source) + record * source_stride;
            let output_record = address_bits(target) + record * target_stride;
            for (byte in 0..width) {
                let offset = u64(field.offset) + u64(byte);
                let input = unsafe_address(input_record + offset);
                let output = unsafe_address(output_record + offset);
                unsafe_position<u8>(output) = unsafe_position<u8>(input);
            }
            record += 1u64;
        }
        index += 1u64;
    }
}

extern "C" void write_execution_scalar(address words, usize offset, ExecutionArgumentScalar value) on cpu {
    usize index = offset / 4u64;
    let word = execution_argument_word(words, index);
    if (value.size < 4) {
        let shift = u32(offset % 4u64) * 8;
        let mask = (value.size == 1 ? 255 : 65535) << shift;
        unsafe_position<u32>(word) = (unsafe_position<u32>(word) & ~mask) | (u32(value.bits) << shift);
    } else {
        unsafe_position<u32>(word) = u32(value.bits);
        if (value.size == 8) {
            unsafe_position<u32>(execution_argument_word(words, index + 1u64)) = u32(value.bits >> 32);
        }
    }
}

u32 execution_argument_length(address words, usize binding) on cpu {
    return unsafe_position<u32>(execution_argument_word(words, 2u64 + binding));
}

ExecutionArgumentStatus argument_operation(u32 kind) on cpu {
    if (kind == u32(StageOperation::Compact)) { return ExecutionArgumentStatus::Compact; }
    if (kind == u32(StageOperation::StableSort)) { return ExecutionArgumentStatus::Sort; }
    if (kind == u32(StageOperation::ScanExclusive)) { return ExecutionArgumentStatus::Scan; }
    if (kind == u32(StageOperation::CustomScan)) { return ExecutionArgumentStatus::CustomScan; }
    if (kind == u32(StageOperation::CustomSegmentedReduce)) { return ExecutionArgumentStatus::CustomSegmentedReduce; }
    if (kind == u32(StageOperation::SegmentedReduce)) { return ExecutionArgumentStatus::SegmentedReduce; }
    return ExecutionArgumentStatus::Valid;
}

ExecutionArgumentStatus execution_argument_capacity(address words, ExecutionArgumentStage stage, View operation) on cpu {
    let status = argument_operation(operation.tag);
    if (status == ExecutionArgumentStatus::Valid) { return status; }
    let source = execution_argument_length(words, operation.a);
    if (status == ExecutionArgumentStatus::Compact && source != execution_argument_length(words, operation.c)) {
        return status;
    }
    let target = execution_argument_length(words, operation.b);
    if (status == ExecutionArgumentStatus::Scan && stage.has_prefix == 0) {
        return target != source ? status : ExecutionArgumentStatus::Valid;
    }
    return target < source ? status : ExecutionArgumentStatus::Valid;
}

u64 runtime_uniform_bias(ExecutionArgumentScalar value) on cpu {
    let scalar = value.scalar;
    if (scalar == u32(BuiltinScalar::I8) || scalar == u32(BuiltinScalar::I16)
        || scalar == u32(BuiltinScalar::I32) || scalar == u32(BuiltinScalar::I64)) {
        return 1u64 << (u64(value.size) * 8u64 - 1u64);
    }
    return 0u64;
}

bool runtime_uniform_contains(ExecutionArgumentRange requirement, u64 bits,
    cfn<ExecutionArgumentInterval,address> ensures memory(read) interval) on cpu requires nonzero(interval) {
    usize i = 0u64;
    while (i < requirement.intervals.count) {
        let range = interval(span_item(requirement.intervals, i));
        if (range.lower <= bits && bits <= range.upper) { return true; }
        i += 1u64;
    }
    return false;
}

extern "C" ExecutionArgumentResult prepare_execution_arguments(ExecutionArgumentLayout layout, usize shapes, Span values,
    address context, ExecutionArgumentHost host) on cpu
    requires nonzero(host.source.inspect) requires nonzero(host.fields.fields.types.inspect)
    requires nonzero(host.fields.entry) requires nonzero(host.equal) requires nonzero(host.allocate)
    requires nonzero(host.shape) requires nonzero(host.stage) requires nonzero(host.input)
    requires nonzero(host.range) requires nonzero(host.interval) {
    if (shapes != layout.buffers.count) { return ExecutionArgumentResult(ExecutionArgumentStatus::DatasetCount, 0u64); }
    let words = host.allocate(context, u64(layout.bytes) / 4u64);
    usize index = 0u64;
    while (index < layout.buffers.count) {
        let shape = host.shape(context);
        let binding = SpanIndex(layout.buffers, index);
        let buffer = host.source.inspect(Node(address_of(binding), N_LENGTH_BUFFER));
        let expected = buffer.left.data;
        bool matches = false;
        if (shape.projected != 0) {
            matches = address_bits(field_layout_at(shape.ty, shape.byte_offset, expected, host.fields, host.equal)) != 0u64;
        } else {
            matches = host.equal(shape.ty, expected) != 0;
        }
        if (!matches) { return ExecutionArgumentResult(ExecutionArgumentStatus::Layout, index); }
        if (buffer.tag != 0 && u64(shape.count) != buffer.a) {
            return ExecutionArgumentResult(ExecutionArgumentStatus::FixedCount, index);
        }
        unsafe_position<u32>(execution_argument_word(words, 2u64 + index)) = shape.count;
        index += 1u64;
    }
    index = 0u64;
    while (index < layout.relations.count) {
        let pair = host.source.inspect(Node(span_item(layout.relations, index), N_LENGTH_RELATION));
        if (execution_argument_length(words, pair.a) != execution_argument_length(words, pair.b)) {
            return ExecutionArgumentResult(ExecutionArgumentStatus::SameLength, index);
        }
        index += 1u64;
    }
    index = 0u64;
    while (index < layout.stages) {
        let stage = host.stage(context, index);
        if (stage.has_selection != 0 && execution_argument_length(words, stage.selection) < execution_argument_length(words, stage.domain)) {
            return ExecutionArgumentResult(ExecutionArgumentStatus::Selection, index);
        }
        ExecutionArgumentInput input = host.input(context);
        while (input.present != 0) {
            if (input.binding != stage.domain && execution_argument_length(words, input.binding) < execution_argument_length(words, stage.domain)) {
                return ExecutionArgumentResult(ExecutionArgumentStatus::Tile, index);
            }
            input = host.input(context);
        }
        let status = execution_argument_capacity(words, stage, host.source.inspect(stage.operation));
        if (status != ExecutionArgumentStatus::Valid) { return ExecutionArgumentResult(status, index); }
        index += 1u64;
    }
    usize expected = 0u64;
    index = 0u64;
    while (index < layout.uniforms.count) {
        expected += host.source.inspect(Node(span_item(layout.uniforms, index), N_UNIFORM)).first.count;
        index += 1u64;
    }
    if (values.count != expected) { return ExecutionArgumentResult(ExecutionArgumentStatus::UniformCount, expected); }
    usize value = 0u64;
    index = 0u64;
    while (index < layout.uniforms.count) {
        let uniform = host.source.inspect(Node(span_item(layout.uniforms, index), N_UNIFORM));
        usize requested = 0u64;
        ExecutionArgumentRange requirement = ExecutionArgumentRange(0u64, Span(address(), 0u64, 0u64));
        if (uniform.second.count != 0u64) { requirement = host.range(span_item(uniform.second, requested)); }
        usize component = 0u64;
        while (component < uniform.first.count) {
            let field = host.source.inspect(Node(span_item(uniform.first, component), N_COMPONENT));
            let actual = read_execution_value(span_item(values, value));
            if (u64(actual.scalar) != field.c) { return ExecutionArgumentResult(ExecutionArgumentStatus::UniformType, index); }
            while (requested < uniform.second.count && requirement.component == component) {
                if (!runtime_uniform_contains(requirement, actual.bits ^ runtime_uniform_bias(actual), host.interval)) {
                    return ExecutionArgumentResult(ExecutionArgumentStatus::UniformRange, index);
                }
                requested += 1u64;
                if (requested < uniform.second.count) { requirement = host.range(span_item(uniform.second, requested)); }
            }
            write_execution_scalar(words, uniform.a + field.a, actual);
            value += 1u64;
            component += 1u64;
        }
        if (requested != uniform.second.count) { return ExecutionArgumentResult(ExecutionArgumentStatus::UniformRange, index); }
        index += 1u64;
    }
    return ExecutionArgumentResult(ExecutionArgumentStatus::Valid, 0u64);
}

struct DiscoveredViewEdges { ViewEdges output; usize used; usize base; };

address view_edge(ViewEdges edges, usize index) on cpu {
    return unsafe_address(address_bits(edges.data) + index * size_of<ViewEdge>());
}

usize lower_view_edge(ViewEdges edges, usize word) on cpu {
    usize first = 0u64;
    usize end = edges.count;
    while (first < end) {
        let middle = first + (end - first) / 2u64;
        if (unsafe_position<ViewEdge>(view_edge(edges, middle)).word < word) { first = middle + 1u64; }
        else { end = middle; }
    }
    return first;
}

usize exact_view_edge(ViewEdges edges, usize word) on cpu {
    let index = lower_view_edge(edges, word);
    if (index == edges.count || unsafe_position<ViewEdge>(view_edge(edges, index)).word != word) {
        return edges.count;
    }
    return index;
}

extern "C" void discover_view_edge(address context, u32 offset) on cpu {
    DiscoveredViewEdges scan = unsafe_position<DiscoveredViewEdges>(context);
    if (scan.used < scan.output.count) {
        unsafe_position<ViewEdge>(view_edge(scan.output, scan.used)) = ViewEdge(scan.base + u64(offset) / 4u64, ~0u64);
    }
    scan.used += 1u64;
    unsafe_position<DiscoveredViewEdges>(context) = scan;
}

struct ViewScan { usize count; address error; };

address layout_error<const N:u32>(array<u8,N> text) on cpu requires nonzero(N) {
    return new_native_error(address_of(text[0]),u64(N));
}

ViewBindingError binding_error(address error) on cpu {
    return ViewBindingError(error,address());
}

address layout_error_text(Text prefix,Text name,Text suffix) on cpu {
    let length=prefix.length+name.length+suffix.length;
    let text=alloc_bytes(length);
    copy_bytes(text,prefix.bytes,prefix.length);
    copy_bytes(unsafe_address(address_bits(text)+prefix.length),name.bytes,name.length);
    copy_bytes(unsafe_address(address_bits(text)+prefix.length+name.length),suffix.bytes,suffix.length);
    let error=new_native_error(text,length);
    free_bytes(text);
    return error;
}

address named_layout_error<const P:u32,const S:u32>(array<u8,P> prefix,Text name,array<u8,S> suffix) on cpu
    requires nonzero(P) requires nonzero(S) {
    return layout_error_text(Text(address_of(prefix[0]),u64(P)),name,Text(address_of(suffix[0]),u64(S)));
}

address prefixed_layout_error<const P:u32>(array<u8,P> prefix,Text name) on cpu requires nonzero(P) {
    return layout_error_text(Text(address_of(prefix[0]),u64(P)),name,Text(address(),0u64));
}

extern "C" address store_dataset_scalar(address layout,address data,u32 count,u32 stride,u32 record,
    Text name,address input,PathHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.part)
    requires nonzero(host.entry) requires nonzero(host.tag) requires nonzero(host.scalar_layout) {
    if(record>=count){return layout_error("数据集记录下标越界");}
    let start=u64(record)*u64(stride);
    let word=start/4u64;
    let words=execution_argument_word(data,word);
    let length=(start+u64(stride)+3u64)/4u64-word;
    let selected=field(layout,name,words,length,1,host);
    if(selected.value==address()){return prefixed_layout_error("未知或未激活的字段 ",name);}
    let value=read_execution_value(input);
    let actual=host.scalar_layout(selected.value);
    if(actual.count!=1u64||actual.offset!=0||actual.scalar!=value.scalar||actual.size!=value.size){
        return named_layout_error("字段 ",name," 的标量类型与值不匹配");
    }
    write_execution_scalar(data,start+u64(selected.offset),value);
    return address();
}


ViewScan scan_dataset_views(ViewRecords records, ViewEdges output, bool require_empty) on cpu
    requires nonzero(records.walk) {
    if (records.contains == 0) { return ViewScan(0u64,address()); }
    let stride=records.stride/4u64;
    if (stride == 0u64) { return ViewScan(0u64,layout_error("chunk size must be non-zero")); }
    DiscoveredViewEdges scan = DiscoveredViewEdges(output, 0u64, 0u64);
    while (scan.base < records.words) {
        let words = min(stride, records.words - scan.base);
        let error = records.walk(records.context, scan.base, words, address_of(scan), c_function(discover_view_edge));
        if (error != address()) { return ViewScan(0u64,error); }
        if (require_empty && scan.used != 0u64) {
            return ViewScan(0u64,layout_error("CPU view数据缺少实际子资源所有权；原始字节不能代替with_views绑定"));
        }
        scan.base += words;
    }
    return ViewScan(scan.used,address());
}

extern "C" address require_unbound_dataset_views(ViewRecords records) on cpu requires nonzero(records.walk) {
    return scan_dataset_views(records, ViewEdges(address(), 0u64), true).error;
}

struct BoundViews { ViewBindingError failure; usize count; };

BoundViews bind_view_sources(ViewRecords records,usize declared,ViewEdges edges,ViewBindingHost host,
    FirstBindings identities,address selected) on cpu
    requires nonzero(host.record) requires nonzero(host.name) requires nonzero(host.source)
    requires nonzero(host.compatible) requires nonzero(records.paths.fields.types.inspect)
    requires nonzero(records.paths.fields.types.child) requires nonzero(records.paths.fields.part)
    requires nonzero(records.paths.entry) requires nonzero(records.paths.tag) {
    let stride=records.stride/4u64;
    usize sources=0u64;
    usize index=0u64;
    while(index<edges.count){
        let record=host.record(host.context,index);
        if(record>=declared){return BoundViews(binding_error(layout_error("view的记录范围与数据不一致")),0u64);}
        let base=record*stride;
        let name=host.name(host.context,index);
        let words=unsafe_address(address_bits(records.data)+base*4u64);
        let selected_field=field(records.layout,name,words,stride,1,records.paths);
        if(selected_field.value==address()){
            return BoundViews(binding_error(named_layout_error("view字段",name,"不属于该记录的实际活动载荷")),0u64);
        }
        let source=host.source(host.context,index);
        if(source.error!=address()){return BoundViews(ViewBindingError(address(),source.error),0u64);}
        let types=records.paths.fields.types;
        if(types.inspect(selected_field.value).view==0
          ||host.compatible(types.child(selected_field.value,Child::View,0u64),source.element)==0){
            return BoundViews(binding_error(layout_error("view 的元素类型与绑定存储不一致")),0u64);
        }
        let position=exact_view_edge(edges,base+u64(selected_field.offset)/4u64);
        if(position==edges.count){return BoundViews(binding_error(layout_error("view field has no active binding slot")),0u64);}
        let entry=view_edge(edges,position);
        if(unsafe_position<ViewEdge>(entry).source!=~0u64){
            return BoundViews(binding_error(layout_error("view 字段重复绑定")),0u64);
        }
        let binding=first_binding(identities,source.identity,sources);
        if(binding==sources){
            unsafe_position<usize>(unsafe_address(address_bits(selected)+sources*size_of<usize>()))=index;
            sources+=1u64;
        }
        unsafe_position<ViewEdge>(entry).source=binding;
        index+=1u64;
    }
    return BoundViews(binding_error(address()),sources);
}

extern "C" ViewBindingError bind_dataset_views(ViewRecords records, usize declared, ViewEdges edges, ViewBindingHost host) on cpu
    requires nonzero(records.walk) requires nonzero(host.record) requires nonzero(host.name)
    requires nonzero(host.source) requires nonzero(host.compatible) requires nonzero(host.publish)
    requires nonzero(records.paths.fields.types.inspect) requires nonzero(records.paths.fields.types.child)
    requires nonzero(records.paths.fields.part) requires nonzero(records.paths.entry) requires nonzero(records.paths.tag) {
    let discovered=scan_dataset_views(records,edges,false);
    if(discovered.error!=address()){return binding_error(discovered.error);}
    if(discovered.count!=edges.count){
        return binding_error(layout_error("view字段必须按各记录的实际活动载荷绑定真实不可变数据"));
    }
    if(edges.count==0u64){return binding_error(address());}
    let slots=first_binding_slots(edges.count);
    let bytes=slots*size_of<FirstBinding>();
    let scratch=alloc_bytes(bytes+edges.count*size_of<usize>());
    let selected=unsafe_address(address_bits(scratch)+bytes);
    let identities=FirstBindings(scratch,slots);
    initialize_first_bindings(identities);
    let result=bind_view_sources(records,declared,edges,host,identities,selected);
    if(result.failure.native==address()&&result.failure.source==address()){
        host.publish(host.context,selected,result.count);
    }
    free_bytes(scratch);
    return result.failure;
}

extern "C" usize dataset_view_source(ViewRecords records, u32 count, u32 record, Text name, ViewEdges edges) on cpu
    requires nonzero(records.paths.fields.types.inspect) requires nonzero(records.paths.fields.part)
    requires nonzero(records.paths.entry) requires nonzero(records.paths.tag) {
    if(record>=count||records.contains==0){return ~0u64;}
    let begin=u64(record)*records.stride;
    let start=begin/4u64;
    let words=unsafe_address(address_bits(records.data)+start*4u64);
    let length=(begin+records.stride+3u64)/4u64-start;
    let selected=field(records.layout,name,words,length,1,records.paths);
    if(selected.value==address()||records.paths.fields.types.inspect(selected.value).view==0){return ~0u64;}
    let index=exact_view_edge(edges,(begin+u64(selected.offset))/4u64);
    if(index==edges.count){return ~0u64;}
    return unsafe_position<ViewEdge>(view_edge(edges,index)).source;
}

extern "C" u32 encode_dataset_views(ViewEdges edges, usize base, ViewWords words, address context,
    cfn<ViewHeader,address,usize> header) on cpu requires nonzero(header) {
    usize index = lower_view_edge(edges, base);
    while (index < edges.count) {
        let edge = unsafe_position<ViewEdge>(view_edge(edges, index));
        let offset = edge.word - base;
        if (offset >= words.count) { break; }
        if (words.count - offset < 6u64) { return 0; }
        let destination = unsafe_address(address_bits(words.data) + offset * size_of<u32>());
        unsafe_position<ViewHeader>(destination) = header(context, edge.source);
        index += 1u64;
    }
    return 1;
}

struct FrameBindingEnds { u64 read; u64 atomic; u64 exclusive; };

FrameBinding frame_binding(FrameBindingIndex input, usize index) on cpu {
    let entry = unsafe_address(address_bits(input.bindings) + index * size_of<FrameBinding>());
    return unsafe_position<FrameBinding>(entry);
}

address frame_slot_at(address data, usize index) on cpu {
    return unsafe_address(address_bits(data) + index * size_of<usize>());
}

usize frame_ordered_argument(FrameBindingIndex input, usize index) on cpu {
    return unsafe_position<usize>(frame_slot_at(input.order, index));
}

FrameBinding frame_ordered_binding(FrameBindingIndex input, usize index) on cpu {
    return frame_binding(input, frame_ordered_argument(input, index));
}

u64 frame_binding_key(FrameBindingIndex input, usize argument) on cpu {
    let binding = frame_binding(input, argument);
    return (u64(binding.handle) << 32u64) | u64(binding.offset);
}

void sift_frame_bindings(FrameBindingIndex input, usize first, usize count) on cpu {
    let argument = frame_ordered_argument(input, first);
    let key = frame_binding_key(input, argument);
    usize root = first;
    while (root < count / 2u64) {
        usize child = 2u64 * root + 1u64;
        usize candidate = frame_ordered_argument(input, child);
        u64 candidate_key = frame_binding_key(input, candidate);
        if (child + 1u64 < count) {
            let right = frame_ordered_argument(input, child + 1u64);
            let right_key = frame_binding_key(input, right);
            if (candidate_key < right_key) {
                child += 1u64;
                candidate = right;
                candidate_key = right_key;
            }
        }
        if (key >= candidate_key) { break; }
        unsafe_position<usize>(frame_slot_at(input.order, root)) = candidate;
        root = child;
    }
    unsafe_position<usize>(frame_slot_at(input.order, root)) = argument;
}

void order_frame_bindings(FrameBindingIndex input) on cpu {
    usize root = input.count / 2u64;
    while (root != 0u64) {
        root -= 1u64;
        sift_frame_bindings(input, root, input.count);
    }
    usize end = input.count;
    while (end > 1u64) {
        end -= 1u64;
        let last = frame_slot_at(input.order, end);
        let first = frame_ordered_argument(input, 0u64);
        unsafe_position<usize>(input.order) = unsafe_position<usize>(last);
        unsafe_position<usize>(last) = first;
        sift_frame_bindings(input, 0u64, end);
    }
}

extern "C" FrameBindingPlan plan_frame_bindings(FrameBindingIndex input, FrameBindingHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.allocate_slots) {
    usize index = 0u64;
    while (index < input.count) {
        unsafe_position<usize>(frame_slot_at(input.order, index)) = index;
        index += 1u64;
    }
    order_frame_bindings(input);

    address slots = address();
    usize first = 0u64;
    while (first < input.count) {
        let handle = frame_ordered_binding(input, first).handle;
        usize end = first + 1u64;
        while (end < input.count && frame_ordered_binding(input, end).handle == handle) { end += 1u64; }
        if (end != first + 1u64) {
            if (address_bits(slots) == 0u64) {
                slots = host.allocate_slots(host.context, input.count);
                index = 0u64;
                while (index < input.count) {
                    unsafe_position<usize>(frame_slot_at(slots, index)) = index;
                    index += 1u64;
                }
            }

            let read_access = 1;
            let atomic_access = 4;
            FrameBindingEnds ends = FrameBindingEnds(0u64, 0u64, 0u64);
            usize owner = input.count;
            index = first;
            while (index < end) {
                let start = frame_ordered_binding(input, index).offset;
                // Empty intervals see the ends from earlier starts. At the same
                // start they behave as if visited before all nonempty intervals.
                let earlier = ends;
                while (index < end && frame_ordered_binding(input, index).offset == start) {
                    let argument = frame_ordered_argument(input, index);
                    let parameter = host.parameter(host.context, argument);
                    let seen = parameter.bytes == 0 ? earlier : ends;
                    let offset = u64(start);
                    let stop = offset + u64(parameter.bytes);
                    if (parameter.access == read_access) {
                        if (offset < max(seen.atomic, seen.exclusive)) { return FrameBindingPlan(0u64, 0); }
                        ends.read = max(ends.read, stop);
                    } else if (parameter.access == atomic_access) {
                        if (offset < max(seen.read, seen.exclusive)) { return FrameBindingPlan(0u64, 0); }
                        ends.atomic = max(ends.atomic, stop);
                    } else {
                        if (offset < max(max(seen.read, seen.atomic), seen.exclusive)) { return FrameBindingPlan(0u64, 0); }
                        ends.exclusive = max(ends.exclusive, stop);
                    }
                    owner = min(owner, argument);
                    index += 1u64;
                }
            }
            index = first;
            while (index < end) {
                let argument = frame_ordered_argument(input, index);
                unsafe_position<usize>(frame_slot_at(slots, argument)) = owner;
                index += 1u64;
            }
        }
        first = end;
    }

    if (address_bits(slots) == 0u64) { return FrameBindingPlan(input.count, 1); }
    usize owners = 0u64;
    index = 0u64;
    while (index < input.count) {
        let slot = frame_slot_at(slots, index);
        let owner = unsafe_position<usize>(slot);
        if (owner == index) {
            unsafe_position<usize>(slot) = owners;
            owners += 1u64;
        } else {
            unsafe_position<usize>(slot) = unsafe_position<usize>(frame_slot_at(slots, owner));
        }
        index += 1u64;
    }
    return FrameBindingPlan(owners, 1);
}

extern "C" usize frame_binding_owner(FrameBindingIndex input, usize start, usize slot) on cpu {
    if (address_bits(input.slots) == 0u64) { return start; }
    usize index = start;
    while (index < input.count && unsafe_position<usize>(frame_slot_at(input.slots, index)) != slot) {
        index += 1u64;
    }
    return index;
}

extern "C" usize frame_binding_lower(FrameBindingIndex input, usize handle) on cpu {
    usize first = 0u64;
    usize end = input.count;
    while (first < end) {
        let middle = first + (end - first) / 2u64;
        if (u64(frame_ordered_binding(input, middle).handle) < handle) { first = middle + 1u64; }
        else { end = middle; }
    }
    return first;
}

extern "C" FrameBindingRange frame_projected_fields(FrameBindingIndex input, usize start) on cpu {
    usize first = start;
    while (first < input.count) {
        let key = frame_ordered_binding(input, first);
        usize end = first + 1u64;
        while (end < input.count) {
            let next = frame_ordered_binding(input, end);
            if (key.handle != next.handle || key.offset != next.offset) { break; }
            end += 1u64;
        }
        if (key.offset != 0) { return FrameBindingRange(first, end); }
        first = end;
    }
    return FrameBindingRange(input.count, input.count);
}

struct StageWriteQuery { u64 start; u64 end; u64 base; u32 hit; };

extern "C" u32 visit_stage_write(address state, u32 first, u32 end) on cpu {
    let query = unsafe_position<StageWriteQuery>(state);
    if (query.end <= query.base + u64(first)) { return 0; }
    if (query.start < query.base + u64(end)) {
        unsafe_position<StageWriteQuery>(state).hit = 1;
        return 0;
    }
    return 1;
}

extern "C" bool stage_write_overlaps(usize argument, u32 binding_offset, u32 start, u32 bytes, StageWriteHost host)
    on cpu requires nonzero(host.visit) {
    StageWriteQuery query = StageWriteQuery(u64(start), u64(start) + u64(bytes), u64(binding_offset), 0);
    host.visit(host.context, argument, address_of(query), c_function(visit_stage_write));
    return query.hit != 0;
}

extern "C" bool frame_stage_write_overlaps(FrameBindingIndex input, usize handle, u32 start, u32 bytes, StageWriteHost host)
    on cpu requires nonzero(host.visit) {
    usize first = frame_binding_lower(input, handle);
    while (first < input.count) {
        let argument = frame_ordered_argument(input, first);
        let binding = frame_binding(input, argument);
        if (u64(binding.handle) != handle) { break; }
        if (stage_write_overlaps(argument, binding.offset, start, bytes, host)) { return true; }
        first += 1u64;
    }
    return false;
}

bool domain_same_storage(usize known, DomainSlot required, DomainAdmissionHost host) on cpu requires nonzero(host.identity) {
    if (known == required.original) { return true; }
    let value = host.identity(host.context, required.slot, 0);
    if (value.present == 0) { return false; }
    let prior = host.identity(host.context, known, 1);
    return prior.present != 0 && prior.key == value.key;
}

extern "C" BitRange domain_index_interval(address range, u64 index) on cpu {
    return unsafe_position<BitRange>(range);
}

bool domain_element_covers(DomainRangeFact known, DomainElementRequirement required, DomainAdmissionHost host) on cpu
    requires nonzero(host.elements) requires nonzero(host.slot) requires nonzero(host.interval) {
    let actual = RangeInput(known.intervals, known.count, host.interval);
    let bits = BitPattern(known.mask, known.value);
    if (required.index != 0) {
        let count = host.elements(host.context, host.slot(host.context, required.target).slot);
        let limit = count == 0 ? 0u64 : u64(count) - 1u64;
        let interval = BitRange(0u64, limit);
        let allowed = RangeInput(address_of(interval), u64(count != 0), c_function(domain_index_interval));
        return element_ranges_within(actual, allowed, 0u64, bits, BitPattern(0u64,0u64));
    }
    let allowed = RangeInput(required.fact.intervals, required.fact.count, host.interval);
    return element_ranges_within(actual, allowed, known.order_bias, bits, BitPattern(required.fact.mask,required.fact.value));
}

extern "C" DomainAdmission require_domain_facts(usize prefixes, usize elements, usize known, DomainAdmissionHost host) on cpu
    requires nonzero(host.slot) requires nonzero(host.identity) requires nonzero(host.elements)
    requires nonzero(host.prefix) requires nonzero(host.known_prefix) requires nonzero(host.element)
    requires nonzero(host.known_element) requires nonzero(host.interval) {
    usize index = 0u64;
    while (index < prefixes) {
        let required = host.prefix(host.context, index);
        let domain = host.slot(host.context, required.domain);
        let count = host.slot(host.context, required.count_binding);
        let start = u64(domain.offset) + u64(required.start);
        let end = start + u64(required.bytes);
        let word = u64(count.offset) + u64(required.word);
        usize prior = 0u64;
        while (prior < known) {
            let value = host.known_prefix(host.context, prior);
            if (value.present != 0 && u64(value.start) <= start && end <= u64(value.start) + u64(value.bytes)
                && u64(value.word) == word && domain_same_storage(value.domain, domain, host)
                && domain_same_storage(value.count_binding, count, host)) { break; }
            prior += 1u64;
        }
        if (prior == known) { return DomainAdmission(index, 1); }
        index += 1u64;
    }
    index = 0u64;
    while (index < elements) {
        let required = host.element(host.context, index);
        let location = host.slot(host.context, required.fact.binding);
        if (host.elements(host.context, location.slot) != 0) {
            let field = u64(location.offset) + u64(required.fact.offset);
            usize prior = 0u64;
            while (prior < known) {
                let value = host.known_element(host.context, prior);
                if (value.present != 0 && u64(value.offset) == field && value.scalar == required.fact.scalar
                    && domain_same_storage(value.binding, location, host) && domain_element_covers(value, required, host)) { break; }
                prior += 1u64;
            }
            if (prior == known) { return DomainAdmission(index, 2); }
        }
        index += 1u64;
    }
    return DomainAdmission(0u64, 0);
}

extern "C" usize find_domain_output(DomainOutputKey key, usize count, address context,
    cfn<DomainOutputKey,address,usize> known) on cpu requires nonzero(known) {
    usize index = 0u64;
    while (index < count) {
        let prior = known(context, index);
        if (prior.present != 0 && prior.binding == key.binding
            && prior.offset == key.offset && prior.scalar == key.scalar) { break; }
        index += 1u64;
    }
    return index;
}

extern "C" void publish_domain_facts(usize prefixes, usize elements, DomainPublicationHost host) on cpu
    requires nonzero(host.prefix) requires nonzero(host.element) requires nonzero(host.location)
    requires nonzero(host.count) requires nonzero(host.known_count) requires nonzero(host.known)
    requires nonzero(host.add_prefix) requires nonzero(host.put_element) {
    usize index = 0u64;
    while (index < prefixes) {
        let source = host.prefix(host.context, index);
        let domain = host.location(host.context, source.domain);
        let count = host.location(host.context, source.count_binding);
        host.add_prefix(host.context, DomainPrefix(domain.binding, count.binding,
            domain.offset + source.start, source.bytes, count.offset + source.word, 1));
        index += 1u64;
    }
    index = 0u64;
    while (index < elements) {
        let source = host.element(host.context, index);
        let location = host.location(host.context, source.fact.binding);
        let word = location.offset + source.fact.offset;
        let count = source.index == 0 ? 0 : host.count(host.context, source.target);
        let upper = count == 0 ? 0u64 : u64(count) - 1u64;
        let key = DomainOutputKey(location.binding, word, source.fact.scalar, 1);
        let at = find_domain_output(key, host.known_count(host.context), host.context, host.known);
        host.put_element(host.context, DomainElementPublication(index, at, location.binding,
            upper, word, u32(count != 0)));
        index += 1u64;
    }
}

extern "C" void bound_domain_completion(DomainCompletionRanges input, address output,
    cfn<void,address,BitRange> push) on cpu requires nonzero(push) {
    u64 last = ~0u64;
    if (input.limit_count != 0u64) {
        u32 limit = ~0;
        usize index = 0u64;
        while (index < input.limit_count) {
            let source = unsafe_address(address_bits(input.limits) + index * size_of<u32>());
            limit = min(limit, unsafe_position<u32>(source));
            index += 1u64;
        }
        if (limit == 0) { return; }
        last = u64(limit) - 1u64;
    }
    usize index = 0u64;
    while (index < input.count) {
        let source = unsafe_address(address_bits(input.intervals) + index * size_of<BitRange>());
        let interval = unsafe_position<BitRange>(source);
        let upper = min(interval.upper, last);
        if (input.limit_count == 0u64 || interval.lower <= upper) {
            push(output, BitRange(interval.lower, upper));
        }
        index += 1u64;
    }
}

extern "C" usize domain_alias_capacity(usize count) on cpu {
    return first_binding_slots(count);
}

extern "C" usize record_domain_alias(DomainAliasTable table, usize identity, usize source) on cpu {
    return first_binding(FirstBindings(table.data, table.count), identity, source);
}

extern "C" usize resolve_domain_alias(DomainAliasTable table, usize identity, usize missing) on cpu {
    if (table.count == 0u64) { return missing; }
    let entry = first_binding_entry(FirstBindings(table.data, table.count), identity);
    let encoded = unsafe_position<FirstBinding>(entry).entry;
    return encoded == 0u64 ? missing : encoded - 1u64;
}

usize domain_remap_index(DomainRemapSpan group, usize slot) on cpu {
    return unsafe_position<usize>(frame_slot_at(group.data, slot));
}

extern "C" bool count_domain_destinations(DomainRemapGroups groups, DomainRemapSpan counts) on cpu
    requires nonzero(groups.group) {
    usize part = 0u64;
    while (part < groups.count) {
        let group = groups.group(groups.data, part);
        usize slot = 0u64;
        while (slot < group.count) {
            let old = domain_remap_index(group, slot);
            if (old >= counts.count) { return false; }
            let remaining = frame_slot_at(counts.data, old);
            unsafe_position<usize>(remaining) += 1u64;
            slot += 1u64;
        }
        part += 1u64;
    }
    return true;
}

extern "C" bool transfer_domain_destinations(DomainRemapGroups groups, address counts, address output,
    cfn<u32,address,usize,usize,u32> deliver) on cpu requires nonzero(groups.group) requires nonzero(deliver) {
    usize part = 0u64;
    while (part < groups.count) {
        let group = groups.group(groups.data, part);
        usize slot = 0u64;
        while (slot < group.count) {
            let source = domain_remap_index(group, slot);
            let remaining = frame_slot_at(counts, source);
            let uses = unsafe_position<usize>(remaining);
            if (deliver(output, source, part, u32(uses == 1u64)) == 0) { return false; }
            unsafe_position<usize>(remaining) = uses - 1u64;
            slot += 1u64;
        }
        part += 1u64;
    }
    return true;
}

DomainDestination domain_destination(DomainRemapSpan values, usize index) on cpu {
    let entry = unsafe_address(address_bits(values.data) + index * size_of<DomainDestination>());
    return unsafe_position<DomainDestination>(entry);
}

usize domain_part_end(DomainRemapSpan values, usize first, usize part) on cpu {
    usize end = first + 1u64;
    while (end < values.count && domain_destination(values, end).part == part) { end += 1u64; }
    return end;
}

void route_domain_prefix(usize source, DomainRemapSpan domains, DomainRemapSpan counts, DomainRoutingHost host)
    on cpu requires nonzero(host.prefix) {
    usize domain = 0u64;
    usize count = 0u64;
    while (domain < domains.count && count < counts.count) {
        let domain_part = domain_destination(domains, domain).part;
        let count_part = domain_destination(counts, count).part;
        if (domain_part < count_part) { domain = domain_part_end(domains, domain, domain_part); }
        else if (domain_part > count_part) { count = domain_part_end(counts, count, count_part); }
        else {
            let domain_end = domain_part_end(domains, domain, domain_part);
            let count_end = domain_part_end(counts, count, count_part);
            usize from = domain;
            while (from < domain_end) {
                let destination = domain_destination(domains, from);
                usize to = count;
                while (to < count_end) {
                    host.prefix(host.context, source, destination, domain_destination(counts, to));
                    to += 1u64;
                }
                from += 1u64;
            }
            domain = domain_end;
            count = count_end;
        }
    }
}

extern "C" void route_domain_relations(usize count, DomainRoutingHost host) on cpu
    requires nonzero(host.relation) requires nonzero(host.destinations)
    requires nonzero(host.prefix) requires nonzero(host.element) {
    usize index = 0u64;
    while (index < count) {
        let relation = host.relation(host.context, index);
        let destinations = host.destinations(host.context, relation.domain);
        if (relation.prefix != 0) {
            route_domain_prefix(index, destinations, host.destinations(host.context, relation.count_binding), host);
        } else {
            usize slot = 0u64;
            while (slot < destinations.count) {
                host.element(host.context, index, domain_destination(destinations, slot), u32(slot + 1u64 == destinations.count));
                slot += 1u64;
            }
        }
        index += 1u64;
    }
}

struct ProjectedFactKey { u64 hash; usize root; usize count_root; usize fact; u32 prefix; };
struct ProjectedField { DomainOutputLocation location; usize next; u32 present; };

u64 frame_fact_hash(u64 hash, u64 value) on cpu {
    return (hash ^ value) * 0x100000001b3u64;
}

u64 frame_range_hash(u64 hash, DomainRangeFact range, FrameInputHost host) on cpu requires nonzero(host.interval) {
    u64 result = frame_fact_hash(frame_fact_hash(hash, u64(range.offset)), u64(range.scalar));
    result = frame_fact_hash(frame_fact_hash(result, range.mask), range.value);
    usize index = 0u64;
    while (index < range.count) {
        let interval = host.interval(range.intervals, index);
        result = frame_fact_hash(frame_fact_hash(result, interval.lower), interval.upper);
        index += 1u64;
    }
    return result;
}

bool same_frame_range(DomainRangeFact left, DomainRangeFact right, FrameInputHost host) on cpu requires nonzero(host.interval) {
    if (left.offset != right.offset || left.scalar != right.scalar || left.mask != right.mask
        || left.value != right.value || left.count != right.count) { return false; }
    usize index = 0u64;
    while (index < left.count) {
        let a = host.interval(left.intervals, index);
        let b = host.interval(right.intervals, index);
        if (a.lower != b.lower || a.upper != b.upper) { return false; }
        index += 1u64;
    }
    return true;
}

bool remember_frame_fact(address table, usize slots, ProjectedFactKey key, FrameInputHost host) on cpu
    requires nonzero(host.prefix) requires nonzero(host.range) requires nonzero(host.interval) {
    let mask = slots - 1u64;
    usize index = (key.hash ^ (key.hash >> 32u64)) & mask;
    while (true) {
        let position = unsafe_address(address_bits(table) + index * size_of<ProjectedFactKey>());
        let stored = unsafe_position<ProjectedFactKey>(position);
        if (stored.fact == 0u64) {
            unsafe_position<ProjectedFactKey>(position) = key;
            return true;
        }
        if (stored.hash == key.hash && stored.root == key.root && stored.count_root == key.count_root
            && stored.prefix == key.prefix) {
            if (key.prefix != 0) {
                let a = host.prefix(host.context, key.fact - 1u64);
                let b = host.prefix(host.context, stored.fact - 1u64);
                if (a.start == b.start && a.bytes == b.bytes && a.word == b.word) { return false; }
            } else if (same_frame_range(host.range(host.context, key.fact - 1u64).fact,
                                        host.range(host.context, stored.fact - 1u64).fact, host)) { return false; }
        }
        index = (index + 1u64) & mask;
    }
}

ProjectedField next_frame_input_field(DomainRemapSpan fields, usize from, u32 offset, u32 width,
    StageWriteHost writes, bool must_survive) on cpu requires nonzero(writes.visit) {
    usize index = from;
    while (index < fields.count) {
        let at = unsafe_address(address_bits(fields.data) + index * size_of<FrameInputField>());
        let field = unsafe_position<FrameInputField>(at);
        index += 1u64;
        if (field.start <= offset && u64(offset) + u64(width) <= u64(field.start) + u64(field.bytes)) {
            let local = offset - field.start;
            if (!must_survive || !stage_write_overlaps(field.binding, 0, local, width, writes)) {
                return ProjectedField(DomainOutputLocation(field.binding, local), index, 1);
            }
        }
    }
    return ProjectedField(DomainOutputLocation(0u64, 0), fields.count, 0);
}

void add_frame_input_prefix(DomainOutputLocation domain, DomainOutputLocation count, u32 bytes,
    FrameInputHost host) on cpu requires nonzero(host.add_prefix) {
    host.add_prefix(host.context, DomainPrefix(domain.binding, count.binding, domain.offset, bytes, count.offset, 1));
}

void project_frame_prefix(DomainPrefix prefix, DomainRemapSpan domains, DomainRemapSpan counts,
    StageWriteHost writes, FrameInputHost host) on cpu
    requires nonzero(writes.visit) requires nonzero(host.add_prefix) requires nonzero(host.allocate) {
    let first = next_frame_input_field(domains, 0u64, prefix.start, prefix.bytes, writes, false);
    if (first.present == 0) { return; }
    let first_count = next_frame_input_field(counts, 0u64, prefix.word, 4, writes, true);
    if (first_count.present == 0) { return; }
    add_frame_input_prefix(first.location, first_count.location, prefix.bytes, host);
    ProjectedField domain = next_frame_input_field(domains, first.next, prefix.start, prefix.bytes, writes, false);
    ProjectedField count = next_frame_input_field(counts, first_count.next, prefix.word, 4, writes, true);
    if (domain.present == 0 || count.present == 0) {
        while (count.present != 0) {
            add_frame_input_prefix(first.location, count.location, prefix.bytes, host);
            count = next_frame_input_field(counts, count.next, prefix.word, 4, writes, true);
        }
        while (domain.present != 0) {
            add_frame_input_prefix(domain.location, first_count.location, prefix.bytes, host);
            domain = next_frame_input_field(domains, domain.next, prefix.start, prefix.bytes, writes, false);
        }
        return;
    }

    let row_bytes = size_of<DomainOutputLocation>();
    let cache = host.allocate(host.context, counts.count * (row_bytes / size_of<u64>()), 1);
    usize cached = 0u64;
    while (count.present != 0) {
        unsafe_position<DomainOutputLocation>(unsafe_address(address_bits(cache) + cached * row_bytes)) = count.location;
        cached += 1u64;
        add_frame_input_prefix(first.location, count.location, prefix.bytes, host);
        count = next_frame_input_field(counts, count.next, prefix.word, 4, writes, true);
    }
    while (domain.present != 0) {
        add_frame_input_prefix(domain.location, first_count.location, prefix.bytes, host);
        usize index = 0u64;
        while (index < cached) {
            let location = unsafe_position<DomainOutputLocation>(unsafe_address(address_bits(cache) + index * row_bytes));
            add_frame_input_prefix(domain.location, location, prefix.bytes, host);
            index += 1u64;
        }
        domain = next_frame_input_field(domains, domain.next, prefix.start, prefix.bytes, writes, false);
    }
}

extern "C" void project_frame_input_facts(usize count, StageWriteHost writes, FrameInputHost host) on cpu
    requires nonzero(writes.visit) requires nonzero(host.source) requires nonzero(host.fields)
    requires nonzero(host.prefix) requires nonzero(host.range) requires nonzero(host.interval)
    requires nonzero(host.allocate) requires nonzero(host.add_prefix) requires nonzero(host.add_range) {
    let missing = ~0u64;
    let slots = first_binding_slots(count);
    address seen = address();
    usize index = 0u64;
    while (index < count) {
        let at = index;
        index += 1u64;
        let prefix = host.prefix(host.context, at);
        if (prefix.present != 0) {
            let root = host.source(host.context, prefix.domain);
            if (root == missing) { continue; }
            let count_root = host.source(host.context, prefix.count_binding);
            if (count_root == missing) { continue; }
            if (address_bits(seen) == 0u64) {
                seen = host.allocate(host.context, slots * (size_of<ProjectedFactKey>() / size_of<u64>()), 0);
            }
            let identity = frame_fact_hash(frame_fact_hash(0xcbf29ce484222325u64, root), count_root);
            let hash = frame_fact_hash(frame_fact_hash(frame_fact_hash(identity, u64(prefix.start)), u64(prefix.bytes)), u64(prefix.word));
            if (remember_frame_fact(seen, slots, ProjectedFactKey(hash, root, count_root, index, 1), host)) {
                project_frame_prefix(prefix, host.fields(host.context, root), host.fields(host.context, count_root),
                    writes, host);
            }
        } else {
            let range = host.range(host.context, at);
            let root = host.source(host.context, range.fact.binding);
            if (root == missing) { continue; }
            if (address_bits(seen) == 0u64) {
                seen = host.allocate(host.context, slots * (size_of<ProjectedFactKey>() / size_of<u64>()), 0);
            }
            let hash = frame_range_hash(frame_fact_hash(0xcbf29ce484222325u64, root), range.fact, host);
            if (!remember_frame_fact(seen, slots, ProjectedFactKey(hash, root, 0u64, index, 0), host)) { continue; }
            let fields = host.fields(host.context, root);
            ProjectedField field = next_frame_input_field(fields, 0u64, range.fact.offset, range.width, writes, true);
            while (field.present != 0) {
                host.add_range(host.context, at, field.location);
                field = next_frame_input_field(fields, field.next, range.fact.offset, range.width, writes, true);
            }
        }
    }
}

i32 compare_domain_word(u64 left, u64 right) on cpu {
    if (left == right) { return i32(0); }
    return left < right ? i32(-1) : i32(1);
}

i32 compare_domain_prefix(DomainPrefix a, DomainPrefix b) on cpu {
    if (a.domain != b.domain) { return compare_domain_word(a.domain, b.domain); }
    if (a.start != b.start) { return compare_domain_word(u64(a.start), u64(b.start)); }
    if (a.bytes != b.bytes) { return compare_domain_word(u64(a.bytes), u64(b.bytes)); }
    if (a.count_binding != b.count_binding) { return compare_domain_word(a.count_binding, b.count_binding); }
    return compare_domain_word(u64(a.word), u64(b.word));
}

i32 compare_domain_range(DomainRangeFact a, DomainRangeFact b, DomainOrderHost host) on cpu
    requires nonzero(host.interval) {
    if (a.binding != b.binding) { return compare_domain_word(a.binding, b.binding); }
    if (a.offset != b.offset) { return compare_domain_word(u64(a.offset), u64(b.offset)); }
    if (a.scalar != b.scalar) { return compare_domain_word(u64(a.scalar), u64(b.scalar)); }
    let count = min(a.count, b.count);
    usize index = 0u64;
    while (index < count) {
        let left = host.interval(a.intervals, index);
        let right = host.interval(b.intervals, index);
        if (left.lower != right.lower) { return compare_domain_word(left.lower, right.lower); }
        if (left.upper != right.upper) { return compare_domain_word(left.upper, right.upper); }
        index += 1u64;
    }
    if (a.count != b.count) { return compare_domain_word(a.count, b.count); }
    if (a.mask != b.mask) { return compare_domain_word(a.mask, b.mask); }
    return compare_domain_word(a.value, b.value);
}

i32 compare_domain_relation(usize left, usize right, DomainOrderHost host) on cpu
    requires nonzero(host.prefix) requires nonzero(host.range) requires nonzero(host.interval) {
    let a = host.prefix(host.context, left);
    let b = host.prefix(host.context, right);
    if (a.present != b.present) { return compare_domain_word(u64(b.present), u64(a.present)); }
    if (a.present != 0) { return compare_domain_prefix(a, b); }
    return compare_domain_range(host.range(host.context, left), host.range(host.context, right), host);
}

bool domain_relation_precedes(usize left, usize right, DomainOrderHost host) on cpu
    requires nonzero(host.prefix) requires nonzero(host.range) requires nonzero(host.interval) {
    let order = compare_domain_relation(left, right, host);
    return order < i32(0) || (order == i32(0) && left < right);
}

// The scratch heap contains source positions. Equal facts retain their original order.
void sift_domain_order(address entries, usize root_at, usize count, DomainOrderHost host) on cpu
    requires nonzero(host.prefix) requires nonzero(host.range) requires nonzero(host.interval) {
    let entry = unsafe_position<usize>(frame_slot_at(entries, root_at));
    usize root = root_at;
    while (root < count / 2u64) {
        usize child = root * 2u64 + 1u64;
        usize candidate = unsafe_position<usize>(frame_slot_at(entries, child));
        if (child + 1u64 < count) {
            let alternate = unsafe_position<usize>(frame_slot_at(entries, child + 1u64));
            if (domain_relation_precedes(candidate, alternate, host)) {
                child += 1u64;
                candidate = alternate;
            }
        }
        if (!domain_relation_precedes(entry, candidate, host)) { break; }
        unsafe_position<usize>(frame_slot_at(entries, root)) = candidate;
        root = child;
    }
    unsafe_position<usize>(frame_slot_at(entries, root)) = entry;
}

void sort_domain_order(usize count, DomainOrderHost host) on cpu
    requires nonzero(host.prefix) requires nonzero(host.range) requires nonzero(host.interval)
    requires nonzero(host.allocate) requires nonzero(host.exchange) {
    let entries = host.allocate(host.context, count);
    usize index = 0u64;
    while (index < count) {
        unsafe_position<usize>(frame_slot_at(entries, index)) = index;
        index += 1u64;
    }
    usize root = count / 2u64;
    while (root != 0u64) {
        root -= 1u64;
        sift_domain_order(entries, root, count, host);
    }
    usize end = count;
    while (end > 1u64) {
        end -= 1u64;
        let last = frame_slot_at(entries, end);
        let first = unsafe_position<usize>(entries);
        unsafe_position<usize>(entries) = unsafe_position<usize>(last);
        unsafe_position<usize>(last) = first;
        sift_domain_order(entries, 0u64, end, host);
    }
    // Apply destination-to-source cycles to the actual owned rows.
    index = 0u64;
    while (index < count) {
        usize left = index;
        usize right = unsafe_position<usize>(frame_slot_at(entries, left));
        while (right != index) {
            host.exchange(host.context, left, right);
            unsafe_position<usize>(frame_slot_at(entries, left)) = left;
            left = right;
            right = unsafe_position<usize>(frame_slot_at(entries, left));
        }
        unsafe_position<usize>(frame_slot_at(entries, left)) = left;
        index += 1u64;
    }
}

extern "C" void order_domain_relations(usize count, u32 unique, DomainOrderHost host) on cpu
    requires nonzero(host.prefix) requires nonzero(host.range) requires nonzero(host.interval)
    requires nonzero(host.allocate) requires nonzero(host.exchange) requires nonzero(host.truncate) {
    if (count < 2u64) { return; }
    usize index = 1u64;
    bool duplicate = false;
    while (index < count) {
        let order = compare_domain_relation(index - 1u64, index, host);
        if (order > i32(0)) { break; }
        duplicate = duplicate || order == i32(0);
        index += 1u64;
    }
    let ordered = index == count;
    if (!ordered) { sort_domain_order(count, host); }
    if (unique == 0 || (ordered && !duplicate)) { return; }

    usize kept = 1u64;
    index = 1u64;
    while (index < count) {
        if (compare_domain_relation(kept - 1u64, index, host) != i32(0)) {
            if (kept != index) { host.exchange(host.context, kept, index); }
            kept += 1u64;
        }
        index += 1u64;
    }
    if (kept != count) { host.truncate(host.context, kept); }
}

extern "C" usize route_task_relations(usize count, u32 transfer, TaskRelationHost host) on cpu
    requires nonzero(host.relation) requires nonzero(host.lookup) requires nonzero(host.emit) {
    usize moved = 0u64;
    usize index = 0u64;
    while (index < count) {
        let relation = host.relation(host.context, index);
        let domain = host.lookup(host.context, relation.domain);
        TaskRelationTarget endpoint = domain;
        if (relation.prefix != 0 && relation.count_binding != relation.domain) {
            endpoint = host.lookup(host.context, relation.count_binding);
        }
        let complete = domain.present != 0 && endpoint.present != 0;
        let selected = domain.present != 0 || endpoint.present != 0;
        if (complete || (transfer != 0 && selected)) {
            let edit = TaskRelationEdit(index, domain.binding, endpoint.binding, u32(complete));
            if (host.emit(host.context, edit) == 0) { return moved; }
            moved += u64(complete);
        }
        index += 1u64;
    }
    return moved;
}

struct TaskPayloadPosition { address data; usize owner; usize byte; };

address task_payload_at(address data, usize byte) on cpu {
    return unsafe_address(address_bits(data) + byte);
}

u32 task_payload_alignment(u32 size, u32 alignment) on cpu {
    return (size + alignment - 1) & ~(alignment - 1);
}

bool task_borrowed_field(Text name, Text marker) on cpu {
    return name.length >= marker.length && same_name(Text(name.bytes, marker.length), marker);
}

TaskPayloadStatus visit_task_payload(address value, TaskPayloadPosition position, usize base, inout TaskSelection state, TaskPayloadHost host) on cpu
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.fields.types.child)
    requires nonzero(host.paths.entry) requires nonzero(host.shape)
    requires nonzero(host.consumed) requires nonzero(host.dataset) {
    let here = task_payload_at(position.data, base);
    let shape = host.shape(value);
    if (host.consumed(host.context, here, shape.size) != 0) { return TaskPayloadStatus::Complete; }
    let node = host.paths.fields.types.inspect(value);
    if (node.dataset != 0) {
        let slot = read_packed_value(here, 4);
        if (host.shared == 0) {
            remember_task_word(state,here,position.owner,position.byte+base,slot);
        }
        if (select_task_member(state,slot,0) == 0) { return TaskPayloadStatus::Complete; }
        let storage = host.dataset(host.context,slot);
        if (host.shared == 0 && storage.owned == 0) { return TaskPayloadStatus::OwnedStorage; }
        if (storage.element == address()) { return TaskPayloadStatus::CpuStorage; }
        if (contains(storage.element,Property::Borrows,host.paths.fields.types) != 0) {
            return TaskPayloadStatus::CrossBorrow;
        }
        if (storage.count == 0 || contains(storage.element,Property::Dataset,host.paths.fields.types) == 0) {
            return TaskPayloadStatus::Complete;
        }
        for (index in 0..storage.count) {
            let byte = u64(index) * u64(storage.stride);
            let child = TaskPayloadPosition(task_payload_at(storage.data, byte), slot, byte);
            let status = visit_task_payload(storage.element,child,0u64,state,host);
            if (status != TaskPayloadStatus::Complete) { return status; }
        }
    } else if (node.array != 0) {
        let element = host.paths.fields.types.child(value, Child::Array, 0u64);
        let inner = host.paths.fields.types.inspect(element);
        let stride = task_payload_alignment(host.shape(element).size, inner.alignment);
        for (index in 0..node.count) {
            let byte = base + u64(index) * u64(stride);
            let status = visit_task_payload(element,position,byte,state,host);
            if (status != TaskPayloadStatus::Complete) { return status; }
        }
    } else if (node.variants != 0u64) {
        let tag = read_packed_value(here, shape.tag_bytes);
        usize index = 0u64;
        while (index < node.variants) {
            let variant = host.paths.entry(value, Child::Variant, index);
            if (u64(variant.discriminant) == tag) {
                let byte = base + u64(task_payload_alignment(4, node.alignment));
                return visit_task_payload(variant.part.value, position,byte,state,host);
            }
            index += 1u64;
        }
        return TaskPayloadStatus::InvalidTag;
    } else {
        usize index = 0u64;
        while (index < node.fields) {
            let field = host.paths.entry(value, Child::Field, index);
            if (!task_borrowed_field(field.name, host.borrowed_field)
                && contains(field.part.value, Property::Dataset, host.paths.fields.types) != 0) {
                let status = visit_task_payload(field.part.value,position,base+u64(field.part.offset),state,host);
                if (status != TaskPayloadStatus::Complete) { return status; }
            }
            index += 1u64;
        }
    }
    return TaskPayloadStatus::Complete;
}

extern "C" TaskPayloadStatus select_task_payload(address value, address data, TaskPayloadHost host) on cpu
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.fields.types.child)
    requires nonzero(host.paths.entry) requires nonzero(host.shape)
    requires nonzero(host.consumed) requires nonzero(host.dataset) {
    if (contains(value, Property::Dataset, host.paths.fields.types) == 0) { return TaskPayloadStatus::Complete; }
    let root = TaskPayloadPosition(data, ~0u64, 0u64);
    TaskSelection state = unsafe_position<TaskSelection>(host.selection);
    let status = visit_task_payload(value,root,0u64,state,host);
    unsafe_position<TaskSelection>(host.selection) = state;
    return status;
}

enum TaskPacketKind:u32 { Position=0; Dataset=1; };
enum TaskPacketAccess:u32 { Read=0; Write=1; InOut=2; };
enum TaskPacketStatus:u32 { End=0; Ready=1; Invalid=2; };
struct TaskPacketInput { address layout; Text bytes; Text prefix; usize index; TaskPacketKind kind; };
struct TaskPacketLoan {
    usize next; usize layout; usize ready; usize root; usize count; usize stride; usize offset;
    TaskPacketAccess access; u32 has_ready; u32 pointer; TaskPacketStatus status;
};
struct TaskPacketNumber { usize value; usize next; u32 valid; };

TaskPacketNumber task_packet_number(Text name, usize first) on cpu {
    usize next = first;
    if (next < name.length && path_byte(name,next) == u8(43)) { next += 1u64; }
    let begin = next;
    usize value = 0u64;
    while (next < name.length) {
        let byte = path_byte(name,next);
        if (byte == u8(58)) { break; }
        if (byte < u8(48) || byte > u8(57)) { return TaskPacketNumber(0u64,next,0); }
        let digit = u64(byte-u8(48));
        if (value > (~0u64-digit)/10u64) { return TaskPacketNumber(0u64,next,0); }
        value = value*10u64+digit;
        next += 1u64;
    }
    return TaskPacketNumber(value,next,u32(next != begin));
}

usize task_packet_separator(Text name,usize first) on cpu {
    usize separator=first;
    while(separator<name.length && path_byte(name,separator)!=u8(58)) { separator+=1u64; }
    return separator;
}

void relocate_task_position(address type,usize field,Text name,usize base,Text prefix,LinkedTaskTypes host) on cpu
    requires nonzero(host.replace) {
    let separator=task_packet_separator(name,prefix.length);
    if(separator==name.length) { return; }
    let first=separator+1u64;
    let layout=task_packet_number(name,first);
    if(layout.valid==0) { return; }
    usize id=base+layout.value;
    array<u8,20> digits=array<u8,20>(u8(0));
    u32 start=19;
    for(index in 0..20) {
        start=19-index;
        digits[start]=u8(48u64+id%10u64);
        id/=10u64;
        if(id==0u64) { break; }
    }
    let text=Text(task_payload_at(address_of(digits[0]),u64(start)),20u64-u64(start));
    host.replace(type,field,first,layout.next,text);
}

extern "C" void relocate_task_positions(address types,usize count,usize base,Text prefix,LinkedTaskTypes host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.field) requires nonzero(host.replace) {
    array<u8,15> task_name="@task_arguments";
    usize index=0u64;
    while(index<count) {
        let type=host.inspect(types,index);
        if(same_name(type.name,Text(address_of(task_name[0]),15u64))) {
            usize field=0u64;
            while(field<type.fields) {
                let name=host.field(type.value,field);
                if(task_borrowed_field(name,prefix)) {
                    relocate_task_position(type.value,field,name,base,prefix,host);
                }
                field+=1u64;
            }
        }
        index+=1u64;
    }
}

TaskPacketAccess task_packet_access(Text mode, TaskPacketKind kind, inout TaskPacketStatus status) on cpu {
    array<u8,5> inout_mode = "inout";
    if (same_name(mode,Text(address_of(inout_mode[0]),5u64))) { return TaskPacketAccess::InOut; }
    if (kind == TaskPacketKind::Position) { return TaskPacketAccess::Write; }
    array<u8,4> read_mode = "read";
    if (same_name(mode,Text(address_of(read_mode[0]),4u64))) { return TaskPacketAccess::Read; }
    array<u8,5> write_mode = "write";
    if (!same_name(mode,Text(address_of(write_mode[0]),5u64))) { status = TaskPacketStatus::Invalid; }
    return TaskPacketAccess::Write;
}

usize task_packet_value(Text bytes, usize offset, u32 size, inout TaskPacketStatus status) on cpu {
    if (offset > bytes.length || u64(size) > bytes.length-offset || size > 8) {
        status = TaskPacketStatus::Invalid;
        return 0u64;
    }
    return read_packed_value(task_payload_at(bytes.bytes,offset),size);
}

TaskPacketLoan task_packet_loan(TaskPacketInput input, PathEntry entry, usize next, TaskPacketHost host) on cpu
    requires nonzero(host.cell) {
    TaskPacketLoan loan = TaskPacketLoan(next,0u64,0u64,0u64,0u64,0u64,0u64,
        TaskPacketAccess::Read,0,0,TaskPacketStatus::Invalid);
    let name = entry.name;
    let begin = input.prefix.length;
    let separator = task_packet_separator(name,begin);
    if (separator == name.length) { return loan; }
    let layout = task_packet_number(name,separator+1u64);
    if (layout.valid == 0) { return loan; }
    loan.layout = layout.value;
    if (layout.next < name.length) {
        let ready = task_packet_number(name,layout.next+1u64);
        if (ready.valid == 0 || ready.next != name.length) { return loan; }
        loan.ready = ready.value;
        loan.has_ready = 1;
    }
    TaskPacketStatus status = TaskPacketStatus::Ready;
    loan.access = task_packet_access(Text(task_payload_at(name.bytes,begin),separator-begin),input.kind,status);
    let start = u64(entry.part.offset);
    if (input.kind == TaskPacketKind::Position) {
        loan.root = task_packet_value(input.bytes,start,8,status);
        loan.pointer = 1;
    } else {
        let root = host.cell(entry.part.value,0u64);
        let count = host.cell(entry.part.value,1u64);
        let stride = host.cell(entry.part.value,2u64);
        let offset = host.cell(entry.part.value,3u64);
        loan.root = task_packet_value(input.bytes,start+u64(root.offset),root.size,status);
        loan.count = task_packet_value(input.bytes,start+u64(count.offset),count.size,status);
        loan.stride = task_packet_value(input.bytes,start+u64(stride.offset),stride.size,status);
        loan.offset = task_packet_value(input.bytes,start+u64(offset.offset),offset.size,status);
        loan.pointer = root.pointer;
    }
    loan.status = status;
    return loan;
}

TaskPacketLoan next_task_packet_loan(TaskPacketInput input, TaskPacketHost host) on cpu
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.entry)
    requires nonzero(host.cell) {
    let count = host.paths.fields.types.inspect(input.layout).fields;
    usize index = input.index;
    while (index < count) {
        let entry = host.paths.entry(input.layout,Child::Field,index);
        index += 1u64;
        if (task_borrowed_field(entry.name,input.prefix)) {
            return task_packet_loan(input,entry,index,host);
        }
    }
    return TaskPacketLoan(index,0u64,0u64,0u64,0u64,0u64,0u64,TaskPacketAccess::Read,
        0,0,TaskPacketStatus::End);
}

extern "C" address realloc(address memory, usize bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address memory) on cpu from "ucrtbase.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct TaskWord { usize parent; usize byte; usize slot; };

address resize_task_storage(address memory, usize bytes) on cpu {
    let updated = realloc(memory,bytes);
    if (updated == address()) { abort(); }
    return updated;
}

struct ReadyTaskParts { address parts; usize count; usize capacity; };

extern "C" void append_ready_task_part(address context, u32 offset, address value) on cpu {
    ReadyTaskParts parts = unsafe_position<ReadyTaskParts>(context);
    if (parts.count == parts.capacity) {
        parts.capacity = max(4u64, parts.capacity * 2u64);
        parts.parts = resize_task_storage(parts.parts, parts.capacity * 16u64);
    }
    unsafe_position<TypePart>(task_payload_at(parts.parts, parts.count * 16u64)) = TypePart(value,offset);
    parts.count += 1u64;
    unsafe_position<ReadyTaskParts>(context) = parts;
}

u32 task_result_parts(address layout, TaskPacketLoan loan, TaskResultPacket packet,
    FieldHost host, inout ReadyTaskParts parts) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child) requires nonzero(host.part) {
    usize index = loan.ready;
    return walk_task_output_owners(layout,0,host,TaskOwnerFlags(packet.flags,packet.flag_stride),
        index,address_of(parts),c_function(append_ready_task_part)) ? 1 : 2;
}

u32 visit_task_result(address layout, address data, bool remember, TypeHost types, TaskResultSink sink) on cpu
    requires nonzero(types.inspect) requires nonzero(types.child) requires nonzero(sink.visit) {
    if (remember && contains(layout,Property::Dataset,types) == 0) { return 1; }
    return sink.visit(sink.context,TaskResultPosition(layout,data),TaskResultAction::Gather);
}

u32 task_result_position(TaskResultPacket packet, TaskPacketLoan loan, u32 success, bool remember,
    TaskResultLayout host, TaskResultSink sink) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.fields.part) requires nonzero(host.type_at) requires nonzero(sink.visit) {
    let layout = host.type_at(packet.types,loan.layout);
    let base = unsafe_address(loan.root);
    if (success == 0) {
        return sink.visit(sink.context,TaskResultPosition(layout,base),TaskResultAction::Consume);
    }
    let types = host.packet.paths.fields.types;
    if (loan.has_ready == 0) { return visit_task_result(layout,base,remember,types,sink); }
    ReadyTaskParts parts = ReadyTaskParts(address(),0u64,0u64);
    u32 status = task_result_parts(layout,loan,packet,host.packet.paths.fields,parts);
    usize index = 0u64;
    while (status == 1 && index < parts.count) {
        let part = unsafe_position<TypePart>(task_payload_at(parts.parts,index*16u64));
        status = visit_task_result(part.value,task_payload_at(base,u64(part.offset)),remember,types,sink);
        index += 1u64;
    }
    free(parts.parts);
    return status;
}

u32 task_result_positions(TaskResultPacket packet, u32 success, bool remember,
    TaskResultLayout host, TaskResultSink sink) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.fields.part) requires nonzero(host.packet.paths.entry)
    requires nonzero(host.packet.cell) requires nonzero(host.type_at) requires nonzero(sink.visit) {
    TaskPacketInput input = TaskPacketInput(packet.layout,packet.input,packet.position_prefix,0u64,TaskPacketKind::Position);
    while (true) {
        let loan = next_task_packet_loan(input,host.packet);
        if (loan.status == TaskPacketStatus::End) { return 1; }
        if (loan.status == TaskPacketStatus::Invalid) { return 2; }
        let status = task_result_position(packet,loan,success,remember,host,sink);
        if (status != 1) { return status; }
        input.index = loan.next;
    }
}

u32 task_result_rows(address first, TaskPacketLoan loan, address layout, ReadyTaskParts parts,
    TaskResultSink sink) on cpu requires nonzero(sink.visit) {
    usize index = 0u64;
    while (index < loan.count) {
        let row = task_payload_at(first,loan.offset+index*loan.stride);
        if (loan.has_ready == 0) {
            let pos = TaskResultPosition(layout,row);
            if (sink.visit(sink.context,pos,TaskResultAction::Borrowed) == 0) { return 0; }
        } else {
            usize i = 0u64;
            while (i < parts.count) {
                let part = unsafe_position<TypePart>(task_payload_at(parts.parts,i*16u64));
                let pos = TaskResultPosition(part.value,task_payload_at(row,u64(part.offset)));
                if (sink.visit(sink.context,pos,TaskResultAction::Borrowed) == 0) { return 0; }
                i += 1u64;
            }
        }
        index += 1u64;
    }
    return 1;
}

u32 task_result_dataset(TaskResultPacket packet, TaskPacketLoan loan, u32 success,
    TaskResultLayout host, TaskResultSink sink, TaskResultStorage storage) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.fields.part) requires nonzero(host.argument) requires nonzero(sink.visit)
    requires nonzero(storage.check) requires nonzero(storage.writable_base) {
    let layout = host.argument(packet.layout,loan.layout);
    if (loan.access == TaskPacketAccess::Read || (success == 0 && loan.access != TaskPacketAccess::InOut)
        || contains(layout,Property::Dataset,host.packet.paths.fields.types) == 0) { return 1; }
    if (loan.pointer == 0 && storage.check(sink.context,loan.root) == 0) { return 0; }
    if (loan.count == 0u64) { return 1; }
    ReadyTaskParts parts = ReadyTaskParts(address(),0u64,0u64);
    u32 status = loan.has_ready == 0 ? 1 : task_result_parts(layout,loan,packet,host.packet.paths.fields,parts);
    if (status == 1 && (loan.has_ready == 0 || parts.count != 0u64)) {
        let first = loan.pointer == 0 ? storage.writable_base(sink.context,loan.root) : unsafe_address(loan.root);
        status = task_result_rows(first,loan,layout,parts,sink);
    }
    free(parts.parts);
    return status;
}

u32 task_result_datasets(TaskResultPacket packet, u32 success, TaskResultLayout host,
    TaskResultSink sink, TaskResultStorage storage) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.fields.part) requires nonzero(host.packet.paths.entry)
    requires nonzero(host.packet.cell) requires nonzero(host.argument) requires nonzero(sink.visit)
    requires nonzero(storage.check) requires nonzero(storage.writable_base) {
    TaskPacketInput input = TaskPacketInput(packet.layout,packet.input,packet.dataset_prefix,0u64,TaskPacketKind::Dataset);
    while (true) {
        let loan = next_task_packet_loan(input,host.packet);
        if (loan.status == TaskPacketStatus::End) { return 1; }
        if (loan.status == TaskPacketStatus::Invalid) { return 2; }
        let status = task_result_dataset(packet,loan,success,host,sink,storage);
        if (status != 1) { return status; }
        input.index = loan.next;
    }
}

extern "C" u32 capture_task_results(TaskResultPacket packet, address result, u32 success,
    address nested, usize nested_count, TaskResultLayout host, TaskResultSink sink, TaskResultStorage storage) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.fields.part) requires nonzero(host.packet.paths.entry)
    requires nonzero(host.packet.cell) requires nonzero(host.type_at) requires nonzero(host.argument)
    requires nonzero(sink.visit) requires nonzero(storage.check) requires nonzero(storage.writable_base) {
    if (success != 0) {
        let position = TaskResultPosition(result,packet.flags.bytes);
        if (sink.visit(sink.context,position,TaskResultAction::Gather) == 0) { return 0; }
    }
    let positions = task_result_positions(packet,success,false,host,sink);
    if (positions != 1) { return positions; }
    let datasets = task_result_datasets(packet,success,host,sink,storage);
    if (datasets != 1) { return datasets; }
    usize index = 0u64;
    while (index < nested_count) {
        let position = unsafe_position<TaskResultPosition>(task_payload_at(nested,index*size_of<TaskResultPosition>()));
        if (sink.visit(sink.context,position,TaskResultAction::Gather) == 0) { return 0; }
        index += 1u64;
    }
    return 1;
}

void reserve_task_result_positions(inout TaskResultPositions positions, usize additional) on cpu {
    let required = positions.count+additional;
    if (required <= positions.capacity) { return; }
    positions.capacity = max(required,max(4u64,positions.capacity*2u64));
    positions.rows = resize_task_storage(positions.rows,positions.capacity*size_of<TaskResultPosition>());
}

extern "C" u32 append_task_result_position(address destination, TaskResultPosition position, TaskResultAction action) on cpu {
    TaskResultPositions positions = unsafe_position<TaskResultPositions>(destination);
    reserve_task_result_positions(positions,1u64);
    let location = task_payload_at(positions.rows,positions.count*size_of<TaskResultPosition>());
    unsafe_position<TaskResultPosition>(location) = position;
    positions.count += 1u64;
    unsafe_position<TaskResultPositions>(destination) = positions;
    return 1;
}

extern "C" u32 record_task_results(TaskResultPacket packet, TaskResultLayout host, address positions) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.fields.part) requires nonzero(host.packet.paths.entry)
    requires nonzero(host.packet.cell) requires nonzero(host.type_at) {
    let sink = TaskResultSink(positions,c_function(append_task_result_position));
    return task_result_positions(packet,1,true,host,sink);
}

extern "C" void merge_task_result_positions(address parent, address nested) on cpu {
    let incoming = unsafe_position<TaskResultPositions>(nested);
    if (incoming.count == 0u64) { return; }
    TaskResultPositions retained = unsafe_position<TaskResultPositions>(parent);
    if (retained.count == 0u64) {
        free(retained.rows);
        retained = incoming;
    } else {
        reserve_task_result_positions(retained,incoming.count);
        let begin = task_payload_at(retained.rows,retained.count*size_of<TaskResultPosition>());
        memcpy(begin,incoming.rows,incoming.count*size_of<TaskResultPosition>());
        retained.count += incoming.count;
        free(incoming.rows);
    }
    unsafe_position<TaskResultPositions>(parent) = retained;
    unsafe_position<TaskResultPositions>(nested) = TaskResultPositions(address(),0u64,0u64);
}

extern "C" void release_task_result_positions(address positions) on cpu {
    free(unsafe_position<TaskResultPositions>(positions).rows);
}

extern "C" u32 matches_task_completion(address layout, address output, address completion, PathHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.entry) {
    let fields = host.fields.types.inspect(layout).fields;
    usize index = 0u64;
    while (index < fields) {
        let field = host.entry(layout,Child::Field,index).part;
        if (task_payload_at(output,u64(field.offset)) == completion) { return 1; }
        index += 1u64;
    }
    return 0;
}

u32 bind_task_dataset_input(TaskResultPacket packet, TaskPacketLoan loan, TaskResultLayout host,
    TaskInputValues values, TaskInputStorage storage) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.argument) requires nonzero(values.visit)
    requires nonzero(storage.lend) requires nonzero(storage.row_base) {
    let layout = host.argument(packet.layout,loan.layout);
    let shared = loan.access == TaskPacketAccess::Read;
    if (loan.pointer == 0 && storage.lend(values.context,loan.root,u32(!shared)) == 0) { return 0; }
    if (loan.access == TaskPacketAccess::Write || loan.count == 0u64
        || contains(layout,Property::Dataset,host.packet.paths.fields.types) == 0) { return 1; }
    let base = loan.pointer == 0 ? storage.row_base(values.context,loan.root,u32(!shared)) : unsafe_address(loan.root);
    let action = shared ? TaskInputAction::Shared : TaskInputAction::Owned;
    usize index = 0u64;
    while (index < loan.count) {
        let data = task_payload_at(base,loan.offset+index*loan.stride);
        if (values.visit(values.context,TaskResultPosition(layout,data),action) == 0) { return 0; }
        index += 1u64;
    }
    return 1;
}

u32 bind_task_dataset_inputs(TaskResultPacket packet, TaskResultLayout host,
    TaskInputValues values, TaskInputStorage storage) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.entry) requires nonzero(host.packet.cell)
    requires nonzero(host.argument) requires nonzero(values.visit)
    requires nonzero(storage.lend) requires nonzero(storage.row_base) {
    TaskPacketInput input = TaskPacketInput(packet.layout,packet.input,packet.dataset_prefix,0u64,TaskPacketKind::Dataset);
    while (true) {
        let loan = next_task_packet_loan(input,host.packet);
        if (loan.status == TaskPacketStatus::End) { return 1; }
        if (loan.status == TaskPacketStatus::Invalid) { return 2; }
        if (bind_task_dataset_input(packet,loan,host,values,storage) == 0) { return 0; }
        input.index = loan.next;
    }
}

u32 visit_task_input_references(TaskResultPacket packet, TaskResultLayout host,
    TaskInputValues values, bool retiring) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.entry) requires nonzero(host.packet.cell)
    requires nonzero(host.type_at) requires nonzero(values.visit) {
    TaskPacketInput input = TaskPacketInput(packet.layout,packet.input,packet.position_prefix,0u64,TaskPacketKind::Position);
    while (true) {
        let loan = next_task_packet_loan(input,host.packet);
        if (loan.status == TaskPacketStatus::End) { return 1; }
        if (loan.status == TaskPacketStatus::Invalid) { return 2; }
        let layout = host.type_at(packet.types,loan.layout);
        let collect = retiring ? contains(layout,Property::Dataset,host.packet.paths.fields.types) != 0
            : loan.access == TaskPacketAccess::InOut;
        if (collect) {
            let action = retiring ? TaskInputAction::Consumed : TaskInputAction::Owned;
            if (values.visit(values.context,TaskResultPosition(layout,unsafe_address(loan.root)),action) == 0) { return 0; }
        }
        input.index = loan.next;
    }
}

extern "C" u32 bind_task_inputs(TaskResultPacket packet, Text read_prefix, TaskResultLayout host,
    TaskInputValues values, TaskInputStorage storage) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.entry) requires nonzero(host.packet.cell)
    requires nonzero(host.type_at) requires nonzero(host.argument)
    requires nonzero(values.visit) requires nonzero(storage.lend)
    requires nonzero(storage.row_base) requires nonzero(storage.install) {
    let status = bind_task_dataset_inputs(packet,host,values,storage);
    if (status != 1) { return status; }
    let count = host.packet.paths.fields.types.inspect(packet.layout).fields;
    usize index = 0u64;
    while (index < count) {
        let field = host.packet.paths.entry(packet.layout,Child::Field,index);
        if (task_borrowed_field(field.name,read_prefix)) {
            let position = TaskResultPosition(field.part.value,task_payload_at(packet.input.bytes,u64(field.part.offset)));
            if (values.visit(values.context,position,TaskInputAction::Shared) == 0) { return 0; }
        }
        index += 1u64;
    }
    if (storage.install(values.context) == 0) { return 0; }
    if (values.visit(values.context,TaskResultPosition(packet.layout,packet.input.bytes),TaskInputAction::Owned) == 0) { return 0; }
    return visit_task_input_references(packet,host,values,false);
}

extern "C" u32 retire_task_inputs(TaskResultPacket packet, TaskResultLayout host, TaskInputValues values) on cpu
    requires nonzero(host.packet.paths.fields.types.inspect) requires nonzero(host.packet.paths.fields.types.child)
    requires nonzero(host.packet.paths.entry) requires nonzero(host.packet.cell)
    requires nonzero(host.type_at) requires nonzero(values.visit) {
    return visit_task_input_references(packet,host,values,true);
}

extern "C" void consume_task_result_positions(address positions, TaskInputValues values) on cpu
    requires nonzero(values.visit) {
    let stored = unsafe_position<TaskResultPositions>(positions);
    usize index = 0u64;
    while (index < stored.count) {
        let value = unsafe_position<TaskResultPosition>(task_payload_at(stored.rows,index*size_of<TaskResultPosition>()));
        values.visit(values.context,value,TaskInputAction::Consumed);
        index += 1u64;
    }
}

u32 select_task_member(inout TaskSelection state, usize slot, u32 writable) on cpu {
    if (slot >= state.capacity) {
        let capacity = max(slot+1u64,max(64u64,state.capacity*2u64));
        state.members = resize_task_storage(state.members,capacity);
        usize index = state.capacity;
        while (index < capacity) {
            unsafe_position<u8>(task_payload_at(state.members,index)) = u8(0);
            index += 1u64;
        }
        state.capacity = capacity;
    }
    let key = task_payload_at(state.members,slot);
    let previous = unsafe_position<u8>(key);
    unsafe_position<u8>(key) = previous | (writable != 0 ? u8(3) : u8(1));
    state.span = max(state.span,slot+1u64);
    state.selected += u64(previous == 0);
    return u32(previous == 0);
}

extern "C" u32 select_task_slot(address selection, usize slot, u32 writable) on cpu {
    TaskSelection state = unsafe_position<TaskSelection>(selection);
    let selected = select_task_member(state,slot,writable);
    unsafe_position<TaskSelection>(selection) = state;
    return selected;
}

extern "C" u32 selected_task_slot(address selection, usize slot) on cpu {
    let state = unsafe_position<TaskSelection>(selection);
    if (slot >= state.span) { return 0; }
    return u32(unsafe_position<u8>(task_payload_at(state.members,slot)));
}

struct TaskSelectedSlot { usize slot; u32 flags; };

TaskSelectedSlot next_selected_task_slot(read TaskSelection state, usize first) on cpu {
    usize slot = first;
    while (slot < state.span) {
        let flags = unsafe_position<u8>(task_payload_at(state.members,slot));
        if (flags != 0) { return TaskSelectedSlot(slot,u32(flags)); }
        slot += 1u64;
    }
    return TaskSelectedSlot(state.span,0);
}

extern "C" void install_task_borrows(address selection, TaskBorrowHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.install) requires nonzero(host.relations) {
    let state = unsafe_position<TaskSelection>(selection);
    if (state.span == 0u64 || host.reserve(host.context,state.span) == 0) { return; }
    let member = next_selected_task_slot(state,0u64);
    while (member.flags != 0) {
        host.install(host.context,member.slot,u32((member.flags & 2) != 0));
        member = next_selected_task_slot(state,member.slot+1u64);
    }
    host.relations(host.context,selection);
}

void remember_task_word(inout TaskSelection state, address root, usize parent, usize byte, usize slot) on cpu {
    if (state.words_count == state.words_capacity) {
        state.words_capacity = max(8u64,state.words_capacity*2u64);
        state.words = resize_task_storage(state.words,state.words_capacity*size_of<TaskWord>());
    }
    let position = task_payload_at(state.words,state.words_count*size_of<TaskWord>());
    let location = parent == ~0u64 ? address_bits(root) : byte;
    unsafe_position<TaskWord>(position) = TaskWord(parent,location,slot);
    state.words_count += 1u64;
}

extern "C" void release_task_selection(address selection) on cpu {
    let state = unsafe_position<TaskSelection>(selection);
    free(state.words);
    free(state.members);
}

extern "C" void execute_task_outcome(address outcome,TaskOutcomeExecution host) on cpu
    requires nonzero(host.invoke) requires nonzero(host.collect)
    requires nonzero(host.finish_device) requires nonzero(host.abandon) {
    let status=host.invoke(host.context);
    let selection=address_of(unsafe_position<TaskOutcome>(outcome).selected);
    let error=host.collect(host.context,selection,status);
    if(error==address()) {
        host.finish_device(host.context);
        unsafe_position<TaskOutcome>(outcome).status=status;
        unsafe_position<TaskOutcome>(outcome).transferable=1;
    } else {
        let failure=host.abandon(host.context,status,error);
        release_task_selection(selection);
        let empty=TaskSelection(address(),0u64,0u64,0u64,address(),0u64,0u64);
        unsafe_position<TaskOutcome>(outcome)=TaskOutcome(empty,failure,0);
    }
}

extern "C" address transfer_task_outcome(address outcome,TaskOutcomeTransfer host) on cpu
    requires nonzero(host.transfer) requires nonzero(host.abandon) {
    let status=unsafe_position<TaskOutcome>(outcome).status;
    if(unsafe_position<TaskOutcome>(outcome).transferable==0) { return status; }
    let selection=address_of(unsafe_position<TaskOutcome>(outcome).selected);
    let error=host.transfer(host.context,selection,status);
    if(error!=address()) { return host.abandon(host.context,status,error); }
    return status;
}

struct TaskSlotMove { usize source; usize destination; };

TaskSlotMove task_slot_move(TaskSlotPlan plan, usize index) on cpu {
    return unsafe_position<TaskSlotMove>(task_payload_at(plan.rows,index*size_of<TaskSlotMove>()));
}

extern "C" TaskSlotPlan plan_task_slots(address selection, usize existing, address context,
    cfn<u32,address,usize> occupied) on cpu requires nonzero(occupied) {
    let state = unsafe_position<TaskSelection>(selection);
    let count = state.selected;
    if (count == 0u64) { return TaskSlotPlan(address(),0u64,0u64,0u64); }
    let rows = resize_task_storage(address(),count*size_of<TaskSlotMove>());
    usize first = 0u64;
    usize target = 0u64;
    usize index = 0u64;
    while (index < count) {
        let member = next_selected_task_slot(state,first);
        while (target < existing && occupied(context,target) != 0) { target += 1u64; }
        if (target > 4294967295u64) { return TaskSlotPlan(rows,0u64,0u64,target); }
        let slot = task_payload_at(rows,index*size_of<TaskSlotMove>());
        unsafe_position<TaskSlotMove>(slot) = TaskSlotMove(member.slot,target);
        first = member.slot+1u64;
        target += 1u64;
        index += 1u64;
    }
    let additional = target > existing ? target-existing : 0u64;
    return TaskSlotPlan(rows,count,additional,0u64);
}

TaskRelationTarget find_task_destination(TaskSlotPlan plan, usize source) on cpu {
    usize low = 0u64;
    usize high = plan.count;
    while (low < high) {
        let middle = low + (high-low)/2u64;
        let site = task_slot_move(plan,middle);
        if (site.source == source) { return TaskRelationTarget(site.destination,1); }
        if (site.source < source) { low = middle+1u64; }
        else { high = middle; }
    }
    return TaskRelationTarget(0u64,0);
}

extern "C" TaskRelationTarget task_slot_destination(address plan, usize source) on cpu {
    return find_task_destination(unsafe_position<TaskSlotPlan>(plan),source);
}

extern "C" void release_task_slot_plan(address plan) on cpu {
    free(unsafe_position<TaskSlotPlan>(plan).rows);
}

void write_task_bits(address location, u64 value, u32 width) on cpu {
    for (byte in 0..width) {
        unsafe_position<u8>(task_payload_at(location,u64(byte))) = u8(value >> (u64(byte)*8u64));
    }
}

void rewrite_task_words(TaskSelection state, TaskSlotPlan plan, TaskMoveHost host) on cpu
    requires nonzero(host.location) {
    usize index = 0u64;
    while (index < state.words_count) {
        let word = unsafe_position<TaskWord>(task_payload_at(state.words,index*size_of<TaskWord>()));
        let target = find_task_destination(plan,word.slot);
        if (target.present == 0) { abort(); }
        let location = word.parent == ~0u64 ? unsafe_address(word.byte)
            : host.location(host.context,word.parent,word.byte);
        write_task_bits(location,target.binding,4);
        index += 1u64;
    }
}

extern "C" address memset(address output, i32 value, usize bytes) on cpu from "ucrtbase.dll";
extern "C" address memcpy(address output, address source, usize bytes) on cpu from "ucrtbase.dll";

u32 initialize_task_completions(address layout, address output,
    TaskCompletionWords words, TaskCompletionLayout host) on cpu
    requires nonzero(host.paths.fields.types.inspect) requires nonzero(host.paths.entry)
    requires nonzero(host.shape) {
    let count = host.paths.fields.types.inspect(layout).fields;
    usize index = 0u64;
    while (index < count) {
        let completion = host.paths.entry(layout,Child::Field,index).part;
        let ready = host.paths.entry(completion.value,Child::Field,0u64).part;
        let base = task_payload_at(output,u64(completion.offset));
        write_task_bits(task_payload_at(base,u64(words.extent)),u64(host.shape(ready.value).size),4);
        write_task_bits(task_payload_at(base,u64(words.payload)),u64(ready.offset),4);
        index += 1u64;
    }
    return u32(count != 0u64);
}

extern "C" void clear_task_storage(address output, usize bytes) on cpu {
    memset(output,i32(0),bytes);
}

extern "C" TaskBuffers create_task_buffers(address input_layout, address output_layout, address source,
    PackedValueLayout fields, TaskCompletionWords words, TaskCompletionLayout host) on cpu
    requires nonzero(fields.field) requires nonzero(host.paths.fields.types.inspect)
    requires nonzero(host.paths.entry) requires nonzero(host.shape) {
    let input_bytes = u64(host.shape(input_layout).size);
    let output_bytes = u64(host.shape(output_layout).size);
    let input_alignment = u64(host.paths.fields.types.inspect(input_layout).alignment);
    let output_alignment = u64(host.paths.fields.types.inspect(output_layout).alignment);
    let mask = max(input_alignment,output_alignment)-1u64;
    let output_mask = output_alignment-1u64;
    let output_offset = (input_bytes+output_mask)&~output_mask;
    let used = output_offset+output_bytes;
    let allocation = resize_task_storage(address(),max(used,1u64)+mask);
    let aligned = unsafe_address((address_bits(allocation)+mask)&~mask);
    let output = task_payload_at(aligned,output_offset);
    clear_task_storage(aligned,used);
    copy_record_fields(source,aligned,1u64,input_bytes,input_bytes,fields);
    let nested = initialize_task_completions(output_layout,output,words,host);
    return TaskBuffers(allocation,aligned,input_bytes,output,output_bytes,nested);
}

extern "C" void release_task_buffers(address allocation) on cpu { free(allocation); }

extern "C" void publish_task_start(address layout, address output, u32 success, u64 value, PathHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.entry) {
    let node = host.fields.types.inspect(layout);
    let variant = host.entry(layout,Child::Variant,success != 0 ? 0u64 : 1u64);
    let data = task_payload_at(output,u64(task_payload_alignment(4,node.alignment)));
    write_task_bits(output,u64(variant.discriminant),4);
    if (success != 0) {
        write_task_bits(data,value,8);
    } else {
        let error = host.entry(variant.part.value,Child::Field,0u64).part;
        write_task_bits(task_payload_at(data,u64(error.offset)),value,4);
    }
}

extern "C" void publish_task_completion(address output, address result, usize count,
    address error, TaskCompletionWords words) on cpu {
    let extent = read_packed_value(task_payload_at(output,u64(words.extent)),4);
    let payload = read_packed_value(task_payload_at(output,u64(words.payload)),4);
    let bytes = min(extent,count);
    if (bytes != 0u64) { memcpy(task_payload_at(output,payload),result,bytes); }
    let state = error == address() ? words.success : words.failed;
    write_task_bits(task_payload_at(output,u64(words.state)),u64(state),4);
}

extern "C" void apply_task_slots(address selection, address plan, TaskMoveHost host) on cpu
    requires nonzero(host.location) requires nonzero(host.move_slot) {
    let destinations = unsafe_position<TaskSlotPlan>(plan);
    rewrite_task_words(unsafe_position<TaskSelection>(selection),destinations,host);
    usize index = 0u64;
    while (index < destinations.count) {
        let row = task_slot_move(destinations,index);
        host.move_slot(host.context,row.source,row.destination);
        index += 1u64;
    }
}

extern "C" address texture_mip_failure(TextureMipStatus status,u32 dimensions) on cpu {
    if(status==TextureMipStatus::EmptyExtent){
        if(dimensions==2){return layout_error("纹理尺寸、格式或负载不满足原生采样ABI");}
        return layout_error("三维纹理尺寸、格式或负载不满足原生图像布局");
    }
    if(status==TextureMipStatus::Overflow){return layout_error("纹理层大小溢出");}
    if(status==TextureMipStatus::Extent){
        if(dimensions==2){return layout_error("mip尺寸必须逐级减半并至少保留一个texel");}
        return layout_error("mip尺寸必须逐轴减半并至少保留一个texel");
    }
    if(status==TextureMipStatus::TooMany){return layout_error("mip层数超过基础尺寸的完整链");}
    return address();
}

extern "C" TextureMipResult texture_mip_accept(inout TextureMipLayout layout, MipExtent extent, u64 stride) on cpu {
    u64 width = u64(extent.width);
    u64 height = u64(extent.height);
    u64 depth = u64(extent.depth);
    if (width == 0u64 || height == 0u64 || depth == 0u64) {
        return TextureMipResult(0u64, TextureMipStatus::EmptyExtent);
    }

    u64 limit = 0xffffffffffffffffu64;
    if (stride > limit / width) { return TextureMipResult(0u64, TextureMipStatus::Overflow); }
    u64 bytes = stride * width;
    if (bytes > limit / height) { return TextureMipResult(0u64, TextureMipStatus::Overflow); }
    bytes *= height;
    if (bytes > limit / depth) { return TextureMipResult(0u64, TextureMipStatus::Overflow); }
    bytes *= depth;

    if (layout.next.width != 0) {
        if (extent.width != layout.next.width || extent.height != layout.next.height || extent.depth != layout.next.depth) {
            return TextureMipResult(0u64, TextureMipStatus::Extent);
        }
    } else if (layout.levels > u64(mip_level_count(extent))) {
        return TextureMipResult(0u64, TextureMipStatus::TooMany);
    }
    layout.next = mip_extent(extent, 1);
    return TextureMipResult(bytes, TextureMipStatus::Valid);
}
