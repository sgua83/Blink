module bootstrap.metadata_read;

extern "C" address realloc(address memory,u64 bytes) on cpu from "ucrtbase.dll";
import blink.windows.coff;
import bootstrap.metadata;

ReadBytes empty() on cpu {return ReadBytes(unsafe_address(0u64),0u64);}
address at(address bytes,u64 offset) on cpu {return unsafe_address(address_bits(bytes)+offset);}
MetaWord number(inout MetaCursor cursor,u64 width,u32 error) on cpu {
    if(cursor.input.length-cursor.position<width){return MetaWord(0u64,error);}
    u64 value=0u64;u64 i=0u64;
    while(i<width){
        value=value|(u64(unsafe_position<u8>(at(cursor.input.bytes,cursor.position+i)))<<(i*8u64));
        i+=1u64;
    }
    cursor.position+=width;
    return MetaWord(value,0);
}
extern "C" MetaWord word(inout MetaCursor cursor) on cpu {
    return number(cursor,4u64,1);
}
MetaField take_range(inout MetaCursor cursor, u64 length, bool text) on cpu {
    if (length > cursor.input.length - cursor.position) {
        if (text && length > 18446744073709551615u64 - cursor.position) { return MetaField(empty(),9); }
        return MetaField(empty(),8);
    }
    ReadBytes field = ReadBytes(at(cursor.input.bytes,cursor.position),length);
    cursor.position += length;
    return MetaField(field,0);
}
MetaField resource_range(inout MetaCursor cursor,bool text) on cpu {
    MetaWord length=number(cursor,8u64,8);
    if(length.error!=0){return MetaField(empty(),length.error);}
    return take_range(cursor,length.value,text);
}
extern "C" MetaField resource_text(inout MetaCursor cursor) on cpu {
    return resource_range(cursor,true);
}
extern "C" MetaResourceHead resource_head(inout MetaCursor cursor) on cpu {
    MetaWord present=number(cursor,1u64,8);
    if(present.error!=0){return MetaResourceHead(0u64,empty(),present.error);}
    if(present.value==0u64){return MetaResourceHead(0u64,empty(),0);}
    if(present.value!=1u64){return MetaResourceHead(0u64,empty(),10);}
    MetaField prefix=resource_range(cursor,true);
    return MetaResourceHead(1u64,prefix.value,prefix.error);
}
extern "C" MetaResourceBody resource_body(inout MetaCursor cursor) on cpu {
    MetaWord types=number(cursor,4u64,8);
    if(types.error!=0){return MetaResourceBody(0u64,0u64,empty(),0u64,types.error);}
    MetaWord programs=number(cursor,4u64,8);
    if(programs.error!=0){return MetaResourceBody(0u64,0u64,empty(),0u64,programs.error);}
    MetaField abi=resource_range(cursor,false);
    if(abi.error!=0){return MetaResourceBody(0u64,0u64,empty(),0u64,abi.error);}
    MetaWord code=number(cursor,8u64,8);
    return MetaResourceBody(types.value,programs.value,abi.value,code.value,code.error);
}
MetaField bytes(inout MetaCursor cursor) on cpu {
    MetaWord length=word(cursor);if(length.error!=0){return MetaField(empty(),length.error);}
    if(length.value>cursor.input.length-cursor.position){return MetaField(empty(),2);}
    ReadBytes value=ReadBytes(at(cursor.input.bytes,cursor.position),length.value);
    cursor.position+=length.value;return MetaField(value,0);
}
MetaHeader bad_header(u32 error) on cpu {
    return MetaHeader(empty(),0u64,empty(),empty(),empty(),empty(),0u64,0u64,error);
}
extern "C" MetaHeader header(inout MetaCursor cursor,u64 format) on cpu {
    MetaWord magic=word(cursor);if(magic.error!=0){return bad_header(magic.error);}
    if(magic.value!=1329810498u64){return bad_header(3);}
    MetaWord version=word(cursor);if(version.error!=0){return bad_header(version.error);}
    if(version.value!=format){return bad_header(3);}
    MetaField name=bytes(cursor);if(name.error!=0){return bad_header(name.error);}
    MetaWord kind=word(cursor);if(kind.error!=0){return bad_header(kind.error);}
    if(kind.value>2u64){return bad_header(4);}
    MetaHeader value=MetaHeader(name.value,kind.value,empty(),empty(),empty(),empty(),0u64,0u64,0);
    if(kind.value==2u64){
        MetaField interface=bytes(cursor);if(interface.error!=0){return bad_header(interface.error);}
        MetaWord count=word(cursor);if(count.error!=0){return bad_header(count.error);}
        value.interface=interface.value;value.requirements=count.value;
    }else if(kind.value==1u64){
        MetaField prefix=bytes(cursor);if(prefix.error!=0){return bad_header(prefix.error);}
        MetaField header=bytes(cursor);if(header.error!=0){return bad_header(header.error);}
        MetaField binding=bytes(cursor);if(binding.error!=0){return bad_header(binding.error);}
        value.prefix=prefix.value;value.header=header.value;value.binding=binding.value;
    }else{
        MetaWord stack=word(cursor);if(stack.error!=0){return bad_header(stack.error);}
        value.stack=stack.value;
    }
    return value;
}
struct MetaRequirement {ReadBytes name;u64 kind;u32 error;};
MetaRequirement requirement(inout MetaCursor cursor) on cpu {
    MetaField name=bytes(cursor);if(name.error!=0){return MetaRequirement(empty(),0u64,name.error);}
    MetaWord kind=word(cursor);if(kind.error!=0){return MetaRequirement(empty(),0u64,kind.error);}
    if(kind.value>2u64){return MetaRequirement(empty(),0u64,5);}
    return MetaRequirement(name.value,kind.value,0);
}
extern "C" MetaBinding binding(inout MetaCursor cursor) on cpu {
    MetaField name=bytes(cursor);if(name.error!=0){return MetaBinding(empty(),empty(),name.error);}
    MetaField value=bytes(cursor);return MetaBinding(name.value,value.value,value.error);
}
ReadBytes since(MetaCursor cursor,u64 start) on cpu {
    return ReadBytes(at(cursor.input.bytes,start),cursor.position-start);
}
bool receives(MetaNameSink sink,MetaNameGroup group) on cpu {
    return (sink.groups & u32(group)) != 0;
}

