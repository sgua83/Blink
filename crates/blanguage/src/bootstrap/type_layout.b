module bootstrap.type_layout;
import blink.windows.native_rows;
import bootstrap.active_types;

extern "C" ReferenceStep reference_step(inout ReferenceCursor cursor, read ReferenceShape shape,
        address visited, NameBytes name) on cpu {
    if (cursor.phase == 0) {
        if (shape.arguments == 0u64 && shape.fields == 0u64 && shape.variants == 0u64
            && shape.signature == 0 && shape.array == 0 && shape.view == 0 && shape.dataset == 0) {
            return ReferenceStep(0u64, ReferenceNeed::Done);
        }
        if (!enter_type(visited, TypeIdentity::Reference, name)) {
            return ReferenceStep(0u64, ReferenceNeed::Done);
        }
        cursor.phase = 1;
        if (shape.signature != 0) {
            return ReferenceStep(0u64, ReferenceNeed::Signature);
        }
    }

    usize index = cursor.next;
    cursor.next += 1u64;
    if (index < shape.parameters) { return ReferenceStep(index, ReferenceNeed::Parameter); }
    index -= shape.parameters;
    if (shape.result != 0) {
        if (index == 0u64) { return ReferenceStep(0u64, ReferenceNeed::Result); }
        index -= 1u64;
    }
    if (index < shape.arguments) { return ReferenceStep(index, ReferenceNeed::Argument); }
    index -= shape.arguments;
    if (index < shape.fields) { return ReferenceStep(index, ReferenceNeed::Field); }
    index -= shape.fields;
    if (index < shape.variants) { return ReferenceStep(index, ReferenceNeed::Variant); }
    index -= shape.variants;
    if (shape.array != 0) {
        if (index == 0u64) { return ReferenceStep(0u64, ReferenceNeed::Array); }
        index -= 1u64;
    }
    if (shape.view != 0) {
        if (index == 0u64) { return ReferenceStep(0u64, ReferenceNeed::View); }
        index -= 1u64;
    }
    if (shape.dataset != 0 && index == 0u64) {
        return ReferenceStep(0u64, ReferenceNeed::Dataset);
    }
    return ReferenceStep(0u64, ReferenceNeed::Done);
}

TypeIdentity storage_identity(StorageMode mode) on cpu {
    if (mode == StorageMode::Borrow) { return TypeIdentity::StoredBorrow; }
    if (mode == StorageMode::CleanupBorrow) { return TypeIdentity::StoredCleanupBorrow; }
    return TypeIdentity::StoredCleanupRequirement;
}

extern "C" StorageStep storage_step(inout StorageCursor cursor, read TypeNode node,
        u32 empty_dataset, u32 found, address visited, NameBytes name) on cpu {
    if (found != 0) { return StorageStep(0u64, StorageNeed::Present); }

    bool array = node.array != 0 && node.count != 0;
    bool dataset = node.dataset != 0 && empty_dataset == 0;
    if (cursor.next == 0u64) {
        if (cursor.mode == StorageMode::CleanupBorrow && node.cleanup != 0) {
            cursor.mode = StorageMode::Borrow;
        }
        if (cursor.mode == StorageMode::CleanupRequirement) {
            if (node.cleanup != 0) { return StorageStep(0u64, StorageNeed::Contract); }
        } else if (node.view != 0 || node.address != 0) {
            StorageNeed leaf = cursor.mode == StorageMode::Borrow ? StorageNeed::Present : StorageNeed::Absent;
            return StorageStep(0u64, leaf);
        }
        if (node.fields == 0u64 && node.variants == 0u64 && !array && !dataset) {
            return StorageStep(0u64, StorageNeed::Absent);
        }
        if (!enter_type(visited, storage_identity(cursor.mode), name)) {
            return StorageStep(0u64, StorageNeed::Absent);
        }
        cursor.next = 1u64;
    }

    usize index = cursor.next - 1u64;
    cursor.next += 1u64;
    if (index < node.fields) { return StorageStep(index, StorageNeed::Field); }
    index -= node.fields;
    if (index < node.variants) { return StorageStep(index, StorageNeed::Variant); }
    index -= node.variants;
    if (array) {
        if (index == 0u64) { return StorageStep(0u64, StorageNeed::Array); }
        index -= 1u64;
    }
    if (dataset && index == 0u64) { return StorageStep(0u64, StorageNeed::Dataset); }
    return StorageStep(0u64, StorageNeed::Absent);
}

