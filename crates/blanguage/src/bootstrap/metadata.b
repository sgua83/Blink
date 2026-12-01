module bootstrap.metadata;

extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address allocation) on cpu from "ucrtbase.dll";

struct BindingOrder {u64 count;u64 conflict;};
struct MetadataLayout {u64 length;u32 error;};
MetadataRequirement requirement_at(read MetadataInput input,u64 index) on cpu {
    return unsafe_position<MetadataRequirement>(unsafe_address(address_bits(input.requirements)+index*REQUIREMENT_BYTES));
}
MetadataBinding binding_at(address bindings, u64 index) on cpu {
    return unsafe_position<MetadataBinding>(unsafe_address(address_bits(bindings) + index * BINDING_BYTES));
}
u64 binding_index(address order, u64 index) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(order) + index * 8u64));
}
void put_binding_index(address order, u64 index, u64 value) on cpu {
    unsafe_position<u64>(unsafe_address(address_bits(order) + index * 8u64)) = value;
}
i32 compare_binding_bytes(MetadataBytes left, MetadataBytes right) on cpu {
    return compare_name(NameBytes(left.bytes, left.length), NameBytes(right.bytes, right.length));
}
extern "C" bool binding_before(address left, address right, address bindings) on cpu {
    u64 a = unsafe_position<u64>(left);
    u64 b = unsafe_position<u64>(right);
    i32 names = compare_binding_bytes(binding_at(bindings, a).name, binding_at(bindings, b).name);
    return names < 0 || (names == 0 && a < b);
}
BindingOrder order_bindings(address bindings, u64 definitions, u64 count, address order) on cpu {
    // Place the definition permutation after enough space for all imports.
    // Each output consumes at least one input, so the write cursor stays
    // behind the unread definition indices throughout the merge.
    u64 definition_start = count - definitions;
    address definition_order = unsafe_address(address_bits(order) + definition_start * 8u64);
    u64 at = 0u64;
    while (at < definitions) {
        put_binding_index(definition_order, at, at);
        at += 1u64;
    }
    sort_rows<u64>(definition_order, definitions, bindings, c_function(binding_before));

    u64 unique = 0u64;
    u64 imported = definitions;
    at = 0u64;
    while (at < definitions) {
        u64 selected = binding_index(definition_order, at);
        MetadataBinding binding = binding_at(bindings, selected);
        i32 relation = i32(1);
        if (imported < count) {
            relation = compare_binding_bytes(binding_at(bindings, imported).name, binding.name);
        }
        if (relation < 0) {
            put_binding_index(order, unique, imported);
            unique += 1u64;
            imported += 1u64;
            continue;
        }

        at += 1u64;
        while (at < definitions) {
            u64 index = binding_index(definition_order, at);
            MetadataBinding next = binding_at(bindings, index);
            if (compare_binding_bytes(binding.name, next.name) != 0) { break; }
            selected = index;
            binding = next;
            at += 1u64;
        }
        if (relation == 0) {
            if (compare_binding_bytes(binding.value, binding_at(bindings, imported).value) != 0) {
                return BindingOrder(unique, imported);
            }
            selected = imported;
            imported += 1u64;
        }
        put_binding_index(order, unique, selected);
        unique += 1u64;
    }
    while (imported < count) {
        put_binding_index(order, unique, imported);
        unique += 1u64;
        imported += 1u64;
    }
    return BindingOrder(unique, count);
}
MetadataBinding ordered_binding_at(read MetadataInput input, u64 index) on cpu {
    return binding_at(input.bindings, binding_index(input.binding_order, index));
}
MetadataLayout invalid(u32 error) on cpu {return MetadataLayout(0u64,error);}

