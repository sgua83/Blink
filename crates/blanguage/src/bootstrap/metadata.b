module bootstrap.metadata;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address allocation) on cpu from "ucrtbase.dll";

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
    if(count!=0u64){
        order=malloc(count*8u64);
        if(order==address()){return failed_metadata(5,empty);}
        ordered=order_bindings(rows.bindings,object.definition_count,count,order);
        if(ordered.conflict!=count){
            MetadataBytes name=binding_at(rows.bindings,ordered.conflict).name;
            free(order);
            return failed_metadata(4,name);
        }
    }
    MetadataLayout shape=layout_flat(object,rows,order,ordered.count);
    if(shape.error!=0){
        free(order);
        return failed_metadata(shape.error,empty);
    }
    address output=HeapAlloc(GetProcessHeap(),0,shape.length);
    if(output==address()){
        free(order);
        return failed_metadata(5,empty);
    }
    encode_flat(object,rows,order,ordered.count,output);
    free(order);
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

void manifest_payload(BuildManifestWriter writer, MetadataBytes value) on cpu requires nonzero(writer.append) {
    if (value.length != 0u64) { writer.append(writer.output,value); }
}

void manifest_word(BuildManifestWriter writer, u32 value) on cpu requires nonzero(writer.append) {
    writer.append(writer.output,MetadataBytes(address_of(value),4u64));
}

void manifest_count(BuildManifestWriter writer, u64 value) on cpu requires nonzero(writer.append) {
    writer.append(writer.output,MetadataBytes(address_of(value),8u64));
}

void manifest_field(BuildManifestWriter writer, MetadataBytes value) on cpu requires nonzero(writer.append) {
    manifest_count(writer,value.length);
    manifest_payload(writer,value);
}

void manifest_fields(BuildManifestWriter writer, address values, u64 count,
    cfn<MetadataBytes,address,u64> ensures memory(read) name) on cpu requires nonzero(name) requires nonzero(writer.append) {
    manifest_count(writer, count);
    u64 index = 0u64;
    while (index < count) {
        manifest_field(writer, name(values, index));
        index += 1u64;
    }
}

void manifest_request(BuildManifestWriter writer, ManifestSelection selection,
    cfn<MetadataBytes,address,u64> ensures memory(read) name) on cpu requires nonzero(name) requires nonzero(writer.append) {
    manifest_word(writer, selection.tag);
    if (selection.tag == 1) {
        manifest_fields(writer, selection.instances, selection.instance_count, name);
    } else {
        manifest_field(writer, selection.first);
        if (selection.tag != 0) { manifest_field(writer, selection.second); }
    }
}

void manifest_sources(BuildManifestWriter writer, BuildManifest input, ManifestHost host) on cpu
    requires nonzero(host.source) requires nonzero(host.requirement) requires nonzero(writer.append) {
    manifest_count(writer, input.source_count);
    u64 index = 0u64;
    while (index < input.source_count) {
        ManifestSource source = host.source(input.context, index);
        manifest_field(writer, source.module_name);
        manifest_field(writer, source.path);
        manifest_field(writer, source.scope);
        manifest_payload(writer, MetadataBytes(source.fingerprint, 32u64));
        index += 1u64;
    }

    manifest_count(writer, input.requirement_count);
    index = 0u64;
    while (index < input.requirement_count) {
        ManifestRequirement requirement = host.requirement(input.context, index);
        manifest_field(writer, requirement.name);
        manifest_field(writer, requirement.kind);
        index += 1u64;
    }
}

void manifest_declarations(BuildManifestWriter writer, BuildManifest input, ManifestHost host) on cpu
    requires nonzero(host.name) requires nonzero(host.declaration) requires nonzero(writer.append) {
    manifest_count(writer, input.declaration_count);
    u64 index = 0u64;
    while (index < input.declaration_count) {
        ManifestDeclaration declaration = host.declaration(input.declarations);
        manifest_word(writer, declaration.tag);
        manifest_field(writer, declaration.name);
        if (declaration.tag >= 4 && declaration.tag <= 6) {
            manifest_field(writer, declaration.module_name);
            manifest_fields(writer, declaration.imports, declaration.import_count, host.name);
        } else if (declaration.tag == 8) {
            manifest_field(writer, declaration.module_name);
        }
        index += 1u64;
    }
}

extern "C" void encode_build_manifest(BuildManifest input, ManifestHost host, BuildManifestWriter writer) on cpu
    requires nonzero(host.name) requires nonzero(host.source)
    requires nonzero(host.requirement) requires nonzero(host.declaration) requires nonzero(writer.append) {
    manifest_count(writer, BUILD_MANIFEST_MAGIC);
    manifest_field(writer, input.path);
    manifest_field(writer, input.root);
    manifest_field(writer, input.working_directory);
    manifest_field(writer, input.module_name);
    manifest_field(writer, input.compiler);
    manifest_word(writer, input.max_parameter_bytes);
    manifest_request(writer, input.selection, host.name);
    manifest_sources(writer, input, host);
    manifest_payload(writer, MetadataBytes(input.imports_digest, 32u64));
    u8 has_native = u8(input.native_digest != address());
    writer.append(writer.output, MetadataBytes(address_of(has_native), 1u64));
    if (has_native != 0) { manifest_payload(writer, MetadataBytes(input.native_digest, 32u64)); }
    manifest_declarations(writer, input, host);
}
