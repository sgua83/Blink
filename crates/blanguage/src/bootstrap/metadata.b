module bootstrap.metadata;

import blink.windows.memory;
import blink.unicode_scalar;

struct BindingOrder {u64 count;u64 conflict;};
struct MetadataLayout {u64 length;u32 error;};

MetadataBytes bytes_at(address list,u64 index) on cpu {
    return unsafe_position<MetadataBytes>(unsafe_address(address_bits(list)+index*BYTES_BYTES));
}
MetadataRequirement requirement_at(address list,u64 index) on cpu {
    return unsafe_position<MetadataRequirement>(unsafe_address(address_bits(list)+index*REQUIREMENT_BYTES));
}
MetadataBinding binding_at(address bindings,u64 index) on cpu {
    return unsafe_position<MetadataBinding>(unsafe_address(address_bits(bindings)+index*BINDING_BYTES));
}
MetadataFrame frame_at(address list,u64 index) on cpu {
    return unsafe_position<MetadataFrame>(unsafe_address(address_bits(list)+index*size_of<MetadataFrame>()));
}
MetadataCall call_at(address list,u64 index) on cpu {
    return unsafe_position<MetadataCall>(unsafe_address(address_bits(list)+index*size_of<MetadataCall>()));
}
u64 binding_index(address order,u64 index) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(order)+index*8u64));
}
void put_binding_index(address order,u64 index,u64 value) on cpu {
    unsafe_position<u64>(unsafe_address(address_bits(order)+index*8u64))=value;
}
i32 compare_binding_bytes(MetadataBytes left,MetadataBytes right) on cpu {
    return compare_name(NameBytes(left.bytes,left.length),NameBytes(right.bytes,right.length));
}
extern "C" bool binding_before(address left,address right,address bindings) on cpu {
    u64 a=unsafe_position<u64>(left);
    u64 b=unsafe_position<u64>(right);
    i32 names=compare_binding_bytes(binding_at(bindings,a).name,binding_at(bindings,b).name);
    return names<0 || (names==0 && a<b);
}
BindingOrder order_bindings(address bindings,u64 definitions,u64 count,address order) on cpu {
    // Place the definition permutation after enough space for all imports.
    // Each output consumes at least one input, so the write cursor stays
    // behind the unread definition indices throughout the merge.
    u64 definition_start=count-definitions;
    address definition_order=unsafe_address(address_bits(order)+definition_start*8u64);
    u64 at=0u64;
    while(at<definitions){
        put_binding_index(definition_order,at,at);
        at+=1u64;
    }
    sort_rows<u64>(definition_order,definitions,bindings,c_function(binding_before));

    u64 unique=0u64;
    u64 imported=definitions;
    at=0u64;
    while(at<definitions){
        u64 selected=binding_index(definition_order,at);
        MetadataBinding binding=binding_at(bindings,selected);
        i32 relation=i32(1);
        if(imported<count){
            relation=compare_binding_bytes(binding_at(bindings,imported).name,binding.name);
        }
        if(relation<0){
            put_binding_index(order,unique,imported);
            unique+=1u64;
            imported+=1u64;
            continue;
        }

        at+=1u64;
        while(at<definitions){
            u64 index=binding_index(definition_order,at);
            MetadataBinding next=binding_at(bindings,index);
            if(compare_binding_bytes(binding.name,next.name)!=0){break;}
            selected=index;
            binding=next;
            at+=1u64;
        }
        if(relation==0){
            if(compare_binding_bytes(binding.value,binding_at(bindings,imported).value)!=0){
                return BindingOrder(unique,imported);
            }
            selected=imported;
            imported+=1u64;
        }
        put_binding_index(order,unique,selected);
        unique+=1u64;
    }
    while(imported<count){
        put_binding_index(order,unique,imported);
        unique+=1u64;
        imported+=1u64;
    }
    return BindingOrder(unique,count);
}
MetadataBinding ordered_binding_at(address bindings,address order,u64 index) on cpu {
    return binding_at(bindings,binding_index(order,index));
}
MetadataLayout invalid(u32 error) on cpu {return MetadataLayout(0u64,error);}