struct DatasetBranch { Child kind; usize count; };

DatasetBranch dataset_branch(TypeNode node) on cpu {
    if (node.variants != 0u64) { return DatasetBranch(Child::Variant, node.variants); }
    if (node.array != 0) { return DatasetBranch(Child::Array, usize(node.count)); }
    return DatasetBranch(Child::Field, node.fields);
}

extern "C" usize dataset_count(address value, TypeHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) {
    TypeNode node = host.inspect(value);
    if (node.dataset != 0) { return 1u64; }
    DatasetBranch branch = dataset_branch(node);
    if (branch.kind == Child::Array && branch.count != 0u64) {
        return branch.count * dataset_count(host.child(value, Child::Array, 0u64), host);
    }
    usize count = 0u64;
    usize index = 0u64;
    while (index < branch.count) {
        count += dataset_count(host.child(value, branch.kind, index), host);
        index += 1u64;
    }
    return count;
}

struct DatasetPathScratch { address indices; usize capacity; };

void reserve_dataset_path(inout DatasetPathScratch scratch, usize count) on cpu {
    if (count <= scratch.capacity) { return; }
    usize capacity = max(count, scratch.capacity * 2u64);
    usize bytes = capacity * size_of<usize>();
    scratch.indices = realloc_bytes(scratch.indices, bytes);
    scratch.capacity = capacity;
}

void write_dataset_index(DatasetPathScratch scratch, usize depth, usize index) on cpu {
    unsafe_position<usize>(unsafe_address(address_bits(scratch.indices) + depth * size_of<usize>())) = index;
}

struct DatasetPath { usize remaining; usize depth; u32 found; };

DatasetPath select_dataset_path(address value, usize ordinal, TypeHost host,
        inout DatasetPathScratch scratch, usize depth) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) {
    TypeNode node = host.inspect(value);
    if (node.dataset != 0) {
        if (ordinal == 0u64) {
            reserve_dataset_path(scratch, depth);
            return DatasetPath(0u64, depth, 1);
        }
        return DatasetPath(ordinal - 1u64, 0u64, 0);
    }
    DatasetBranch branch = dataset_branch(node);
    if (branch.kind == Child::Array && branch.count != 0u64) {
        address element = host.child(value, Child::Array, 0u64);
        usize width = dataset_count(element, host);
        if (width == 0u64) { return DatasetPath(ordinal, 0u64, 0); }
        usize index = ordinal / width;
        if (index >= branch.count) { return DatasetPath(ordinal - branch.count * width, 0u64, 0); }
        DatasetPath selected = select_dataset_path(element, ordinal % width, host, scratch, depth + 1u64);
        write_dataset_index(scratch, depth, index);
        return selected;
    }
    usize index = 0u64;
    usize remaining = ordinal;
    while (index < branch.count) {
        DatasetPath selected = select_dataset_path(host.child(value, branch.kind, index),
            remaining, host, scratch, depth + 1u64);
        if (selected.found != 0) {
            write_dataset_index(scratch, depth, index);
            return selected;
        }
        remaining = selected.remaining;
        index += 1u64;
    }
    return DatasetPath(remaining, 0u64, 0);
}

extern "C" void dataset_path(address value, usize ordinal, TypeHost host, address context,
        cfn<void,address,address,usize> emit) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) requires nonzero(emit) {
    DatasetPathScratch scratch = DatasetPathScratch(address(), 0u64);
    DatasetPath selected = select_dataset_path(value, ordinal, host, scratch, 0u64);
    if (selected.found != 0) { emit(context, scratch.indices, selected.depth); }
    free_bytes(scratch.indices);
}