u32 read_requirements(inout MetaCursor cursor,u64 count,MetaNameSink sink) on cpu requires nonzero(sink.emit) {
    MetaNameGroup group = receives(sink,MetaNameGroup::Requirement)
        ? MetaNameGroup::Requirement : MetaNameGroup::RequirementText;
    bool publish = receives(sink,group);
    u64 left = count;
    while (left != 0u64) {
        MetaRequirement item = requirement(cursor);
        if (item.error != 0) { return item.error; }
        if (publish) { sink.emit(sink.context,group,item.name,item.kind); }
        left -= 1u64;
    }
    return 0;
}

bool equal_metadata_bytes(ReadBytes left, ReadBytes right) on cpu {
    if (left.length != right.length) { return false; }
    u64 i = 0u64;
    while (i < left.length) {
        if (unsafe_position<u8>(at(left.bytes,i)) != unsafe_position<u8>(at(right.bytes,i))) { return false; }
        i += 1u64;
    }
    return true;
}

u32 read_names(inout MetaCursor cursor,MetaNameGroup group,MetaNameSink sink) on cpu requires nonzero(sink.emit) {
    MetaWord count = word(cursor);
    if (count.error != 0) { return count.error; }
    bool publish = receives(sink,group);
    u64 left = count.value;
    while (left != 0u64) {
        MetaField name = bytes(cursor);
        if (name.error != 0) { return name.error; }
        if (publish) {
            let former_runtime = "BlinkRuntime";
            let runtime = "BRuntime";
            let legacy = ReadBytes(address_of(former_runtime[0]), 12u64);
            let published_name = group == MetaNameGroup::Library && equal_metadata_bytes(name.value, legacy)
                ? ReadBytes(address_of(runtime[0]), 8u64) : name.value;
            sink.emit(sink.context,group,published_name,0u64);
        }
        left -= 1u64;
    }
    return 0;
}

extern "C" MetaPrefix prefix(inout MetaCursor cursor,u64 format,MetaNameSink sink) on cpu requires nonzero(sink.emit) {
    MetaPrefix value = MetaPrefix(header(cursor,format),empty(),empty(),empty(),empty(),0u64);
    if (value.header.error != 0) { return value; }
    u64 start = cursor.position;
    if (value.header.kind == 2u64) {
        if (receives(sink,MetaNameGroup::RequirementText) && !receives(sink,MetaNameGroup::Requirement)) {
            // Native linking validates the source declaration without retaining it.
            sink.emit(sink.context,MetaNameGroup::RequirementText,value.header.interface,0u64);
            value.header.interface.length=0u64;
        }
        value.header.error = read_requirements(cursor,value.header.requirements,sink);
        if (value.header.error != 0) { return value; }
        if (!receives(sink,MetaNameGroup::Requirement)) { value.requirements = since(cursor,start); }
        MetaWord stack = word(cursor);
        if (stack.error != 0) { value.header.error = stack.error; return value; }
        value.header.stack = stack.value;
    }
    start = cursor.position;
    value.header.error = read_names(cursor,MetaNameGroup::Library,sink);
    if (value.header.error != 0) { return value; }
    if (!receives(sink,MetaNameGroup::Library)) { value.libraries = since(cursor,start); }
    start = cursor.position;
    value.header.error = read_names(cursor,MetaNameGroup::Export,sink);
    if (value.header.error != 0) { return value; }
    if (!receives(sink,MetaNameGroup::Export)) { value.exports = since(cursor,start); }
    MetaField resource = bytes(cursor);
    if (resource.error != 0) { value.header.error = resource.error; return value; }
    value.resource = resource.value;
    MetaWord count = word(cursor);
    value.header.error = count.error;
    value.binding_count = count.value;
    return value;
}