MetadataLayout layout(read MetadataInput input,MetadataObjectHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.name) {
    if(input.object.name.length>4294967295u64){return invalid(2);}
    u64 at=16u64+input.object.name.length;
    if(input.object.kind==0u64){at+=4u64;}
    else if(input.object.kind==1u64){
        if(input.object.prefix.length>4294967295u64 || input.object.header.length>4294967295u64 || input.object.binding.length>4294967295u64){return invalid(2);}
        at+=12u64+input.object.prefix.length+input.object.header.length+input.object.binding.length;
    }else{
        if(input.object.interface.length>4294967295u64){return invalid(2);}
        if(input.object.requirement_count>4294967295u64){return invalid(1);}
        at+=12u64+input.object.interface.length;
        if(at>4294967295u64){return invalid(3);}
        u64 i=0u64;
        while(i<input.object.requirement_count){
            MetadataRequirement requirement=requirement_at(input,i);
            if(requirement.name.length>4294967295u64){return invalid(2);}
            at+=8u64+requirement.name.length;
            if(at>4294967295u64){return invalid(3);}
            i+=1u64;
        }
    }
    if(at>4294967295u64){return invalid(3);}
    if(input.object.library_count>4294967295u64 || input.object.export_count>4294967295u64 || input.binding_count>4294967295u64 || input.object.frame_count>4294967295u64){return invalid(1);}
    at+=4u64;u64 i=0u64;
    while(i<input.object.library_count){
        MetadataBytes value=host.name(input.source,MetadataStringGroup::Library,i);
        if(value.length>4294967295u64){return invalid(2);}
        at+=4u64+value.length;if(at>4294967295u64){return invalid(3);}i+=1u64;
    }
    at+=4u64;i=0u64;
    while(i<input.object.export_count){
        MetadataBytes value=host.name(input.source,MetadataStringGroup::Export,i);
        if(value.length>4294967295u64){return invalid(2);}
        at+=4u64+value.length;if(at>4294967295u64){return invalid(3);}i+=1u64;
    }
    u64 resource_length=1u64;
    if(input.object.resource.present!=0u64){
        resource_length+=32u64+input.object.resource.prefix.length+input.object.resource.abi.length;
        if(resource_length>4294967295u64){return invalid(2);}
        i=0u64;
        while(i<input.object.resource.code_count){
            resource_length+=8u64+host.name(input.source,MetadataStringGroup::Code,i).length;
            if(resource_length>4294967295u64){return invalid(2);}
            i+=1u64;
        }
    }
    at+=4u64+resource_length;
    if(at>4294967295u64){return invalid(3);}
    at+=4u64;i=0u64;
    while(i<input.binding_count){
        MetadataBinding value=ordered_binding_at(input,i);
        if(value.name.length>4294967295u64 || value.value.length>4294967295u64){return invalid(2);}
        at+=8u64+value.name.length+value.value.length;
        if(at>4294967295u64){return invalid(3);}i+=1u64;
    }
    at+=4u64;i=0u64;
    while(i<input.object.frame_count){
        MetadataFrame frame=host.frame(input.source,i);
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
            MetadataCall call=host.call(input.source,i,call_index);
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
MetadataPreparation prepare_object(MetadataObject object,address source,address context,MetadataObjectHost host,
    MetadataRowsHost rows,address memory,u64 count) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.name)
    requires nonzero(rows.requirement) requires nonzero(rows.binding) requires nonzero(rows.consume) {
    address requirements=unsafe_address(address_bits(memory)+size_of<MetadataInput>());
    address bindings=unsafe_address(address_bits(requirements)+object.requirement_count*REQUIREMENT_BYTES);
    address order=unsafe_address(address_bits(bindings)+count*BINDING_BYTES);
    u64 i=0u64;
    while(i<object.requirement_count){
        address at=unsafe_address(address_bits(requirements)+i*REQUIREMENT_BYTES);
        unsafe_position<MetadataRequirement>(at)=rows.requirement(context);
        i+=1u64;
    }
    i=0u64;
    while(i<count){
        address at=unsafe_address(address_bits(bindings)+i*BINDING_BYTES);
        unsafe_position<MetadataBinding>(at)=rows.binding(context,i);
        i+=1u64;
    }
    BindingOrder ordered=order_bindings(bindings,object.definition_count,count,order);
    if(ordered.conflict!=count){return MetadataPreparation(4,binding_at(bindings,ordered.conflict).name);}
    unsafe_position<MetadataInput>(memory)=MetadataInput(object,source,requirements,bindings,order,ordered.count);
    MetadataLayout shape=layout(unsafe_position<MetadataInput>(memory),host);
    if(shape.error==0){rows.consume(context,memory,shape.length);}
    return MetadataPreparation(shape.error,MetadataBytes(address(),0u64));
}

extern "C" MetadataPreparation with_object(MetadataObject object,address source,address context,
    MetadataObjectHost host,MetadataRowsHost rows) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.name)
    requires nonzero(rows.requirement) requires nonzero(rows.binding) requires nonzero(rows.consume) {
    u64 count=object.definition_count+object.import_count;
    address memory=malloc(size_of<MetadataInput>()+object.requirement_count*REQUIREMENT_BYTES+count*(BINDING_BYTES+8u64));
    if(memory==address()){return MetadataPreparation(5,MetadataBytes(address(),0u64));}
    MetadataPreparation result=prepare_object(object,source,context,host,rows,memory,count);
    free(memory);
    return result;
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
u64 encode_resource(address output,u64 at,MetadataResource resource,address source,MetadataObjectHost host) on cpu
    requires nonzero(host.name) {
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
            next=resource_field(output,next,host.name(source,MetadataStringGroup::Code,i));
            i+=1u64;
        }
    }
    word(output,at,next-begin);
    return next;
}
extern "C" void encode(read MetadataInput input,address output,MetadataObjectHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call) requires nonzero(host.name) {
    u64 at=word(output,0u64,1329810498u64);
    at=word(output,at,input.object.format_version);at=bytes(output,at,input.object.name);at=word(output,at,input.object.kind);
    if(input.object.kind==0u64){at=word(output,at,input.object.stack_bytes);}
    else if(input.object.kind==1u64){
        at=bytes(output,at,input.object.prefix);at=bytes(output,at,input.object.header);at=bytes(output,at,input.object.binding);
    }else{
        at=bytes(output,at,input.object.interface);at=word(output,at,input.object.requirement_count);
        u64 i=0u64;
        while(i<input.object.requirement_count){
            MetadataRequirement requirement=requirement_at(input,i);
            at=bytes(output,at,requirement.name);at=word(output,at,requirement.kind);i+=1u64;
        }
        at=word(output,at,input.object.stack_bytes);
    }
    at=word(output,at,input.object.library_count);u64 i=0u64;
    while(i<input.object.library_count){at=bytes(output,at,host.name(input.source,MetadataStringGroup::Library,i));i+=1u64;}
    at=word(output,at,input.object.export_count);i=0u64;
    while(i<input.object.export_count){at=bytes(output,at,host.name(input.source,MetadataStringGroup::Export,i));i+=1u64;}
    at=encode_resource(output,at,input.object.resource,input.source,host);at=word(output,at,input.binding_count);i=0u64;
    while(i<input.binding_count){
        MetadataBinding binding=ordered_binding_at(input,i);
        at=bytes(output,at,binding.name);at=bytes(output,at,binding.value);i+=1u64;
    }
    at=word(output,at,input.object.frame_count);i=0u64;
    while(i<input.object.frame_count){
        MetadataFrame frame=host.frame(input.source,i);
        at=bytes(output,at,frame.name);at=word(output,at,frame.has_coff);
        if(frame.has_coff!=0u64){at=word(output,at,frame.section);at=word(output,at,frame.start);}
        at=word(output,at,frame.local);at=word(output,at,frame.call_count);
        u64 call_index=0u64;
        while(call_index<frame.call_count){
            MetadataCall call=host.call(input.source,i,call_index);at=word(output,at,call.kind);
            if(call.kind<2u64){at=word(output,at,call.offset);}
            else if(call.kind==3u64){at=bytes(output,at,call.reason);}
            call_index+=1u64;
        }
        i+=1u64;
    }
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

struct ManifestWriter { address output; u64 cursor; };

void manifest_word<const Emit: u32>(inout ManifestWriter writer, u32 value) on cpu {
    if (Emit != 0) { word(writer.output, writer.cursor, u64(value)); }
    writer.cursor += 4u64;
}

void manifest_count<const Emit: u32>(inout ManifestWriter writer, u64 value) on cpu {
    if (Emit != 0) { wide_word(writer.output, writer.cursor, value); }
    writer.cursor += 8u64;
}

void manifest_payload<const Emit: u32>(inout ManifestWriter writer, MetadataBytes value) on cpu {
    if (Emit != 0) { copy(writer.output, writer.cursor, value); }
    writer.cursor += value.length;
}

void manifest_field<const Emit: u32>(inout ManifestWriter writer, MetadataBytes value) on cpu {
    manifest_count<Emit>(writer, value.length);
    manifest_payload<Emit>(writer, value);
}

void manifest_fields<const Emit: u32>(inout ManifestWriter writer, address values, u64 count,
    cfn<MetadataBytes,address,u64> ensures memory(read) name) on cpu requires nonzero(name) {
    manifest_count<Emit>(writer, count);
    u64 index = 0u64;
    while (index < count) {
        manifest_field<Emit>(writer, name(values, index));
        index += 1u64;
    }
}

void manifest_request<const Emit: u32>(inout ManifestWriter writer, ManifestSelection selection,
    cfn<MetadataBytes,address,u64> ensures memory(read) name) on cpu requires nonzero(name) {
    manifest_word<Emit>(writer, selection.tag);
    if (selection.tag == 1) {
        manifest_fields<Emit>(writer, selection.instances, selection.instance_count, name);
    } else {
        manifest_field<Emit>(writer, selection.first);
        if (selection.tag != 0) { manifest_field<Emit>(writer, selection.second); }
    }
}

void manifest_sources<const Emit: u32>(inout ManifestWriter writer, BuildManifest input, ManifestHost host) on cpu
    requires nonzero(host.source) requires nonzero(host.requirement) {
    manifest_count<Emit>(writer, input.source_count);
    u64 index = 0u64;
    while (index < input.source_count) {
        ManifestSource source = host.source(input.context, index);
        manifest_field<Emit>(writer, source.module_name);
        manifest_field<Emit>(writer, source.path);
        manifest_field<Emit>(writer, source.scope);
        manifest_payload<Emit>(writer, MetadataBytes(source.fingerprint, 32u64));
        index += 1u64;
    }

    manifest_count<Emit>(writer, input.requirement_count);
    index = 0u64;
    while (index < input.requirement_count) {
        ManifestRequirement requirement = host.requirement(input.context, index);
        manifest_field<Emit>(writer, requirement.name);
        manifest_field<Emit>(writer, requirement.kind);
        index += 1u64;
    }
}

void manifest_declarations<const Emit: u32>(inout ManifestWriter writer, BuildManifest input, ManifestHost host) on cpu
    requires nonzero(host.name) requires nonzero(host.declaration) {
    manifest_count<Emit>(writer, input.declaration_count);
    u64 index = 0u64;
    while (index < input.declaration_count) {
        ManifestDeclaration declaration = host.declaration(input.declarations);
        manifest_word<Emit>(writer, declaration.tag);
        manifest_field<Emit>(writer, declaration.name);
        if (declaration.tag >= 4 && declaration.tag <= 6) {
            manifest_field<Emit>(writer, declaration.module_name);
            manifest_fields<Emit>(writer, declaration.imports, declaration.import_count, host.name);
        } else if (declaration.tag == 8) {
            manifest_field<Emit>(writer, declaration.module_name);
        }
        index += 1u64;
    }
}

u64 write_build_manifest<const Emit: u32>(u64 magic, BuildManifest input, ManifestHost host, address output) on cpu
    requires nonzero(host.name) requires nonzero(host.source)
    requires nonzero(host.requirement) requires nonzero(host.declaration) {
    ManifestWriter writer = ManifestWriter(output, 0u64);
    manifest_count<Emit>(writer, magic);
    manifest_field<Emit>(writer, input.path);
    manifest_field<Emit>(writer, input.root);
    manifest_field<Emit>(writer, input.working_directory);
    manifest_field<Emit>(writer, input.module_name);
    manifest_field<Emit>(writer, input.compiler);
    manifest_word<Emit>(writer, input.max_parameter_bytes);
    manifest_request<Emit>(writer, input.selection, host.name);
    manifest_sources<Emit>(writer, input, host);
    manifest_payload<Emit>(writer, MetadataBytes(input.imports_digest, 32u64));
    bool has_native = address_bits(input.native_digest) != 0u64;
    if (Emit != 0) { unsafe_position<u8>(unsafe_address(address_bits(output) + writer.cursor)) = u8(has_native); }
    writer.cursor += 1u64;
    if (has_native) { manifest_payload<Emit>(writer, MetadataBytes(input.native_digest, 32u64)); }
    manifest_declarations<Emit>(writer, input, host);
    return writer.cursor;
}

extern "C" u64 build_manifest_length(BuildManifest input, ManifestHost host) on cpu
    requires nonzero(host.name) requires nonzero(host.source)
    requires nonzero(host.requirement) requires nonzero(host.declaration) {
    return write_build_manifest<0>(0u64, input, host, unsafe_address(0u64));
}

extern "C" u64 encode_build_manifest(u64 magic, BuildManifest input, ManifestHost host, address output) on cpu
    requires nonzero(host.name) requires nonzero(host.source)
    requires nonzero(host.requirement) requires nonzero(host.declaration) {
    return write_build_manifest<1>(magic, input, host, output);
}