void walk_dataset_paths(address value, TypeHost host, address context, cfn<void,address,address,usize> emit,
        inout DatasetPathScratch scratch, usize depth) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) requires nonzero(emit) {
    TypeNode node = host.inspect(value);
    if (node.dataset != 0) {
        emit(context, scratch.indices, depth);
        return;
    }
    DatasetBranch branch = dataset_branch(node);
    if (branch.count == 0u64) { return; }
    if (branch.kind == Child::Array) {
        address element = host.child(value, Child::Array, 0u64);
        if (contains(element, Property::Dataset, host) == 0) { return; }
        reserve_dataset_path(scratch, depth + 1u64);
        usize index = 0u64;
        while (index < branch.count) {
            write_dataset_index(scratch, depth, index);
            walk_dataset_paths(element, host, context, emit, scratch, depth + 1u64);
            index += 1u64;
        }
        return;
    }
    reserve_dataset_path(scratch, depth + 1u64);
    usize index = 0u64;
    while (index < branch.count) {
        write_dataset_index(scratch, depth, index);
        walk_dataset_paths(host.child(value, branch.kind, index), host, context, emit, scratch, depth + 1u64);
        index += 1u64;
    }
}

extern "C" void dataset_paths(address value, TypeHost host, address context,
        cfn<void,address,address,usize> emit) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) requires nonzero(emit) {
    DatasetPathScratch scratch = DatasetPathScratch(address(), 0u64);
    walk_dataset_paths(value, host, context, emit, scratch, 0u64);
    free_bytes(scratch.indices);
}

extern "C" void visit_fields(address value, FieldHost host, FieldSelection selection, address context,
    cfn<void,address,u32,address> emit) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.part) requires nonzero(emit) {
    walk_fields(value,0,host,selection,context,emit);
}

FieldShape field_shape(address value, FieldHost host, FieldSelection selection) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child) {
    let node=host.types.inspect(value);
    if(node.task!=0 || node.view!=0 || node.address!=0){
        let match=selection==FieldSelection::Borrow
            || (selection==FieldSelection::Address && node.address!=0)
            || (selection==FieldSelection::Task && node.task!=0);
        return FieldShape(match ? FieldBranch::Leaf : FieldBranch::Empty,0u64,0);
    }
    if(node.variants!=0u64){return FieldShape(FieldBranch::Variant,node.variants,node.alignment);}
    if(node.array!=0){
        if(node.count!=0){
            let element=host.types.child(value,Child::Array,0u64);
            let needed=selection==FieldSelection::Task ? Property::Task : Property::Borrows;
            if(contains(element,needed,host.types)!=0){
                return FieldShape(FieldBranch::Aggregate,usize(node.count),0);
            }
        }
        return FieldShape(FieldBranch::Empty,0u64,0);
    }
    return FieldShape(FieldBranch::Aggregate,node.fields,0);
}

TypePart field_part(address value,FieldShape shape,usize index,FieldHost host) on cpu
    requires nonzero(host.types.child) requires nonzero(host.part) {
    if(shape.branch==FieldBranch::Variant){
        return TypePart(host.types.child(value,Child::Variant,index),shape.alignment);
    }
    return host.part(value,index);
}

void walk_fields(address value, u32 base, FieldHost host, FieldSelection selection,
    address context, cfn<void,address,u32,address> emit) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.part) requires nonzero(emit) {
    let shape=field_shape(value,host,selection);
    if(shape.branch==FieldBranch::Leaf){emit(context,base,value);return;}
    usize index=0u64;
    while(index<shape.count){
        let part=field_part(value,shape,index,host);
        walk_fields(part.value,base+part.offset,host,selection,context,emit);
        index+=1u64;
    }
}
void mark_snapshot_addresses(address value, u32 base, FieldHost host, address columns, usize count, PackedValueLayout words) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child) requires nonzero(host.part) {
    let shape = field_shape(value, host, FieldSelection::Address);
    if (shape.branch == FieldBranch::Leaf) {
        usize at = 0u64;
        while (at < words.count) {
            if (packed_value_field(words, at).offset == base) {
                if (at < count) {
                    unsafe_position<u8>(unsafe_address(address_bits(columns) + at)) = u8(2);
                }
                return;
            }
            at += 1u64;
        }
        return;
    }
    usize index = 0u64;
    while (index < shape.count) {
        let part = field_part(value, shape, index, host);
        mark_snapshot_addresses(part.value, base + part.offset, host, columns, count, words);
        index += 1u64;
    }
}