extern "C" u32 project_names(MetaPrefix prefix,MetaNameSink sink) on cpu requires nonzero(sink.emit) {
    if ((receives(sink,MetaNameGroup::Requirement) || receives(sink,MetaNameGroup::RequirementText))
        && prefix.header.requirements != 0u64) {
        MetaCursor cursor = MetaCursor(prefix.requirements,0u64);
        u32 error = read_requirements(cursor,prefix.header.requirements,sink);
        if (error != 0) { return error; }
    }
    if (receives(sink,MetaNameGroup::Library)) {
        MetaCursor cursor = MetaCursor(prefix.libraries,0u64);
        u32 error = read_names(cursor,MetaNameGroup::Library,sink);
        if (error != 0) { return error; }
    }
    if (receives(sink,MetaNameGroup::Export)) {
        MetaCursor cursor = MetaCursor(prefix.exports,0u64);
        return read_names(cursor,MetaNameGroup::Export,sink);
    }
    return 0;
}

MetaFrame bad_frame(u32 error) on cpu {return MetaFrame(empty(),0u64,0u64,0u64,0u64,0u64,error);}
extern "C" MetaFrame frame(inout MetaCursor cursor) on cpu {
    MetaField name=bytes(cursor);if(name.error!=0){return bad_frame(name.error);}
    MetaWord has_coff=word(cursor);if(has_coff.error!=0){return bad_frame(has_coff.error);}
    if(has_coff.value>1u64){return bad_frame(6);}
    u64 section=0u64;u64 start=0u64;
    if(has_coff.value==1u64){
        MetaWord first=word(cursor);if(first.error!=0){return bad_frame(first.error);}
        MetaWord second=word(cursor);if(second.error!=0){return bad_frame(second.error);}
        section=first.value;start=second.value;
    }
    MetaWord local=word(cursor);if(local.error!=0){return bad_frame(local.error);}
    MetaWord calls=word(cursor);if(calls.error!=0){return bad_frame(calls.error);}
    return MetaFrame(name.value,has_coff.value,section,start,local.value,calls.value,0);
}
extern "C" MetaCall call(inout MetaCursor cursor) on cpu {
    MetaWord kind=word(cursor);if(kind.error!=0){return MetaCall(0u64,0u64,empty(),kind.error);}
    if(kind.value>3u64){return MetaCall(0u64,0u64,empty(),7);}
    u64 offset=0u64;ReadBytes reason=empty();
    if(kind.value<2u64){
        MetaWord value=word(cursor);if(value.error!=0){return MetaCall(0u64,0u64,empty(),value.error);}
        offset=value.value;
    }else if(kind.value==3u64){
        MetaField value=bytes(cursor);if(value.error!=0){return MetaCall(0u64,0u64,empty(),value.error);}
        reason=value.value;
    }
    return MetaCall(kind.value,offset,reason,0);
}

extern "C" u32 restore_kind(MetaHeader header, MetaReceiver sink) on cpu
    requires nonzero(sink.kind) requires nonzero(sink.valid_text) {
    if (sink.valid_text(sink.context, header.name) == 0) { return 0; }
    if (header.kind == 2u64) {
        if (header.interface.length != 0u64 && sink.valid_text(sink.context, header.interface) == 0) { return 0; }
    } else if (header.kind == 1u64) {
        if (sink.valid_text(sink.context, header.prefix) == 0) { return 0; }
        if (sink.valid_text(sink.context, header.header) == 0) { return 0; }
        if (sink.valid_text(sink.context, header.binding) == 0) { return 0; }
    }
    return sink.kind(sink.context, header);
}

extern "C" MetaRecovery restore_bindings(inout MetaCursor cursor, u64 count, u32 same_producer,
    address context, cfn<u32,address,MetaBinding,u32> consume) on cpu requires nonzero(consume) {
    u64 left = count;
    while (left != 0u64) {
        let item = binding(cursor);
        if (item.error != 0) { return MetaRecovery(item.error, 0); }
        if (consume(context, item, same_producer) == 0) { return MetaRecovery(0, 0); }
        left -= 1u64;
    }
    return MetaRecovery(0, 1);
}

MetaRecovery restore_resource(ReadBytes input, u32 archive, MetaReceiver sink) on cpu
    requires nonzero(sink.valid_text) requires nonzero(sink.resource) requires nonzero(sink.code) {
    MetaCursor cursor = MetaCursor(input, 0u64);
    let head = resource_head(cursor);
    if (head.error != 0) { return MetaRecovery(head.error, 0); }
    if (head.present == 0u64) { return MetaRecovery(0, 1); }
    if (sink.valid_text(sink.context, head.prefix) == 0) { return MetaRecovery(0, 0); }
    let body = resource_body(cursor);
    if (body.error != 0) { return MetaRecovery(body.error, 0); }
    if (archive != 0) { sink.resource(sink.context, head.prefix, body); }
    u64 left = body.code_count;
    while (left != 0u64) {
        let name = resource_text(cursor);
        if (name.error != 0) { return MetaRecovery(name.error, 0); }
        if (sink.valid_text(sink.context, name.value) == 0) { return MetaRecovery(0, 0); }
        if (archive != 0) { sink.code(sink.context, name.value); }
        left -= 1u64;
    }
    return MetaRecovery(0, 1);
}

