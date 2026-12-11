module bootstrap.metadata_read;

extern "C" address realloc(address memory,u64 bytes) on cpu from "ucrtbase.dll";
import blink.windows.coff;
import blink.windows.memory;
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

u32 read_names(inout MetaCursor cursor,MetaNameGroup group,MetaNameSink sink) on cpu requires nonzero(sink.emit) {
    MetaWord count = word(cursor);
    if (count.error != 0) { return count.error; }
    bool publish = receives(sink,group);
    u64 left = count.value;
    while (left != 0u64) {
        MetaField name = bytes(cursor);
        if (name.error != 0) { return name.error; }
        if (publish) { sink.emit(sink.context,group,name.value,0u64); }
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
const u32 MANIFEST_ALLOC = 15;

struct ManifestScan { MetaCursor cursor; ReadBytes invalid_text; u32 status; address expected; bool same_source; };
struct ManifestCounts { u64 sources; u64 requirements; u64 declarations; u64 names; };

bool comparing_manifest(ManifestScan scan) on cpu {
    return scan.same_source && address_bits(scan.expected) != 0u64;
}

bool equal_manifest_bytes(ReadBytes left, ReadBytes right) on cpu {
    if (left.length != right.length) { return false; }
    u64 i = 0u64;
    while (i < left.length) {
        if (unsafe_position<u8>(at(left.bytes, i)) != unsafe_position<u8>(at(right.bytes, i))) { return false; }
        i += 1u64;
    }
    return true;
}

bool equal_manifest_identity(ManifestIdentity left, ManifestIdentity right) on cpu {
    return left.max_parameter_bytes == right.max_parameter_bytes
        && equal_manifest_bytes(left.path, right.path) && equal_manifest_bytes(left.root, right.root)
        && equal_manifest_bytes(left.module_name, right.module_name) && equal_manifest_bytes(left.compiler, right.compiler);
}

u64 manifest_number(inout ManifestScan scan, u64 width) on cpu {
    if (scan.status != 0) { return 0u64; }
    MetaWord field = number(scan.cursor, width, 8);
    scan.status = field.error;
    return field.value;
}

ReadBytes manifest_bytes(inout ManifestScan scan, bool text) on cpu {
    if (scan.status != 0) { return empty(); }
    MetaField field = resource_range(scan.cursor, text);
    scan.status = field.error;
    return field.value;
}

ReadBytes manifest_text(inout ManifestScan scan) on cpu {
    ReadBytes field = manifest_bytes(scan, true);
    if (scan.status == 0 && !metadata_valid_utf8(field.bytes, field.length)) {
        scan.status = MANIFEST_UTF8;
        scan.invalid_text = field;
    }
    return field;
}

address manifest_digest(inout ManifestScan scan) on cpu {
    if (scan.status != 0) { return unsafe_address(0u64); }
    MetaField field = take_range(scan.cursor, 32u64, false);
    scan.status = field.error;
    return field.value.bytes;
}

address manifest_native_digest(inout ManifestScan scan) on cpu {
    u64 present = manifest_number(scan, 1u64);
    if (present == 0u64) { return unsafe_address(0u64); }
    if (present == 1u64) { return manifest_digest(scan); }
    scan.status = 10;
    return unsafe_address(0u64);
}

void free_if_present(handle heap, address ptr) on cpu {
    if (ptr != address()) { HeapFree(heap, 0, ptr); }
}

extern "C" void release_manifest_decoded(address decoded) on cpu {
    if (decoded == address()) { return; }
    handle heap = GetProcessHeap();
    free_if_present(heap, unsafe_position<ManifestDecoded>(decoded).sources);
    free_if_present(heap, unsafe_position<ManifestDecoded>(decoded).requirements);
    free_if_present(heap, unsafe_position<ManifestDecoded>(decoded).declarations);
    free_if_present(heap, unsafe_position<ManifestDecoded>(decoded).names);
    HeapFree(heap, 0, decoded);
}

u64 scan_manifest_names(inout ManifestScan scan, bool instances) on cpu {
    u64 count = manifest_number(scan, 8u64);
    if (instances && comparing_manifest(scan)) {
        scan.same_source = count == unsafe_position<ManifestExpected>(scan.expected).selection.instance_count;
    }
    u64 index = 0u64;
    while (index < count && scan.status == 0) {
        ReadBytes name = manifest_text(scan);
        if (scan.status == 0 && instances && comparing_manifest(scan)) {
            address names = unsafe_position<ManifestExpected>(scan.expected).selection.instances;
            ReadBytes current = unsafe_position<ReadBytes>(at(names, index * size_of<ReadBytes>()));
            scan.same_source = equal_manifest_bytes(name, current);
        }
        index += 1u64;
    }
    return count;
}

u64 scan_manifest_selection(inout ManifestScan scan) on cpu {
    u32 tag = u32(manifest_number(scan, 4u64));
    if (tag > 3) { scan.status = MANIFEST_SELECTION; return 0u64; }
    if (comparing_manifest(scan)) {
        scan.same_source = tag == unsafe_position<ManifestExpected>(scan.expected).selection.tag;
    }
    if (tag == 1) { return scan_manifest_names(scan, true); }
    ReadBytes entry = manifest_text(scan);
    ReadBytes target = tag != 0 ? manifest_text(scan) : empty();
    if (scan.status == 0 && comparing_manifest(scan)) {
        ManifestChoice choice = unsafe_position<ManifestExpected>(scan.expected).selection;
        scan.same_source = equal_manifest_bytes(entry, choice.first)
            && (tag == 0 || equal_manifest_bytes(target, choice.second));
    }
    return 0u64;
}

void scan_manifest_source(inout ManifestScan scan, u64 index) on cpu {
    ReadBytes module_name = manifest_text(scan);
    ReadBytes path = manifest_bytes(scan, false);
    ReadBytes scope = manifest_text(scan);
    address fingerprint = manifest_digest(scan);
    if (scan.status == 0 && comparing_manifest(scan)) {
        address expected_sources = unsafe_position<ManifestExpected>(scan.expected).sources;
        ManifestReadSource current = unsafe_position<ManifestReadSource>(
            at(expected_sources, index * size_of<ManifestReadSource>()));
        scan.same_source = equal_manifest_bytes(module_name, current.module_name)
            && equal_manifest_bytes(path, current.path) && equal_manifest_bytes(scope, current.scope)
            && equal_manifest_bytes(ReadBytes(fingerprint, 32u64), ReadBytes(current.fingerprint, 32u64));
    }
}

void scan_manifest_requirement(inout ManifestScan scan, u64 index) on cpu {
    ReadBytes name = manifest_text(scan);
    ReadBytes kind = manifest_text(scan);
    if (scan.status == 0 && comparing_manifest(scan)) {
        address expected_reqs = unsafe_position<ManifestExpected>(scan.expected).requirements;
        ManifestReadRequirement current = unsafe_position<ManifestReadRequirement>(
            at(expected_reqs, index * size_of<ManifestReadRequirement>()));
        scan.same_source = equal_manifest_bytes(name, current.name) && equal_manifest_bytes(kind, current.kind);
    }
}

u64 scan_manifest_declaration(inout ManifestScan scan) on cpu {
    u32 tag = u32(manifest_number(scan, 4u64));
    if (tag > 8) { scan.status = MANIFEST_DECLARATION; return 0u64; }
    manifest_text(scan);
    bool has_imports = tag >= 4 && tag <= 6;
    if (has_imports || tag == 8) { manifest_text(scan); }
    if (has_imports) { return scan_manifest_names(scan, false); }
    return 0u64;
}

ManifestIdentity manifest_identity(inout ManifestScan scan) on cpu {
    ReadBytes path = manifest_bytes(scan, false);
    ReadBytes root = manifest_bytes(scan, false);
    ReadBytes working_directory = manifest_bytes(scan, false);
    ReadBytes module_name = manifest_text(scan);
    ReadBytes compiler = manifest_text(scan);
    u32 max_parameter_bytes = u32(manifest_number(scan, 4u64));
    return ManifestIdentity(path, root, working_directory, module_name, compiler, max_parameter_bytes);
}

address alloc_exact_rows(handle heap, u64 count, u64 stride, inout u32 status) on cpu requires nonzero(stride) {
    if (status != 0 || count == 0u64) { return address(); }
    if (count > 18446744073709551615u64 / stride) { status = 9; return address(); }
    address rows = HeapAlloc(heap, 0, count * stride);
    if (rows == address()) { status = MANIFEST_ALLOC; return address(); }
    return rows;
}

u64 fill_names(inout MetaCursor cursor, address names_out, inout u64 name_cursor) on cpu {
    u64 count = number(cursor, 8u64, 8).value;
    u64 index = 0u64;
    while (index < count) {
        ReadBytes name = resource_range(cursor, true).value;
        unsafe_position<ReadBytes>(at(names_out, name_cursor * size_of<ReadBytes>())) = name;
        name_cursor += 1u64;
        index += 1u64;
    }
    return count;
}

void skip_manifest_identity(inout MetaCursor cursor) on cpu {
    resource_range(cursor, false);
    resource_range(cursor, false);
    resource_range(cursor, false);
    resource_range(cursor, true);
    resource_range(cursor, true);
    number(cursor, 4u64, 8);
}

ManifestSelection decode_manifest_selection(inout MetaCursor cursor, address name_rows, inout u64 name_cursor) on cpu {
    u32 sel_tag = u32(number(cursor, 4u64, 8).value);
    ReadBytes sel_first = empty();
    ReadBytes sel_second = empty();
    u64 sel_instances = 0u64;
    if (sel_tag == 1) {
        sel_instances = fill_names(cursor, name_rows, name_cursor);
    } else {
        sel_first = resource_range(cursor, true).value;
        if (sel_tag != 0) { sel_second = resource_range(cursor, true).value; }
    }
    return ManifestSelection(
        MetadataBytes(sel_first.bytes, sel_first.length),
        MetadataBytes(sel_second.bytes, sel_second.length),
        sel_tag == 1 ? name_rows : address(), sel_instances, sel_tag);
}

void decode_manifest_sources(inout MetaCursor cursor, address src_rows) on cpu {
    u64 sources = number(cursor, 8u64, 8).value;
    u64 index = 0u64;
    while (index < sources) {
        ReadBytes module_name = resource_range(cursor, true).value;
        ReadBytes path = resource_range(cursor, false).value;
        ReadBytes scope = resource_range(cursor, true).value;
        address fingerprint = take_range(cursor, 32u64, false).value.bytes;
        unsafe_position<ManifestReadSource>(at(src_rows, index * size_of<ManifestReadSource>())) =
            ManifestReadSource(module_name, path, scope, fingerprint);
        index += 1u64;
    }
}

void decode_manifest_requirements(inout MetaCursor cursor, address req_rows) on cpu {
    u64 requirements = number(cursor, 8u64, 8).value;
    u64 index = 0u64;
    while (index < requirements) {
        ReadBytes name = resource_range(cursor, true).value;
        ReadBytes kind = resource_range(cursor, true).value;
        unsafe_position<ManifestReadRequirement>(at(req_rows, index * size_of<ManifestReadRequirement>())) =
            ManifestReadRequirement(name, kind);
        index += 1u64;
    }
}

void decode_manifest_declarations(inout MetaCursor cursor, address decl_rows, address name_rows, inout u64 name_cursor) on cpu {
    take_range(cursor, 32u64, false);
    u64 has_native = number(cursor, 1u64, 8).value;
    if (has_native != 0u64) { take_range(cursor, 32u64, false); }
    u64 declarations = number(cursor, 8u64, 8).value;
    u64 index = 0u64;
    while (index < declarations) {
        u32 tag = u32(number(cursor, 4u64, 8).value);
        ReadBytes name = resource_range(cursor, true).value;
        ReadBytes module_name = empty();
        bool has_imports = tag >= 4 && tag <= 6;
        if (has_imports || tag == 8) { module_name = resource_range(cursor, true).value; }
        u64 import_start = name_cursor;
        u64 import_count = has_imports ? fill_names(cursor, name_rows, name_cursor) : 0u64;
        unsafe_position<ManifestDecodedDeclaration>(at(decl_rows, index * size_of<ManifestDecodedDeclaration>())) =
            ManifestDecodedDeclaration(MetadataBytes(name.bytes, name.length),
                MetadataBytes(module_name.bytes, module_name.length), import_start, import_count, tag);
        index += 1u64;
    }
}

address decode_validated_manifest(ReadBytes payload, ManifestCounts counts, inout u32 status) on cpu {
    handle heap = GetProcessHeap();
    address decoded = HeapAlloc(heap, 8, size_of<ManifestDecoded>());
    if (decoded == address()) { status = MANIFEST_ALLOC; return address(); }
    address src_rows = alloc_exact_rows(heap, counts.sources, size_of<ManifestReadSource>(), status);
    address req_rows = alloc_exact_rows(heap, counts.requirements, size_of<ManifestReadRequirement>(), status);
    address decl_rows = alloc_exact_rows(heap, counts.declarations, size_of<ManifestDecodedDeclaration>(), status);
    address name_rows = alloc_exact_rows(heap, counts.names, size_of<ReadBytes>(), status);
    unsafe_position<ManifestDecoded>(decoded).sources = src_rows;
    unsafe_position<ManifestDecoded>(decoded).source_count = counts.sources;
    unsafe_position<ManifestDecoded>(decoded).requirements = req_rows;
    unsafe_position<ManifestDecoded>(decoded).requirement_count = counts.requirements;
    unsafe_position<ManifestDecoded>(decoded).declarations = decl_rows;
    unsafe_position<ManifestDecoded>(decoded).declaration_count = counts.declarations;
    unsafe_position<ManifestDecoded>(decoded).names = name_rows;
    unsafe_position<ManifestDecoded>(decoded).name_count = counts.names;
    if (status != 0) {
        release_manifest_decoded(decoded);
        return address();
    }
    MetaCursor cursor = MetaCursor(payload, 0u64);
    u64 name_cursor = 0u64;
    skip_manifest_identity(cursor);
    unsafe_position<ManifestDecoded>(decoded).selection = decode_manifest_selection(cursor, name_rows, name_cursor);
    decode_manifest_sources(cursor, src_rows);
    decode_manifest_requirements(cursor, req_rows);
    decode_manifest_declarations(cursor, decl_rows, name_rows, name_cursor);
    return decoded;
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

u64 scan_manifest_sources(inout ManifestScan scan) on cpu {
    u64 sources = manifest_number(scan, 8u64);
    if (comparing_manifest(scan)) {
        scan.same_source = sources == unsafe_position<ManifestExpected>(scan.expected).source_count;
    }
    u64 index = 0u64;
    while (index < sources && scan.status == 0) {
        scan_manifest_source(scan, index);
        index += 1u64;
    }
    return sources;
}

u64 scan_manifest_requirements(inout ManifestScan scan) on cpu {
    u64 requirements = manifest_number(scan, 8u64);
    if (comparing_manifest(scan)) {
        scan.same_source = requirements == unsafe_position<ManifestExpected>(scan.expected).requirement_count;
    }
    u64 index = 0u64;
    while (index < requirements && scan.status == 0) {
        scan_manifest_requirement(scan, index);
        index += 1u64;
    }
    return requirements;
}

u64 scan_manifest_declarations(inout ManifestScan scan, u64 declarations) on cpu {
    u64 names = 0u64;
    u64 index = 0u64;
    while (index < declarations && scan.status == 0) {
        names += scan_manifest_declaration(scan);
        index += 1u64;
    }
    return names;
}

extern "C" ManifestReadResult read_manifest(ReadBytes input, u32 decode, address expected) on cpu {
    MetaCursor cursor = MetaCursor(input, 0u64);
    MetaWord signature = number(cursor, 8u64, 8);
    if (signature.error != 0 || signature.value != BUILD_MANIFEST_MAGIC) {
        ManifestIdentity identity = ManifestIdentity(empty(), empty(), empty(), empty(), empty(), 0);
        address absent = unsafe_address(0u64);
        return ManifestReadResult(identity, absent, absent, ManifestReferences(empty(), 0u64),
            address(), empty(), MANIFEST_ABSENT);
    }
    ReadBytes payload = ReadBytes(at(input.bytes, cursor.position), input.length - cursor.position);
    ManifestScan scan = ManifestScan(MetaCursor(payload, 0u64), empty(), 0, expected, true);

    ManifestIdentity identity = manifest_identity(scan);
    if (comparing_manifest(scan)) {
        scan.same_source = equal_manifest_identity(identity, unsafe_position<ManifestExpected>(scan.expected).identity);
    }
    u64 total_names = scan_manifest_selection(scan);
    u64 sources = scan_manifest_sources(scan);
    u64 requirements = scan_manifest_requirements(scan);
    address imports_digest = manifest_digest(scan);
    address native_digest = manifest_native_digest(scan);
    u64 declarations = manifest_number(scan, 8u64);
    let first_declaration = scan.cursor.position;
    total_names += scan_manifest_declarations(scan, declarations);
    if (scan.status == 0 && scan.cursor.position != scan.cursor.input.length) {
        scan.status = MANIFEST_TRAILING;
    }

    address decoded = address();
    if (scan.status == 0 && decode != 0) {
        ManifestCounts counts = ManifestCounts(sources, requirements, declarations, total_names);
        decoded = decode_validated_manifest(payload, counts, scan.status);
    }
    u32 status = scan.status;
    if (expected != address() && status == 0 && !scan.same_source) {
        status = MANIFEST_ABSENT;
    }
    let bytes = ReadBytes(at(scan.cursor.input.bytes, first_declaration), scan.cursor.position - first_declaration);
    return ManifestReadResult(identity, imports_digest, native_digest, ManifestReferences(bytes, declarations),
        decoded, scan.invalid_text, status);
}

MetadataBytes meta_bytes(ReadBytes field) on cpu {
    return MetadataBytes(field.bytes, field.length);
}

extern "C" ManifestJsonResult render_manifest_json(ReadBytes input, ReadBytes artifact_digest) on cpu {
    ManifestReadResult read = read_manifest(input, 1, address());
    if (read.status != 0) {
        return ManifestJsonResult(HostBytes(address(), 0u64, HostReadError(0, 0)), read.invalid_text, read.status);
    }
    ManifestIdentity id = read.identity;
    ManifestJsonInput request = ManifestJsonInput(
        meta_bytes(id.path), meta_bytes(id.root), meta_bytes(id.working_directory),
        meta_bytes(id.module_name), meta_bytes(id.compiler), id.max_parameter_bytes,
        read.imports_digest, read.native_digest, meta_bytes(artifact_digest), read.decoded);
    HostBytes json = encode_manifest_json(request);
    release_manifest_decoded(read.decoded);
    return ManifestJsonResult(json, empty(), 0);
}

extern "C" HostBytes encode_manifest_bytes(ManifestExpected expected, address imports_digest,
    address native_digest, address declarations, u64 declaration_count) on cpu {
    ManifestIdentity id = expected.identity;
    ManifestSelection sel = ManifestSelection(meta_bytes(expected.selection.first),
        meta_bytes(expected.selection.second), expected.selection.instances,
        expected.selection.instance_count, expected.selection.tag);
    BuildManifest request = BuildManifest(
        meta_bytes(id.path), meta_bytes(id.root), meta_bytes(id.working_directory),
        meta_bytes(id.module_name), meta_bytes(id.compiler), id.max_parameter_bytes,
        sel, expected.sources, expected.source_count, expected.requirements, expected.requirement_count,
        imports_digest, native_digest, declarations, declaration_count);
    return encode_build_manifest(request);
}

HostBytes alloc_manifest_error<const N:u32>(read array<u8,N> text) on cpu {
    address data = HeapAlloc(GetProcessHeap(), 0, u64(N));
    if (data == address()) { return HostBytes(address(), 0u64, HostReadError(1, 8)); }
    u32 i = 0;
    while (i < N) {
        unsafe_position<u8>(at(data, u64(i))) = text[i];
        i += 1;
    }
    return HostBytes(data, u64(N), HostReadError(0, 0));
}

extern "C" HostBytes manifest_error_message(u32 status) on cpu {
    if (status == 8) { return alloc_manifest_error("模块接口被截断"); }
    if (status == 9) { return alloc_manifest_error("模块接口长度溢出"); }
    if (status == 10) { return alloc_manifest_error("模块布尔值编码错误"); }
    if (status == MANIFEST_SELECTION) { return alloc_manifest_error("模块枚举编码错误：Selection"); }
    if (status == MANIFEST_DECLARATION) { return alloc_manifest_error("模块枚举编码错误：Declaration"); }
    if (status == MANIFEST_ALLOC) { return alloc_manifest_error("无法为构建清单分配内存"); }
    return alloc_manifest_error("模块接口有未消费内容");
}