extern "C" void select_snapshot_columns(address value, FieldHost host, address columns, usize count,
    PackedValueLayout words, address range_data, usize range_count, usize range_stride,
    usize start_offset, usize end_offset, u32 write) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child) requires nonzero(host.part) {
    mark_snapshot_addresses(value, 0, host, columns, count, words);
    usize at=0u64;
    while (at<count) {
        address slot=unsafe_address(address_bits(columns)+at);
        u8 kind=unsafe_position<u8>(slot);
        if (kind!=u8(0) || write!=0) {
            u8 selected=kind!=u8(0) ? u8(2) : u8(1);
            if (range_count!=0u64) {
                u32 word=packed_value_field(words,at).offset;
                usize i=0u64;
                while (i<range_count) {
                    u64 base=address_bits(range_data)+i*range_stride;
                    u32 start=unsafe_position<u32>(unsafe_address(base+start_offset));
                    u32 end=unsafe_position<u32>(unsafe_address(base+end_offset));
                    if (start<=word && word<end) {
                        selected=u8(0);
                        break;
                    }
                    i+=1u64;
                }
            }
            unsafe_position<u8>(slot)=selected;
        }
        at+=1u64;
    }
}

extern "C" u32 zero_valid(address value, TypeHost host,
    cfn<PathEntry,address,Child,usize> ensures memory(read) entry) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) requires nonzero(entry) {
    TypeNode node=host.inspect(value);
    if (node.task!=0 || node.cleanup!=0 || node.dataset!=0 || node.view!=0) { return 0; }
    usize i=0u64;
    if (node.variants!=0u64) {
        while (i<node.variants) {
            PathEntry variant=entry(value,Child::Variant,i);
            if (variant.discriminant==0 && zero_valid(variant.part.value,host,entry)!=0) {
                return 1;
            }
            i+=1u64;
        }
        return 0;
    }
    if (node.array!=0 && node.count!=0
        && zero_valid(host.child(value,Child::Array,0u64),host,entry)==0) { return 0; }
    while (i<node.fields) {
        if (zero_valid(host.child(value,Child::Field,i),host,entry)==0) { return 0; }
        i+=1u64;
    }
    return 1;
}

extern "C" u32 source_member(address value, Text name, MemberHost host,
    address out_part, address out_lanes, address out_count) on cpu
    requires nonzero(host.inspect) requires nonzero(host.entry) {
    TypeNode node=host.inspect(value);
    if (node.variants!=0u64) { return 1; }
    if (node.view!=0) {
        array<u8,6> length_name="length";
        return same_name(name,Text(address_of(length_name[0]),6u64)) ? 3 : 2;
    }
    if (node.fields!=0u64) {
        PathEntry field=named_entry(value,name,Child::Field,node.fields,host.entry);
        if (address_bits(field.part.value)!=0u64) {
            unsafe_position<TypePart>(out_part)=field.part;
            return 4;
        }
        return 0;
    }
    if (node.array!=0 || name.length>4u64) { return 0; }
    usize width=usize(node.swizzle_width);
    if (width<=1u64) { return 0; }
    array<u32,4> lanes=array<u32,4>(0,0,0,0);
    for (index in 0..4) {
        if (usize(index)==name.length) { break; }
        u8 letter=path_byte(name,usize(index));
        u32 lane=0;
        if (letter==120 || letter==114) { lane=0; }
        else if (letter==121 || letter==103) { lane=1; }
        else if (letter==122 || letter==98) { lane=2; }
        else if (letter==119 || letter==97) { lane=3; }
        else { return 6; }
        if (u64(lane)>=width) { return 7; }
        lanes[index]=lane;
    }
    unsafe_position<array<u32,4>>(out_lanes)=lanes;
    unsafe_position<u32>(out_count)=u32(name.length);
    return 5;
}