address append_stack_row(inout MetaRows rows,u64 stride) on cpu requires nonzero(stride) {
    if(rows.count==rows.capacity){
        u64 capacity=rows.capacity==0u64 ? 8u64 : 2u64*rows.capacity;
        address values=realloc(rows.values,capacity*stride);
        if(values==address()){return address();}
        rows.values=values;
        rows.capacity=capacity;
    }
    address at=unsafe_address(address_bits(rows.values)+rows.count*stride);
    rows.count+=1u64;
    return at;
}

extern "C" MetaRecovery restore_metadata(inout MetaCursor cursor, MetaPrefix fields, u32 archive,
    u32 same_producer, MetaReceiver sink, inout MetaStack stack) on cpu
    requires nonzero(sink.kind) requires nonzero(sink.valid_text) requires nonzero(sink.binding)
    requires nonzero(sink.resource) requires nonzero(sink.code) {
    if (restore_kind(fields.header, sink) == 0) { return MetaRecovery(0, 0); }
    let resource = restore_resource(fields.resource, archive, sink);
    if (resource.complete == 0) { return resource; }
    let bindings = restore_bindings(cursor, fields.binding_count, same_producer, sink.context, sink.binding);
    if (bindings.complete == 0) { return bindings; }
    let count = word(cursor);
    if (count.error != 0) { return MetaRecovery(count.error, 0); }
    u64 frames = count.value;
    while (frames != 0u64) {
        let entry = frame(cursor);
        if (entry.error != 0) { return MetaRecovery(entry.error, 0); }
        if (sink.valid_text(sink.context, entry.name) == 0) { return MetaRecovery(0, 0); }
        u64 calls = entry.calls;
        while (calls != 0u64) {
            let site = call(cursor);
            if (site.error != 0) { return MetaRecovery(site.error, 0); }
            if (site.kind == 3u64 && sink.valid_text(sink.context, site.reason) == 0) {
                return MetaRecovery(0, 0);
            }
            address record=append_stack_row(stack.calls,size_of<MetaCall>());
            if(record==address()){return MetaRecovery(11,0);}
            unsafe_position<MetaCall>(record)=site;
            calls -= 1u64;
        }
        address record=append_stack_row(stack.frames,size_of<MetaFrame>());
        if(record==address()){return MetaRecovery(11,0);}
        unsafe_position<MetaFrame>(record)=entry;
        frames -= 1u64;
    }
    return MetaRecovery(0, 1);
}

extern "C" BuildImage read_build_image(ReadBytes input) on cpu {
    MetaCursor cursor=MetaCursor(input,0u64);
    MetaWord signature=number(cursor,8u64,1);
    bool cpu_object = signature.value == CPU_ENTRY_OBJECT_MAGIC;
    if (signature.error != 0 || (!cpu_object && signature.value != BUILD_IMAGE_MAGIC)) {
        return BuildImage(empty(),empty(),empty(),1);
    }
    let identity = resource_range(cursor,false);
    if (identity.error != 0) { return BuildImage(empty(),empty(),empty(),2); }
    let image = resource_range(cursor,false);
    if (image.error != 0) { return BuildImage(empty(),empty(),empty(),2); }
    ReadBytes contracts = empty();
    if (cpu_object) {
        let field = resource_range(cursor,false);
        if (field.error != 0) { return BuildImage(empty(),empty(),empty(),2); }
        contracts = field.value;
    }
    u32 status = cursor.position == input.length ? 0 : 3;
    return BuildImage(identity.value,image.value,contracts,status);
}

extern "C" ArtifactInput read_artifact_input(ReadBytes input) on cpu {
    let image = read_build_image(input);
    if (image.status == 0) { return ArtifactInput(ReadBuild(image.identity,1u64,0),0); }
    if (image.status != 1) { return ArtifactInput(ReadBuild(empty(),0u64,0),image.status); }
    let table = headers(input);
    if (table.error != 0) { return ArtifactInput(ReadBuild(empty(),0u64,table.error),1); }
    return ArtifactInput(build_inputs(input,table.bytes),1);
}

const u32 MANIFEST_ABSENT = 1;
const u32 MANIFEST_UTF8 = 11;
const u32 MANIFEST_SELECTION = 12;
const u32 MANIFEST_DECLARATION = 13;
const u32 MANIFEST_TRAILING = 14;

// The first format error ends the cursor and prevents another record from reaching the receiver.
struct ManifestScan { MetaCursor cursor; u32 status; address expected; bool same_source; u32 version; };

void manifest_json<const N:u32>(ManifestWriter out, array<u8,N> text) on cpu
    requires nonzero(out.append) {
    out.append(out.output,ReadBytes(address_of(text[0]),u64(N)));
}

u8 json_hex_digit(u8 digit) on cpu {
    return digit < u8(10) ? u8(48) + digit : u8(87) + digit;
}

void manifest_json_hex(ManifestWriter out, ReadBytes bytes) on cpu
    requires nonzero(out.append) {
    manifest_json(out,"\"");
    u64 index=0u64;
    while(index<bytes.length){
        u8 byte=unsafe_position<u8>(at(bytes.bytes,index));
        manifest_json(out,array<u8,2>(json_hex_digit(byte>>4),json_hex_digit(byte&u8(15))));
        index+=1u64;
    }
    manifest_json(out,"\"");
}