MetadataLayout layout_flat(MetadataObject object,MetadataFlatRows rows,address order,u64 binding_count) on cpu {
    if(object.name.length>4294967295u64){return invalid(2);}
    u64 at=16u64+object.name.length;
    if(object.kind==0u64){at+=4u64;}
    else if(object.kind==1u64){
        if(object.prefix.length>4294967295u64 || object.header.length>4294967295u64 || object.binding.length>4294967295u64){return invalid(2);}
        at+=12u64+object.prefix.length+object.header.length+object.binding.length;
    }else{
        if(object.interface.length>4294967295u64){return invalid(2);}
        if(object.requirement_count>4294967295u64){return invalid(1);}
        at+=12u64+object.interface.length;
        if(at>4294967295u64){return invalid(3);}
        u64 i=0u64;
        while(i<object.requirement_count){
            MetadataRequirement requirement=requirement_at(rows.requirements,i);
            if(requirement.name.length>4294967295u64){return invalid(2);}
            at+=8u64+requirement.name.length;
            if(at>4294967295u64){return invalid(3);}
            i+=1u64;
        }
    }
    if(at>4294967295u64){return invalid(3);}
    if(object.library_count>4294967295u64 || object.export_count>4294967295u64 || binding_count>4294967295u64 || object.frame_count>4294967295u64){return invalid(1);}
    at+=4u64;u64 i=0u64;
    while(i<object.library_count){
        MetadataBytes value=bytes_at(rows.libraries,i);
        if(value.length>4294967295u64){return invalid(2);}
        at+=4u64+value.length;if(at>4294967295u64){return invalid(3);}i+=1u64;
    }
    at+=4u64;i=0u64;
    while(i<object.export_count){
        MetadataBytes value=bytes_at(rows.exports,i);
        if(value.length>4294967295u64){return invalid(2);}
        at+=4u64+value.length;if(at>4294967295u64){return invalid(3);}i+=1u64;
    }
    u64 resource_length=1u64;
    if(object.resource.present!=0u64){
        resource_length+=32u64+object.resource.prefix.length+object.resource.abi.length;
        if(resource_length>4294967295u64){return invalid(2);}
        i=0u64;
        while(i<object.resource.code_count){
            resource_length+=8u64+bytes_at(rows.codes,i).length;
            if(resource_length>4294967295u64){return invalid(2);}
            i+=1u64;
        }
    }
    at+=4u64+resource_length;
    if(at>4294967295u64){return invalid(3);}
    at+=4u64;i=0u64;
    while(i<binding_count){
        MetadataBinding value=ordered_binding_at(rows.bindings,order,i);
        if(value.name.length>4294967295u64 || value.value.length>4294967295u64){return invalid(2);}
        at+=8u64+value.name.length+value.value.length;
        if(at>4294967295u64){return invalid(3);}i+=1u64;
    }
    at+=4u64;i=0u64;
    u64 call_cursor=0u64;
    while(i<object.frame_count){
        MetadataFrame frame=frame_at(rows.frames,i);
        if(frame.name.length>4294967295u64){return invalid(2);}
        if(frame.call_count>4294967295u64){return invalid(1);}
        at+=16u64+frame.name.length;
        if(frame.has_coff!=0u64){
            if(frame.section>4294967295u64){return invalid(2);}
            at+=8u64;
        }
        if(at>4294967295u64){return invalid(3);}
        u64 call_index=0u64;
        while(call_index<frame.call_count){
            MetadataCall call=call_at(rows.calls,call_cursor);
            call_cursor+=1u64;
            at+=4u64;
            if(call.kind<2u64){
                if(call.offset>4294967295u64){return invalid(2);}
                at+=4u64;
            }else if(call.kind==3u64){
                if(call.reason.length>4294967295u64){return invalid(2);}
                at+=4u64+call.reason.length;
            }
            if(at>4294967295u64){return invalid(3);}call_index+=1u64;
        }
        i+=1u64;
    }
    if(at>4294967295u64){return invalid(3);}
    return MetadataLayout(at,0);
}