extern "C" PathEntry declared_variant(address value, Text name, usize count,
    cfn<PathEntry,address,Child,usize> ensures memory(read) entry) on cpu requires nonzero(entry) {
    return named_entry(value,name,Child::Variant,count,entry);
}

void dll_text<const N:u32>(LayoutOutput out, array<u8,N> bytes) on cpu requires nonzero(out.append) {
    out.append(out.context, address_of(bytes[0]), u64(N));
}

void dll_decimal(LayoutOutput out, u64 value) on cpu requires nonzero(out.append) {
    array<u8,20> digits = array<u8,20>(u8(0));
    u32 start = 19;
    u64 remaining = value;
    for (index in 0..20) {
        start = 19 - index;
        digits[start] = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
        if (remaining == 0u64) { break; }
    }
    out.append(out.context, address_of(digits[start]), u64(20 - start));
}

u8 dll_name_byte(LayoutText name, u64 index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(name.bytes) + index));
}

extern "C" bool dll_identifier(LayoutText name) on cpu {
    u64 index = 0u64;
    while (index < name.length) {
        u8 byte = dll_name_byte(name, index);
        bool letter = (byte >= u8(65) && byte <= u8(90)) || (byte >= u8(97) && byte <= u8(122));
        bool digit = byte >= u8(48) && byte <= u8(57);
        if (!(letter || byte == u8(95) || (index != 0u64 && digit))) { return false; }
        index += 1u64;
    }
    return name.length != 0u64;
}

enum DllPathKind:u32 { Root=0; Field=1; Element=2; Tag=3; Payload=4; Vector=5; };
struct DllPath { DllPathKind kind; address parent; LayoutText field; u64 index; };

void dll_write_name(LayoutOutput out, address position) on cpu requires nonzero(out.append) {
    DllPath path = unsafe_position<DllPath>(position);
    if (path.kind == DllPathKind::Root) {
        dll_text(out, "v");
        return;
    }
    dll_write_name(out, path.parent);
    if (path.kind == DllPathKind::Field) {
        dll_text(out, "_f");
        dll_decimal(out, path.field.length);
        dll_text(out, "_");
        u64 index = 0u64;
        while (index < path.field.length) {
            u8 byte = dll_name_byte(path.field, index);
            if (byte == u8(122)) { dll_text(out, "z7a"); }
            else if (byte == u8(95)) { dll_text(out, "z5f"); }
            else { dll_text(out, array<u8,1>(byte)); }
            index += 1u64;
        }
    } else if (path.kind == DllPathKind::Element) {
        dll_text(out, "_");
        dll_decimal(out, path.index);
    } else if (path.kind == DllPathKind::Tag) {
        dll_text(out, "_tag");
    } else if (path.kind == DllPathKind::Payload) {
        dll_text(out, "_payload_");
        dll_decimal(out, path.index);
    } else {
        array<u8,4> axes = "xyzw";
        dll_text(out, "_");
        out.append(out.context, unsafe_address(address_bits(address_of(axes[0])) + path.index), 1u64);
    }
}

u32 dll_scalar_size(u32 scalar) on cpu {
    if (scalar == u32(BuiltinScalar::U8) || scalar == u32(BuiltinScalar::I8)) { return 1; }
    if (scalar == u32(BuiltinScalar::U16) || scalar == u32(BuiltinScalar::I16)) { return 2; }
    if (scalar == u32(BuiltinScalar::U64) || scalar == u32(BuiltinScalar::I64)
        || scalar == u32(BuiltinScalar::F64)) { return 8; }
    return 4;
}