void manifest_json_text(ManifestWriter out, ReadBytes text) on cpu
    requires nonzero(out.append) {
    manifest_json(out,"\"");
    u64 start=0u64;
    u64 index=0u64;
    while(index<text.length){
        u8 byte=unsafe_position<u8>(at(text.bytes,index));
        if(byte<u8(32)||byte==u8(34)||byte==u8(92)){
            if(start<index){out.append(out.output,ReadBytes(at(text.bytes,start),index-start));}
            if(byte==u8(34)){manifest_json(out,"\\\"");}
            else if(byte==u8(92)){manifest_json(out,"\\\\");}
            else if(byte==u8(10)){manifest_json(out,"\\n");}
            else if(byte==u8(13)){manifest_json(out,"\\r");}
            else if(byte==u8(9)){manifest_json(out,"\\t");}
            else{
                manifest_json(out,array<u8,6>(u8(92),u8(117),u8(48),u8(48),
                    json_hex_digit(byte>>4),json_hex_digit(byte&u8(15))));
            }
            start=index+1u64;
        }
        index+=1u64;
    }
    if(start<index){out.append(out.output,ReadBytes(at(text.bytes,start),index-start));}
    manifest_json(out,"\"");
}

void manifest_json_number(ManifestWriter out, u32 value) on cpu
    requires nonzero(out.append) {
    u32 remaining=value;
    u32 place=1000000000;
    while(place>1 && remaining<place){place/=10;}
    while(place!=0){
        u32 digit=remaining/place;
        remaining-=digit*place;
        place/=10;
        manifest_json(out,array<u8,1>(u8(48+digit)));
    }
}

void manifest_json_path(ManifestReceiver out, ReadBytes path) on cpu
    requires nonzero(out.json.append) requires nonzero(out.valid_text) {
    manifest_json(out.json,"{\"text\":");
    if(out.valid_text(out.context,path,0)!=0){manifest_json_text(out.json,path);}
    else{manifest_json(out.json,"null");}
    manifest_json(out.json,",\"encoded_bytes\":");
    manifest_json_hex(out.json,path);
    manifest_json(out.json,"}");
}

void manifest_json_identity(ManifestReceiver out, ManifestIdentity identity) on cpu
    requires nonzero(out.json.append) requires nonzero(out.valid_text) {
    manifest_json(out.json,"{\"kind\":\"build_inputs\",\"artifact_sha256\":");
    manifest_json_hex(out.json,out.artifact_digest);
    manifest_json(out.json,",\"path_encoding\":\"rust_os_str_encoded_bytes\",\"input\":");
    manifest_json_path(out,identity.path);
    manifest_json(out.json,",\"root\":");
    manifest_json_path(out,identity.root);
    manifest_json(out.json,",\"working_directory\":");
    manifest_json_path(out,identity.working_directory);
    manifest_json(out.json,",\"module\":");
    manifest_json_text(out.json,identity.module_name);
    manifest_json(out.json,",\"compiler\":");
    manifest_json_text(out.json,identity.compiler);
    manifest_json(out.json,",\"max_parameter_bytes\":");
    manifest_json_number(out.json,identity.max_parameter_bytes);
    manifest_json(out.json,",\"selection\":{");
}

void manifest_json_selection(ManifestWriter out,u32 tag,ReadBytes entry,ReadBytes other) on cpu
    requires nonzero(out.append) {
    if(tag==0){manifest_json(out,"\"kind\":\"application\",\"entry\":");}
    else if(tag==2){manifest_json(out,"\"kind\":\"algorithm_library\",\"entry\":");}
    else{manifest_json(out,"\"kind\":\"entry_image\",\"entry\":");}
    manifest_json_text(out,entry);
    if(tag!=0){
        if(tag==2){manifest_json(out,",\"prefix\":");}
        else{manifest_json(out,",\"target\":");}
        manifest_json_text(out,other);
    }
}

void manifest_json_declaration(ManifestWriter out,u32 tag,ReadBytes name,ReadBytes module_name) on cpu
    requires nonzero(out.append) {
    manifest_json(out,"{\"kind\":");
    if(tag==0){manifest_json(out,"\"constant\"");}
    else if(tag==1){manifest_json(out,"\"record\"");}
    else if(tag==2){manifest_json(out,"\"type_set\"");}
    else if(tag==3){manifest_json(out,"\"external\"");}
    else if(tag==4){manifest_json(out,"\"value_name\"");}
    else if(tag==5){manifest_json(out,"\"record_name\"");}
    else if(tag==6){manifest_json(out,"\"type_set_name\"");}
    else if(tag==7){manifest_json(out,"\"implementation\"");}
    else{manifest_json(out,"\"compiled_contract\"");}
    manifest_json(out,",\"name\":");
    manifest_json_text(out,name);
    if(tag>=4 && tag<=6){
        manifest_json(out,",\"module\":");
        manifest_json_text(out,module_name);
        manifest_json(out,",\"imports\":[");
    }else if(tag==8){
        manifest_json(out,",\"provider\":");
        manifest_json_text(out,module_name);
    }
}