u64 word(address output,u64 at,u64 value) on cpu {
    u64 i=0u64;
    while(i<4u64){
        unsafe_position<u8>(unsafe_address(address_bits(output)+at+i))=u8(u32(value>>(i*8u64))&255);
        i+=1u64;
    }
    return at+4u64;
}
void copy(address output,u64 at,MetadataBytes value) on cpu {
    u64 i=0u64;
    while(i<value.length){
        unsafe_position<u8>(unsafe_address(address_bits(output)+at+i))=unsafe_position<u8>(unsafe_address(address_bits(value.bytes)+i));
        i+=1u64;
    }
}
u64 bytes(address output,u64 at,MetadataBytes value) on cpu {
    u64 begin=word(output,at,value.length);copy(output,begin,value);return begin+value.length;
}
u64 wide_word(address output,u64 at,u64 value) on cpu {
    u64 next=word(output,at,value&4294967295u64);
    return word(output,next,value>>32u64);
}
u64 resource_field(address output,u64 at,MetadataBytes value) on cpu {
    u64 begin=wide_word(output,at,value.length);
    copy(output,begin,value);
    return begin+value.length;
}
u64 encode_resource(address output,u64 at,MetadataResource resource,address codes) on cpu {
    u64 begin=at+4u64;
    unsafe_position<u8>(unsafe_address(address_bits(output)+begin))=u8(resource.present);
    u64 next=begin+1u64;
    if(resource.present!=0u64){
        next=resource_field(output,next,resource.prefix);
        next=word(output,next,resource.types);
        next=word(output,next,resource.programs);
        next=resource_field(output,next,resource.abi);
        next=wide_word(output,next,resource.code_count);
        u64 i=0u64;
        while(i<resource.code_count){
            next=resource_field(output,next,bytes_at(codes,i));
            i+=1u64;
        }
    }
    word(output,at,next-begin);
    return next;
}
void encode_flat(MetadataObject object,MetadataFlatRows rows,address order,u64 binding_count,address output) on cpu {
    u64 at=word(output,0u64,1329810498u64);
    at=word(output,at,object.format_version);at=bytes(output,at,object.name);at=word(output,at,object.kind);
    if(object.kind==0u64){at=word(output,at,object.stack_bytes);}
    else if(object.kind==1u64){
        at=bytes(output,at,object.prefix);at=bytes(output,at,object.header);at=bytes(output,at,object.binding);
    }else{
        at=bytes(output,at,object.interface);at=word(output,at,object.requirement_count);
        u64 i=0u64;
        while(i<object.requirement_count){
            MetadataRequirement requirement=requirement_at(rows.requirements,i);
            at=bytes(output,at,requirement.name);at=word(output,at,requirement.kind);i+=1u64;
        }
        at=word(output,at,object.stack_bytes);
    }
    at=word(output,at,object.library_count);u64 i=0u64;
    while(i<object.library_count){at=bytes(output,at,bytes_at(rows.libraries,i));i+=1u64;}
    at=word(output,at,object.export_count);i=0u64;
    while(i<object.export_count){at=bytes(output,at,bytes_at(rows.exports,i));i+=1u64;}
    at=encode_resource(output,at,object.resource,rows.codes);at=word(output,at,binding_count);i=0u64;
    while(i<binding_count){
        MetadataBinding binding=ordered_binding_at(rows.bindings,order,i);
        at=bytes(output,at,binding.name);at=bytes(output,at,binding.value);i+=1u64;
    }
    at=word(output,at,object.frame_count);i=0u64;
    u64 call_cursor=0u64;
    while(i<object.frame_count){
        MetadataFrame frame=frame_at(rows.frames,i);
        at=bytes(output,at,frame.name);at=word(output,at,frame.has_coff);
        if(frame.has_coff!=0u64){at=word(output,at,frame.section);at=word(output,at,frame.start);}
        at=word(output,at,frame.local);at=word(output,at,frame.call_count);
        u64 call_index=0u64;
        while(call_index<frame.call_count){
            MetadataCall call=call_at(rows.calls,call_cursor);
            call_cursor+=1u64;
            at=word(output,at,call.kind);
            if(call.kind<2u64){at=word(output,at,call.offset);}
            else if(call.kind==3u64){at=bytes(output,at,call.reason);}
            call_index+=1u64;
        }
        i+=1u64;
    }
}

EncodedMetadata failed_metadata(u32 error,MetadataBytes conflict) on cpu {
    return EncodedMetadata(HostBytes(address(),0u64,HostReadError(0,0)),MetadataPreparation(error,conflict));
}