void dll_scalar(LayoutOutput out, u32 scalar, bool rust) on cpu requires nonzero(out.append) {
    if (scalar == u32(BuiltinScalar::F32)) {
        if (rust) { dll_text(out, "f32"); } else { dll_text(out, "float"); }
    } else if (scalar == u32(BuiltinScalar::F64)) {
        if (rust) { dll_text(out, "f64"); } else { dll_text(out, "double"); }
    } else if (scalar == u32(BuiltinScalar::I32)) {
        if (rust) { dll_text(out, "i32"); } else { dll_text(out, "int32_t"); }
    } else if (scalar == u32(BuiltinScalar::U64)) {
        if (rust) { dll_text(out, "u64"); } else { dll_text(out, "uint64_t"); }
    } else if (scalar == u32(BuiltinScalar::I64)) {
        if (rust) { dll_text(out, "i64"); } else { dll_text(out, "int64_t"); }
    } else if (scalar == u32(BuiltinScalar::U8)) {
        if (rust) { dll_text(out, "u8"); } else { dll_text(out, "uint8_t"); }
    } else if (scalar == u32(BuiltinScalar::I8)) {
        if (rust) { dll_text(out, "i8"); } else { dll_text(out, "int8_t"); }
    } else if (scalar == u32(BuiltinScalar::U16)) {
        if (rust) { dll_text(out, "u16"); } else { dll_text(out, "uint16_t"); }
    } else if (scalar == u32(BuiltinScalar::I16)) {
        if (rust) { dll_text(out, "i16"); } else { dll_text(out, "int16_t"); }
    } else {
        if (rust) { dll_text(out, "u32"); } else { dll_text(out, "uint32_t"); }
    }
}

void dll_padding(DllLayoutHost host, u32 start, u32 end) on cpu
    requires nonzero(host.c.append) requires nonzero(host.rust.append) {
    if (end > start) {
        u64 bytes = u64(end - start);
        dll_text(host.c, "    uint8_t pad_");
        dll_decimal(host.c, u64(start));
        dll_text(host.c, "[");
        dll_decimal(host.c, bytes);
        dll_text(host.c, "];\n");
        dll_text(host.rust, "    pub pad_");
        dll_decimal(host.rust, u64(start));
        dll_text(host.rust, ": [u8; ");
        dll_decimal(host.rust, bytes);
        dll_text(host.rust, "],\n");
    }
}

u32 dll_member(DllLayoutHost host, address path, bool handle, u32 scalar, u32 offset, u32 size, u32 end) on cpu
    requires nonzero(host.c.append) requires nonzero(host.rust.append) {
    dll_padding(host, end, offset);
    dll_text(host.c, "    ");
    if (handle) { dll_text(host.c, "void *"); }
    else { dll_scalar(host.c, scalar, false); }
    dll_text(host.c, " ");
    dll_write_name(host.c, path);
    dll_text(host.c, "; /* byte ");
    dll_decimal(host.c, u64(offset));
    dll_text(host.c, " */\n");

    dll_text(host.rust, "    pub ");
    dll_write_name(host.rust, path);
    dll_text(host.rust, ": ");
    if (handle) { dll_text(host.rust, "*mut core::ffi::c_void"); }
    else { dll_scalar(host.rust, scalar, true); }
    dll_text(host.rust, ", // byte ");
    dll_decimal(host.rust, u64(offset));
    dll_text(host.rust, "\n");
    return offset + size;
}

u32 dll_stride(LayoutNode ty) on cpu {
    return (ty.size + ty.align - 1) & ~(ty.align - 1);
}

bool dll_handle(LayoutNode ty) on cpu {
    return recognize(ty.name.bytes, ty.name.length).kind == BuiltinKind::Handle;
}

struct DllFields { u32 end; LayoutText invalid; };