bool comparing_manifest(ManifestScan scan) on cpu {
    return scan.same_source && address_bits(scan.expected) != 0u64;
}

bool equal_manifest_identity(ManifestIdentity left, ManifestIdentity right) on cpu {
    return left.max_parameter_bytes == right.max_parameter_bytes
        && equal_metadata_bytes(left.path,right.path) && equal_metadata_bytes(left.root,right.root)
        && equal_metadata_bytes(left.module_name,right.module_name) && equal_metadata_bytes(left.compiler,right.compiler);
}


u64 manifest_number(inout ManifestScan scan, u64 width) on cpu {
    if (scan.status != 0) { return 0u64; }
    MetaWord field = number(scan.cursor,width,8);
    scan.status = field.error;
    return field.value;
}

ReadBytes manifest_bytes(inout ManifestScan scan, bool text) on cpu {
    if (scan.status != 0) { return empty(); }
    MetaField field = resource_range(scan.cursor,text);
    scan.status = field.error;
    return field.value;
}

ReadBytes manifest_text(inout ManifestScan scan, ManifestReceiver receiver) on cpu
    requires nonzero(receiver.valid_text) {
    ReadBytes field = manifest_bytes(scan,true);
    if (scan.status == 0 && receiver.valid_text(receiver.context,field,1) == 0) {
        scan.status = MANIFEST_UTF8;
    }
    return field;
}

address manifest_digest(inout ManifestScan scan) on cpu {
    if (scan.status != 0) { return unsafe_address(0u64); }
    MetaField field = take_range(scan.cursor,32u64,false);
    scan.status = field.error;
    return field.value.bytes;
}

address manifest_native_digest(inout ManifestScan scan) on cpu {
    u64 present = manifest_number(scan,1u64);
    if (present == 0u64) { return unsafe_address(0u64); }
    if (present == 1u64) { return manifest_digest(scan); }
    scan.status = 10;
    return unsafe_address(0u64);
}

void manifest_names(inout ManifestScan scan, ManifestReceiver receiver, bool instances) on cpu
    requires nonzero(receiver.valid_text) requires nonzero(receiver.name)
    requires nonzero(receiver.current_name) requires nonzero(receiver.json.append) {
    u64 count = manifest_number(scan,8u64);
    if (instances && comparing_manifest(scan)) {
        scan.same_source = count == unsafe_position<ManifestExpected>(scan.expected).selection.instance_count;
    }
    u64 index = 0u64;
    while (index < count && scan.status == 0) {
        ReadBytes name = manifest_text(scan,receiver);
        if (scan.status == 0 && scan.same_source) {
            if (instances && comparing_manifest(scan)) {
                address names = unsafe_position<ManifestExpected>(scan.expected).selection.instances;
                scan.same_source = equal_metadata_bytes(name,receiver.current_name(names,index));
            } else if (receiver.json.output != address()) {
                if(index!=0u64){manifest_json(receiver.json,",");}
                manifest_json_text(receiver.json,name);
            } else if (scan.expected == address()) {
                receiver.name(receiver.context,name);
            }
        }
        index += 1u64;
    }
}

void manifest_selection(inout ManifestScan scan, ManifestReceiver receiver) on cpu
    requires nonzero(receiver.valid_text) requires nonzero(receiver.name)
    requires nonzero(receiver.selection) requires nonzero(receiver.current_name)
    requires nonzero(receiver.json.append) {
    u32 tag = u32(manifest_number(scan,4u64));
    if (tag > 3) { scan.status = MANIFEST_SELECTION; return; }
    if (comparing_manifest(scan)) {
        scan.same_source = tag == unsafe_position<ManifestExpected>(scan.expected).selection.tag;
    }
    ReadBytes entry = empty();
    ReadBytes target = empty();
    if (tag == 1) {
        if(receiver.json.output!=address()){manifest_json(receiver.json,"\"kind\":\"module\",\"instances\":[");}
        manifest_names(scan,receiver,true);
    } else {
        entry = manifest_text(scan,receiver);
        if (tag != 0) { target = manifest_text(scan,receiver); }
    }
    if (scan.status == 0) {
        if (comparing_manifest(scan)) {
            ManifestChoice choice = unsafe_position<ManifestExpected>(scan.expected).selection;
            if (tag != 1) {
                scan.same_source = equal_metadata_bytes(entry,choice.first)
                    && (tag == 0 || equal_metadata_bytes(target,choice.second));
            }
        } else if (receiver.json.output != address()) {
            if(tag==1){manifest_json(receiver.json,"]");}
            else{manifest_json_selection(receiver.json,tag,entry,target);}
        } else if (address_bits(scan.expected) == 0u64) {
            receiver.selection(receiver.context,ManifestVariant(entry,target,tag));
        }
    }
}