extern "C" EncodedMetadata encode_object_bytes(MetadataObject object,MetadataFlatRows rows) on cpu {
    MetadataBytes empty=MetadataBytes(address(),0u64);
    u64 count=object.definition_count+object.import_count;
    address order=address();
    BindingOrder ordered=BindingOrder(0u64,0u64);
    handle heap=GetProcessHeap();
    if(count!=0u64){
        order=HeapAlloc(heap,0,count*8u64);
        if(order==address()){return failed_metadata(5,empty);}
        ordered=order_bindings(rows.bindings,object.definition_count,count,order);
        if(ordered.conflict!=count){
            MetadataBytes name=binding_at(rows.bindings,ordered.conflict).name;
            HeapFree(heap,0,order);
            return failed_metadata(4,name);
        }
    }
    MetadataLayout shape=layout_flat(object,rows,order,ordered.count);
    if(shape.error!=0){
        if(order!=address()){HeapFree(heap,0,order);}
        return failed_metadata(shape.error,empty);
    }
    address output=HeapAlloc(heap,0,shape.length);
    if(output==address()){
        if(order!=address()){HeapFree(heap,0,order);}
        return failed_metadata(5,empty);
    }
    encode_flat(object,rows,order,ordered.count,output);
    if(order!=address()){HeapFree(heap,0,order);}
    return EncodedMetadata(HostBytes(output,shape.length,HostReadError(0,0)),MetadataPreparation(0,empty));
}

bool text_at(MetadataBytes text,u64 at,MetadataBytes expected) on cpu {
    u64 index=0u64;
    while (index<expected.length) {
        u8 actual=unsafe_position<u8>(unsafe_address(address_bits(text.bytes)+at+index));
        u8 wanted=unsafe_position<u8>(unsafe_address(address_bits(expected.bytes)+index));
        if (actual!=wanted) { return false; }
        index+=1u64;
    }
    return true;
}

extern "C" u64 rust_link_binding(MetadataBytes binding,MetadataBytes prefix,
    MetadataBytes library,address output) on cpu {
    if (prefix.length==library.length && text_at(prefix,0u64,library)) { return 0u64; }

    // Match the exact generated Rust directive: #[link(name="...")]
    let opening=array<u8,13>(u8(35),u8(91),u8(108),u8(105),u8(110),u8(107),u8(40),
        u8(110),u8(97),u8(109),u8(101),u8(61),u8(34));
    let closing=array<u8,3>(u8(34),u8(41),u8(93));
    let open=MetadataBytes(address_of(opening[0]),13u64);
    let close=MetadataBytes(address_of(closing[0]),3u64);
    u64 directive_bytes=open.length+prefix.length+close.length;
    bool render=address_bits(output)!=0u64;

    u64 at=0u64;
    u64 copied=0u64;
    u64 written=0u64;
    while (at+directive_bytes<=binding.length) {
        u64 name=at+open.length;
        if (text_at(binding,at,open) && text_at(binding,name,prefix) &&
                text_at(binding,name+prefix.length,close)) {
            u64 unchanged=name-copied;
            if (render) {
                address start=unsafe_address(address_bits(binding.bytes)+copied);
                copy(output,written,MetadataBytes(start,unchanged));
                copy(output,written+unchanged,library);
            }
            written+=unchanged+library.length;
            copied=name+prefix.length;
            at+=directive_bytes;
        } else {
            at+=1u64;
        }
    }
    if (copied==0u64) { return 0u64; }
    u64 remaining=binding.length-copied;
    if (render) {
        address start=unsafe_address(address_bits(binding.bytes)+copied);
        copy(output,written,MetadataBytes(start,remaining));
    }
    return written+remaining;
}

u64 manifest_fields_size(address values, u64 count) on cpu {
    u64 total = 8u64;
    u64 index = 0u64;
    while (index < count) {
        MetadataBytes item = bytes_at(values, index);
        total += 8u64 + item.length;
        index += 1u64;
    }
    return total;
}

u64 manifest_size(BuildManifest input) on cpu {
    u64 total = 8u64
        + 8u64 + input.path.length
        + 8u64 + input.root.length
        + 8u64 + input.working_directory.length
        + 8u64 + input.module_name.length
        + 8u64 + input.compiler.length
        + 4u64
        + 4u64;
    if (input.selection.tag == 1) {
        total += manifest_fields_size(input.selection.instances, input.selection.instance_count);
    } else {
        total += 8u64 + input.selection.first.length;
        if (input.selection.tag != 0) { total += 8u64 + input.selection.second.length; }
    }
    total += 8u64;
    u64 index = 0u64;
    while (index < input.source_count) {
        ManifestSource source = unsafe_position<ManifestSource>(
            unsafe_address(address_bits(input.sources) + index * size_of<ManifestSource>()));
        total += 8u64 + source.module_name.length
            + 8u64 + source.path.length
            + 8u64 + source.scope.length
            + 32u64;
        index += 1u64;
    }
    total += 8u64;
    index = 0u64;
    while (index < input.requirement_count) {
        ManifestRequirement requirement = unsafe_position<ManifestRequirement>(
            unsafe_address(address_bits(input.requirements) + index * size_of<ManifestRequirement>()));
        total += 8u64 + requirement.name.length + 8u64 + requirement.kind.length;
        index += 1u64;
    }
    total += 32u64 + 1u64;
    if (input.native_digest != address()) { total += 32u64; }
    total += 8u64;
    index = 0u64;
    while (index < input.declaration_count) {
        ManifestDeclaration declaration = unsafe_position<ManifestDeclaration>(
            unsafe_address(address_bits(input.declarations) + index * size_of<ManifestDeclaration>()));
        total += 4u64 + 8u64 + declaration.name.length;
        if (declaration.tag >= 4 && declaration.tag <= 6) {
            total += 8u64 + declaration.module_name.length;
            total += manifest_fields_size(declaration.imports, declaration.import_count);
        } else if (declaration.tag == 8) {
            total += 8u64 + declaration.module_name.length;
        }
        index += 1u64;
    }
    return total;
}