DllFields dll_fields(address ty, address path, u32 base, DllLayoutHost host, u32 occupied) on cpu
    requires nonzero(host.c.append) requires nonzero(host.rust.append)
    requires nonzero(host.shape) requires nonzero(host.field) {
    LayoutNode shape = host.shape(ty);
    LayoutText empty = LayoutText(address(), 0u64);
    u32 end = occupied;
    if (shape.size == 0) { return DllFields(end, empty); }
    if (dll_handle(shape)) {
        end = dll_member(host, path, true, u32(BuiltinScalar::U64), base, 8, end);
    } else if (shape.fields != 0u64) {
        u64 index = 0u64;
        while (index < shape.fields) {
            LayoutField field = host.field(ty, index);
            if (!dll_identifier(field.name)) { return DllFields(end, field.name); }
            DllPath next = DllPath(DllPathKind::Field, path, field.name, 0u64);
            DllFields child = dll_fields(field.value, address_of(next), base + field.offset, host, end);
            if (child.invalid.bytes != address()) { return child; }
            end = child.end;
            index += 1u64;
        }
    } else if ((shape.flags & LAYOUT_ARRAY) != 0) {
        address element = shape.array;
        u32 stride = dll_stride(host.shape(element));
        u32 count = layout_value(shape, 0u64);
        for (index in 0..count) {
            DllPath next = DllPath(DllPathKind::Element, path, empty, u64(index));
            DllFields child = dll_fields(element, address_of(next), base + index * stride, host, end);
            if (child.invalid.bytes != address()) { return child; }
            end = child.end;
        }
    } else {
        bool variant = (shape.flags & LAYOUT_VARIANT) != 0;
        u64 index = 0u64;
        while (index < shape.components.count) {
            LayoutSlot value = layout_slot(shape.components, index);
            address member_path = path;
            DllPath next = DllPath(DllPathKind::Vector, path, empty, index);
            if (variant) {
                if (index == 0u64) { next.kind = DllPathKind::Tag; }
                else {
                    next.kind = DllPathKind::Payload;
                    next.index = index - 1u64;
                }
                member_path = address_of(next);
            } else if (shape.components.count != 1u64) {
                member_path = address_of(next);
            }
            end = dll_member(host, member_path, false, value.scalar, base + value.offset,
                dll_scalar_size(value.scalar), end);
            index += 1u64;
        }
    }
    return DllFields(end, empty);
}

extern "C" LayoutText dll_write_layout(address ty, LayoutText name, DllLayoutHost host) on cpu
    requires nonzero(host.c.append) requires nonzero(host.rust.append)
    requires nonzero(host.shape) requires nonzero(host.field) {
    LayoutNode shape = host.shape(ty);
    LayoutText empty = LayoutText(address(), 0u64);
    if (dll_handle(shape)) {
        dll_text(host.c, "typedef void *");
        host.c.append(host.c.context, name.bytes, name.length);
        dll_text(host.c, ";\n");
        dll_text(host.rust, "pub type ");
        host.rust.append(host.rust.context, name.bytes, name.length);
        dll_text(host.rust, " = *mut core::ffi::c_void;\n");
        return empty;
    }
    if (shape.components.count == 1u64 && shape.fields == 0u64) {
        LayoutSlot value = layout_slot(shape.components, 0u64);
        u32 bytes = dll_scalar_size(value.scalar);
        if (shape.size == bytes && shape.align == bytes) {
            dll_text(host.c, "typedef ");
            dll_scalar(host.c, value.scalar, false);
            dll_text(host.c, " ");
            host.c.append(host.c.context, name.bytes, name.length);
            dll_text(host.c, ";\n");
            dll_text(host.rust, "pub type ");
            host.rust.append(host.rust.context, name.bytes, name.length);
            dll_text(host.rust, " = ");
            dll_scalar(host.rust, value.scalar, true);
            dll_text(host.rust, ";\n");
            return empty;
        }
    }
    dll_text(host.c, "typedef struct __declspec(align(");
    dll_decimal(host.c, u64(shape.align));
    dll_text(host.c, ")) ");
    host.c.append(host.c.context, name.bytes, name.length);
    dll_text(host.c, " {\n");
    dll_text(host.rust, "#[repr(C, align(");
    dll_decimal(host.rust, u64(shape.align));
    dll_text(host.rust, "))]\n#[derive(Clone, Copy, Default)]\npub struct ");
    host.rust.append(host.rust.context, name.bytes, name.length);
    dll_text(host.rust, " {\n");

    DllPath root = DllPath(DllPathKind::Root, address(), empty, 0u64);
    DllFields written = dll_fields(ty, address_of(root), 0, host, 0);
    if (written.invalid.bytes != address()) { return written.invalid; }
    dll_padding(host, written.end, dll_stride(shape));
    dll_text(host.c, "} ");
    host.c.append(host.c.context, name.bytes, name.length);
    dll_text(host.c, ";\n");
    dll_text(host.rust, "}\n");
    return empty;
}