void manifest_declaration(inout ManifestScan scan, ManifestReceiver receiver,u64 index) on cpu
    requires nonzero(receiver.valid_text) requires nonzero(receiver.name)
    requires nonzero(receiver.declaration) requires nonzero(receiver.current_name)
    requires nonzero(receiver.json.append) {
    u32 tag = u32(manifest_number(scan,4u64));
    if (tag > 8 || (tag == 8 && scan.version < 13)) { scan.status = MANIFEST_DECLARATION; return; }
    ReadBytes name = manifest_text(scan,receiver);
    ReadBytes module_name = empty();
    bool has_imports=tag>=4 && tag<=6;
    if(has_imports || tag==8){module_name=manifest_text(scan,receiver);}
    if(scan.status==0 && receiver.json.output!=address()){
        if(index!=0u64){manifest_json(receiver.json,",");}
        manifest_json_declaration(receiver.json,tag,name,module_name);
    }
    if(has_imports){manifest_names(scan,receiver,false);}
    if(scan.status==0 && scan.same_source){
        if(receiver.json.output!=address()){
            if(has_imports){manifest_json(receiver.json,"]");}
            manifest_json(receiver.json,"}");
        } else if (scan.expected == address()) {
            receiver.declaration(receiver.context,ManifestVariant(name,module_name,tag));
        }
    }
}

void manifest_source(inout ManifestScan scan, ManifestReceiver receiver, u64 index) on cpu
    requires nonzero(receiver.valid_text) requires nonzero(receiver.source) requires nonzero(receiver.current_source)
    requires nonzero(receiver.json.append) {
    ReadBytes module_name = manifest_text(scan,receiver);
    ReadBytes path = manifest_bytes(scan,false);
    ReadBytes scope = manifest_text(scan,receiver);
    address fingerprint = manifest_digest(scan);
    if (scan.status == 0) {
        if (comparing_manifest(scan)) {
            ManifestReadSource current = receiver.current_source(unsafe_position<ManifestExpected>(scan.expected).context,index);
            scan.same_source = equal_metadata_bytes(module_name,current.module_name)
                && equal_metadata_bytes(path,current.path) && equal_metadata_bytes(scope,current.scope)
                && equal_metadata_bytes(ReadBytes(fingerprint,32u64),ReadBytes(current.fingerprint,32u64));
        } else if(receiver.json.output!=address()){
            if(index!=0u64){manifest_json(receiver.json,",");}
            manifest_json(receiver.json,"{\"module\":");
            manifest_json_text(receiver.json,module_name);
            manifest_json(receiver.json,",\"path\":");
            manifest_json_path(receiver,path);
            manifest_json(receiver.json,",\"scope\":");
            manifest_json_text(receiver.json,scope);
            manifest_json(receiver.json,",\"fingerprint\":");
            manifest_json_hex(receiver.json,ReadBytes(fingerprint,32u64));
            manifest_json(receiver.json,"}");
        } else if (address_bits(scan.expected) == 0u64) {
            receiver.source(receiver.context,ManifestReadSource(module_name,path,scope,fingerprint));
        }
    }
}

void manifest_requirement(inout ManifestScan scan, ManifestReceiver receiver, u64 index) on cpu
    requires nonzero(receiver.valid_text) requires nonzero(receiver.requirement) requires nonzero(receiver.current_requirement)
    requires nonzero(receiver.json.append) {
    ReadBytes name = manifest_text(scan,receiver);
    ReadBytes kind = manifest_text(scan,receiver);
    if (scan.status == 0) {
        if (comparing_manifest(scan)) {
            ManifestReadRequirement current = receiver.current_requirement(unsafe_position<ManifestExpected>(scan.expected).context,index);
            scan.same_source = equal_metadata_bytes(name,current.name) && equal_metadata_bytes(kind,current.kind);
        } else if(receiver.json.output!=address()){
            if(index!=0u64){manifest_json(receiver.json,",");}
            manifest_json(receiver.json,"{\"name\":");
            manifest_json_text(receiver.json,name);
            manifest_json(receiver.json,",\"requirement\":");
            manifest_json_text(receiver.json,kind);
            manifest_json(receiver.json,"}");
        } else if (address_bits(scan.expected) == 0u64) {
            receiver.requirement(receiver.context,ManifestReadRequirement(name,kind));
        }
    }
}

ManifestIdentity manifest_identity(inout ManifestScan scan, ManifestReceiver receiver) on cpu
    requires nonzero(receiver.valid_text) {
    ReadBytes path = manifest_bytes(scan,false);
    ReadBytes root = manifest_bytes(scan,false);
    ReadBytes working_directory = manifest_bytes(scan,false);
    ReadBytes module_name = manifest_text(scan,receiver);
    ReadBytes compiler = manifest_text(scan,receiver);
    u32 max_parameter_bytes = u32(manifest_number(scan,4u64));
    return ManifestIdentity(path,root,working_directory,module_name,compiler,max_parameter_bytes);
}