void write_manifest_bytes(address output, inout u64 offset, MetadataBytes value) on cpu {
    if (value.length != 0u64) {
        RtlMoveMemory(unsafe_address(address_bits(output) + offset), value.bytes, value.length);
        offset += value.length;
    }
}

void write_manifest_u32(address output, inout u64 offset, u32 value) on cpu {
    unsafe_position<u32>(unsafe_address(address_bits(output) + offset)) = value;
    offset += 4u64;
}

void write_manifest_u64(address output, inout u64 offset, u64 value) on cpu {
    unsafe_position<u64>(unsafe_address(address_bits(output) + offset)) = value;
    offset += 8u64;
}

void write_manifest_field(address output, inout u64 offset, MetadataBytes value) on cpu {
    write_manifest_u64(output, offset, value.length);
    write_manifest_bytes(output, offset, value);
}

void write_manifest_fields(address output, inout u64 offset, address values, u64 count) on cpu {
    write_manifest_u64(output, offset, count);
    u64 index = 0u64;
    while (index < count) {
        write_manifest_field(output, offset, bytes_at(values, index));
        index += 1u64;
    }
}

extern "C" bool metadata_valid_utf8(address bytes, u64 length) on cpu {
    u64 i = 0u64;
    while (i < length) {
        u32 b0 = u32(unsafe_position<u8>(unsafe_address(address_bits(bytes) + i)));
        if (b0 < 128) { i += 1u64; continue; }
        u64 avail = length - i;
        u32 b1 = avail > 1u64 ? u32(unsafe_position<u8>(unsafe_address(address_bits(bytes) + i + 1u64))) : 0;
        u32 b2 = avail > 2u64 ? u32(unsafe_position<u8>(unsafe_address(address_bits(bytes) + i + 2u64))) : 0;
        u32 b3 = avail > 3u64 ? u32(unsafe_position<u8>(unsafe_address(address_bits(bytes) + i + 3u64))) : 0;
        Utf8Prefix p = utf8_prefix(b0, b1, b2, b3, avail);
        if (p.issue != Utf8Issue::None || p.bytes == 0) { return false; }
        i += u64(p.bytes);
    }
    return true;
}

extern "C" HostBytes encode_build_manifest(BuildManifest input) on cpu {
    u64 total = manifest_size(input);
    address output = HeapAlloc(GetProcessHeap(), 0, total);
    if (output == address()) {
        return HostBytes(address(), 0u64, HostReadError(3, 0));
    }
    u64 offset = 0u64;
    write_manifest_u64(output, offset, BUILD_MANIFEST_MAGIC);
    write_manifest_field(output, offset, input.path);
    write_manifest_field(output, offset, input.root);
    write_manifest_field(output, offset, input.working_directory);
    write_manifest_field(output, offset, input.module_name);
    write_manifest_field(output, offset, input.compiler);
    write_manifest_u32(output, offset, input.max_parameter_bytes);

    write_manifest_u32(output, offset, input.selection.tag);
    if (input.selection.tag == 1) {
        write_manifest_fields(output, offset, input.selection.instances, input.selection.instance_count);
    } else {
        write_manifest_field(output, offset, input.selection.first);
        if (input.selection.tag != 0) { write_manifest_field(output, offset, input.selection.second); }
    }

    write_manifest_u64(output, offset, input.source_count);
    u64 index = 0u64;
    while (index < input.source_count) {
        ManifestSource source = unsafe_position<ManifestSource>(
            unsafe_address(address_bits(input.sources) + index * size_of<ManifestSource>()));
        write_manifest_field(output, offset, source.module_name);
        write_manifest_field(output, offset, source.path);
        write_manifest_field(output, offset, source.scope);
        write_manifest_bytes(output, offset, MetadataBytes(source.fingerprint, 32u64));
        index += 1u64;
    }

    write_manifest_u64(output, offset, input.requirement_count);
    index = 0u64;
    while (index < input.requirement_count) {
        ManifestRequirement requirement = unsafe_position<ManifestRequirement>(
            unsafe_address(address_bits(input.requirements) + index * size_of<ManifestRequirement>()));
        write_manifest_field(output, offset, requirement.name);
        write_manifest_field(output, offset, requirement.kind);
        index += 1u64;
    }

    write_manifest_bytes(output, offset, MetadataBytes(input.imports_digest, 32u64));
    u8 has_native = u8(input.native_digest != address());
    unsafe_position<u8>(unsafe_address(address_bits(output) + offset)) = has_native;
    offset += 1u64;
    if (has_native != u8(0)) {
        write_manifest_bytes(output, offset, MetadataBytes(input.native_digest, 32u64));
    }

    write_manifest_u64(output, offset, input.declaration_count);
    index = 0u64;
    while (index < input.declaration_count) {
        ManifestDeclaration declaration = unsafe_position<ManifestDeclaration>(
            unsafe_address(address_bits(input.declarations) + index * size_of<ManifestDeclaration>()));
        write_manifest_u32(output, offset, declaration.tag);
        write_manifest_field(output, offset, declaration.name);
        if (declaration.tag >= 4 && declaration.tag <= 6) {
            write_manifest_field(output, offset, declaration.module_name);
            write_manifest_fields(output, offset, declaration.imports, declaration.import_count);
        } else if (declaration.tag == 8) {
            write_manifest_field(output, offset, declaration.module_name);
        }
        index += 1u64;
    }
    return HostBytes(output, offset, HostReadError(0, 0));
}

// 2-pass exact-size JSON renderer (output == address() measures; non-null writes in place).
void json_put_byte(address output, inout u64 offset, u8 byte) on cpu {
    if (output != address()) {
        unsafe_position<u8>(unsafe_address(address_bits(output) + offset)) = byte;
    }
    offset += 1u64;
}

void json_put_lit<const N:u32>(address output, inout u64 offset, read array<u8,N> text) on cpu {
    if (output != address()) {
        RtlMoveMemory(unsafe_address(address_bits(output) + offset), address_of(text[0]), u64(N));
    }
    offset += u64(N);
}

u8 json_hex_nibble(u8 digit) on cpu {
    return digit < u8(10) ? u8(48) + digit : u8(87) + digit;
}

void json_put_hex(address output, inout u64 offset, MetadataBytes bytes) on cpu {
    json_put_byte(output, offset, u8(34));
    if (output == address()) {
        offset += bytes.length * 2u64;
    } else {
        u64 index = 0u64;
        while (index < bytes.length) {
            u8 byte = unsafe_position<u8>(unsafe_address(address_bits(bytes.bytes) + index));
            json_put_byte(output, offset, json_hex_nibble(byte >> 4));
            json_put_byte(output, offset, json_hex_nibble(byte & u8(15)));
            index += 1u64;
        }
    }
    json_put_byte(output, offset, u8(34));
}

void json_put_text(address output, inout u64 offset, MetadataBytes text) on cpu {
    json_put_byte(output, offset, u8(34));
    u64 start = 0u64;
    u64 index = 0u64;
    while (index < text.length) {
        u8 byte = unsafe_position<u8>(unsafe_address(address_bits(text.bytes) + index));
        if (byte < u8(32) || byte == u8(34) || byte == u8(92)) {
            if (start < index) {
                if (output != address()) {
                    RtlMoveMemory(unsafe_address(address_bits(output) + offset),
                        unsafe_address(address_bits(text.bytes) + start), index - start);
                }
                offset += index - start;
            }
            if (byte == u8(34)) { json_put_lit(output, offset, "\\\""); }
            else if (byte == u8(92)) { json_put_lit(output, offset, "\\\\"); }
            else if (byte == u8(10)) { json_put_lit(output, offset, "\\n"); }
            else if (byte == u8(13)) { json_put_lit(output, offset, "\\r"); }
            else if (byte == u8(9)) { json_put_lit(output, offset, "\\t"); }
            else {
                json_put_lit(output, offset, "\\u00");
                json_put_byte(output, offset, json_hex_nibble(byte >> 4));
                json_put_byte(output, offset, json_hex_nibble(byte & u8(15)));
            }
            start = index + 1u64;
        }
        index += 1u64;
    }
    if (start < index) {
        if (output != address()) {
            RtlMoveMemory(unsafe_address(address_bits(output) + offset),
                unsafe_address(address_bits(text.bytes) + start), index - start);
        }
        offset += index - start;
    }
    json_put_byte(output, offset, u8(34));
}