ManifestReadResult manifest_records(inout ManifestScan scan, ManifestReceiver receiver) on cpu
    requires nonzero(receiver.valid_text) requires nonzero(receiver.name)
    requires nonzero(receiver.selection) requires nonzero(receiver.source)
    requires nonzero(receiver.requirement) requires nonzero(receiver.declaration)
    requires nonzero(receiver.current_name) requires nonzero(receiver.current_source)
    requires nonzero(receiver.current_requirement) requires nonzero(receiver.json.append) {
    ManifestIdentity identity = manifest_identity(scan,receiver);
    if (comparing_manifest(scan)) {
        scan.same_source = equal_manifest_identity(identity,unsafe_position<ManifestExpected>(scan.expected).identity);
    } else if (scan.status==0 && receiver.json.output!=address()) {
        manifest_json_identity(receiver,identity);
    }
    manifest_selection(scan,receiver);
    if(scan.status==0 && receiver.json.output!=address()){manifest_json(receiver.json,"},\"sources\":[");}
    u64 sources = manifest_number(scan,8u64);
    if (comparing_manifest(scan)) {
        scan.same_source = sources == unsafe_position<ManifestExpected>(scan.expected).source_count;
    }
    u64 index = 0u64;
    while (index < sources && scan.status == 0) {
        manifest_source(scan,receiver,index);
        index += 1u64;
    }
    if(scan.status==0 && receiver.json.output!=address()){
        manifest_json(receiver.json,"],\"public_execution_requirements\":[");
    }
    u64 requirements = manifest_number(scan,8u64);
    if (comparing_manifest(scan)) {
        scan.same_source = requirements == unsafe_position<ManifestExpected>(scan.expected).requirement_count;
    }
    index = 0u64;
    while (index < requirements && scan.status == 0) {
        manifest_requirement(scan,receiver,index);
        index += 1u64;
    }
    address imports_digest = manifest_digest(scan);
    address native_digest = manifest_native_digest(scan);
    if(scan.status==0 && receiver.json.output!=address()){
        manifest_json(receiver.json,"],\"imports_fingerprint\":");
        manifest_json_hex(receiver.json,ReadBytes(imports_digest,32u64));
        manifest_json(receiver.json,",\"native_fingerprint\":");
        if(native_digest==address()){manifest_json(receiver.json,"null");}
        else{manifest_json_hex(receiver.json,ReadBytes(native_digest,32u64));}
        manifest_json(receiver.json,",\"declarations\":[");
    }
    u64 declarations = manifest_number(scan,8u64);
    let first_declaration = scan.cursor.position;
    index=0u64;
    while (index<declarations && scan.status == 0) {
        manifest_declaration(scan,receiver,index);
        index+=1u64;
    }
    if (scan.status == 0 && scan.cursor.position != scan.cursor.input.length) {
        scan.status = MANIFEST_TRAILING;
    }
    if(scan.status==0 && receiver.json.output!=address()){manifest_json(receiver.json,"]}");}
    let bytes = ReadBytes(at(scan.cursor.input.bytes, first_declaration), scan.cursor.position - first_declaration);
    return ManifestReadResult(identity, imports_digest, native_digest, ManifestReferences(bytes, declarations),
        u32(scan.same_source), scan.status);
}

extern "C" CachedManifestKey next_cached_manifest_key(inout MetaCursor cursor) on cpu {
    let start = cursor.position;
    let tag = u32(number(cursor, 4u64, 8).value);
    let name = resource_range(cursor, true).value;
    ReadBytes module_name = empty();
    ReadBytes imports = empty();
    u64 count = 0u64;
    bool scoped = tag >= 4 && tag <= 6;
    if (scoped || tag == 8) { module_name = resource_range(cursor, true).value; }
    if (scoped) {
        count = number(cursor, 8u64, 8).value;
        let first = cursor.position;
        u64 index = 0u64;
        while (index < count) {
            resource_range(cursor, true);
            index += 1u64;
        }
        imports = ReadBytes(at(cursor.input.bytes, first), cursor.position - first);
    }
    let encoding = ReadBytes(at(cursor.input.bytes, start), cursor.position - start);
    return CachedManifestKey(encoding, name, module_name, imports, count, tag);
}

extern "C" ManifestReadResult read_manifest(ReadBytes input, ManifestReceiver receiver, address expected) on cpu
    requires nonzero(receiver.valid_text) requires nonzero(receiver.name)
    requires nonzero(receiver.selection) requires nonzero(receiver.source)
    requires nonzero(receiver.requirement) requires nonzero(receiver.declaration)
    requires nonzero(receiver.current_name) requires nonzero(receiver.current_source)
    requires nonzero(receiver.current_requirement) requires nonzero(receiver.json.append) {
    MetaCursor cursor = MetaCursor(input,0u64);
    MetaWord signature = number(cursor,8u64,8);
    bool known = signature.value == BUILD_MANIFEST_MAGIC ||
        (expected == address() && signature.value == PREVIOUS_MANIFEST_MAGIC);
    if (signature.error != 0 || !known) {
        ManifestIdentity identity = ManifestIdentity(empty(),empty(),empty(),empty(),empty(),0);
        address absent = unsafe_address(0u64);
        return ManifestReadResult(identity,absent,absent,ManifestReferences(empty(),0u64),0,MANIFEST_ABSENT);
    }
    ReadBytes payload = ReadBytes(at(input.bytes,cursor.position),input.length-cursor.position);
    ManifestScan scan = ManifestScan(MetaCursor(payload,0u64),0,expected,true,u32(signature.value>>32u64));
    ManifestReadResult result = manifest_records(scan,receiver);
    if (expected != address() && result.status == 0 && result.same_source == 0) {
        result.status = MANIFEST_ABSENT;
    }
    return result;
}