void json_put_u32(address output, inout u64 offset, u32 value) on cpu {
    u32 remaining = value;
    u32 place = 1000000000;
    while (place > 1 && remaining < place) { place /= 10; }
    while (place != 0) {
        u32 digit = remaining / place;
        remaining -= digit * place;
        place /= 10;
        json_put_byte(output, offset, u8(48 + digit));
    }
}

void json_put_path(address output, inout u64 offset, MetadataBytes path) on cpu {
    json_put_lit(output, offset, "{\"text\":");
    if (metadata_valid_utf8(path.bytes, path.length)) { json_put_text(output, offset, path); }
    else { json_put_lit(output, offset, "null"); }
    json_put_lit(output, offset, ",\"encoded_bytes\":");
    json_put_hex(output, offset, path);
    json_put_byte(output, offset, u8(125));
}

void json_put_names(address output, inout u64 offset, address names, u64 start, u64 count) on cpu {
    u64 index = 0u64;
    while (index < count) {
        if (index != 0u64) { json_put_byte(output, offset, u8(44)); }
        json_put_text(output, offset, bytes_at(names, start + index));
        index += 1u64;
    }
}

void json_put_selection(address output, inout u64 offset, ManifestSelection sel) on cpu {
    if (sel.tag == 1) {
        json_put_lit(output, offset, "\"kind\":\"module\",\"instances\":[");
        json_put_names(output, offset, sel.instances, 0u64, sel.instance_count);
        json_put_byte(output, offset, u8(93));
        return;
    }
    if (sel.tag == 0) { json_put_lit(output, offset, "\"kind\":\"application\",\"entry\":"); }
    else if (sel.tag == 2) { json_put_lit(output, offset, "\"kind\":\"algorithm_library\",\"entry\":"); }
    else { json_put_lit(output, offset, "\"kind\":\"entry_image\",\"entry\":"); }
    json_put_text(output, offset, sel.first);
    if (sel.tag != 0) {
        if (sel.tag == 2) { json_put_lit(output, offset, ",\"prefix\":"); }
        else { json_put_lit(output, offset, ",\"target\":"); }
        json_put_text(output, offset, sel.second);
    }
}

void json_put_sources(address output, inout u64 offset, address sources, u64 count) on cpu {
    u64 index = 0u64;
    while (index < count) {
        if (index != 0u64) { json_put_byte(output, offset, u8(44)); }
        ManifestSource row = unsafe_position<ManifestSource>(
            unsafe_address(address_bits(sources) + index * size_of<ManifestSource>()));
        json_put_lit(output, offset, "{\"module\":");
        json_put_text(output, offset, row.module_name);
        json_put_lit(output, offset, ",\"path\":");
        json_put_path(output, offset, row.path);
        json_put_lit(output, offset, ",\"scope\":");
        json_put_text(output, offset, row.scope);
        json_put_lit(output, offset, ",\"fingerprint\":");
        json_put_hex(output, offset, MetadataBytes(row.fingerprint, 32u64));
        json_put_byte(output, offset, u8(125));
        index += 1u64;
    }
}

void json_put_requirements(address output, inout u64 offset, address requirements, u64 count) on cpu {
    u64 index = 0u64;
    while (index < count) {
        if (index != 0u64) { json_put_byte(output, offset, u8(44)); }
        ManifestRequirement row = unsafe_position<ManifestRequirement>(
            unsafe_address(address_bits(requirements) + index * size_of<ManifestRequirement>()));
        json_put_lit(output, offset, "{\"name\":");
        json_put_text(output, offset, row.name);
        json_put_lit(output, offset, ",\"requirement\":");
        json_put_text(output, offset, row.kind);
        json_put_byte(output, offset, u8(125));
        index += 1u64;
    }
}

void json_put_declarations(address output, inout u64 offset, address decls, u64 count, address names) on cpu {
    u64 index = 0u64;
    while (index < count) {
        if (index != 0u64) { json_put_byte(output, offset, u8(44)); }
        ManifestDecodedDeclaration row = unsafe_position<ManifestDecodedDeclaration>(
            unsafe_address(address_bits(decls) + index * size_of<ManifestDecodedDeclaration>()));
        json_put_lit(output, offset, "{\"kind\":");
        if (row.tag == 0) { json_put_lit(output, offset, "\"constant\""); }
        else if (row.tag == 1) { json_put_lit(output, offset, "\"record\""); }
        else if (row.tag == 2) { json_put_lit(output, offset, "\"type_set\""); }
        else if (row.tag == 3) { json_put_lit(output, offset, "\"external\""); }
        else if (row.tag == 4) { json_put_lit(output, offset, "\"value_name\""); }
        else if (row.tag == 5) { json_put_lit(output, offset, "\"record_name\""); }
        else if (row.tag == 6) { json_put_lit(output, offset, "\"type_set_name\""); }
        else if (row.tag == 7) { json_put_lit(output, offset, "\"implementation\""); }
        else { json_put_lit(output, offset, "\"compiled_contract\""); }
        json_put_lit(output, offset, ",\"name\":");
        json_put_text(output, offset, row.name);
        if (row.tag >= 4 && row.tag <= 6) {
            json_put_lit(output, offset, ",\"module\":");
            json_put_text(output, offset, row.module_name);
            json_put_lit(output, offset, ",\"imports\":[");
            json_put_names(output, offset, names, row.import_start, row.import_count);
            json_put_byte(output, offset, u8(93));
        } else if (row.tag == 8) {
            json_put_lit(output, offset, ",\"provider\":");
            json_put_text(output, offset, row.module_name);
        }
        json_put_byte(output, offset, u8(125));
        index += 1u64;
    }
}

u64 render_manifest_json(address output, ManifestJsonInput input) on cpu {
    u64 offset = 0u64;
    json_put_lit(output, offset, "{\"kind\":\"build_inputs\",\"artifact_sha256\":");
    json_put_hex(output, offset, input.artifact_digest);
    json_put_lit(output, offset, ",\"path_encoding\":\"rust_os_str_encoded_bytes\",\"input\":");
    json_put_path(output, offset, input.path);
    json_put_lit(output, offset, ",\"root\":");
    json_put_path(output, offset, input.root);
    json_put_lit(output, offset, ",\"working_directory\":");
    json_put_path(output, offset, input.working_directory);
    json_put_lit(output, offset, ",\"module\":");
    json_put_text(output, offset, input.module_name);
    json_put_lit(output, offset, ",\"compiler\":");
    json_put_text(output, offset, input.compiler);
    json_put_lit(output, offset, ",\"max_parameter_bytes\":");
    json_put_u32(output, offset, input.max_parameter_bytes);
    json_put_lit(output, offset, ",\"selection\":{");
    json_put_selection(output, offset, unsafe_position<ManifestDecoded>(input.decoded).selection);
    json_put_lit(output, offset, "},\"sources\":[");
    json_put_sources(output, offset, unsafe_position<ManifestDecoded>(input.decoded).sources,
        unsafe_position<ManifestDecoded>(input.decoded).source_count);
    json_put_lit(output, offset, "],\"public_execution_requirements\":[");
    json_put_requirements(output, offset, unsafe_position<ManifestDecoded>(input.decoded).requirements,
        unsafe_position<ManifestDecoded>(input.decoded).requirement_count);
    json_put_lit(output, offset, "],\"imports_fingerprint\":");
    json_put_hex(output, offset, MetadataBytes(input.imports_digest, 32u64));
    json_put_lit(output, offset, ",\"native_fingerprint\":");
    if (input.native_digest == address()) { json_put_lit(output, offset, "null"); }
    else { json_put_hex(output, offset, MetadataBytes(input.native_digest, 32u64)); }
    json_put_lit(output, offset, ",\"declarations\":[");
    json_put_declarations(output, offset, unsafe_position<ManifestDecoded>(input.decoded).declarations,
        unsafe_position<ManifestDecoded>(input.decoded).declaration_count,
        unsafe_position<ManifestDecoded>(input.decoded).names);
    json_put_lit(output, offset, "]}");
    return offset;
}

extern "C" HostBytes encode_manifest_json(ManifestJsonInput input) on cpu {
    u64 total = render_manifest_json(address(), input);
    address output = HeapAlloc(GetProcessHeap(), 0, total);
    if (output == address()) { return HostBytes(address(), 0u64, HostReadError(3, 0)); }
    u64 written = render_manifest_json(output, input);
    return HostBytes(output, written, HostReadError(0, 0));
}
