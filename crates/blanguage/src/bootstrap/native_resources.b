module bootstrap.native_resources;
import bootstrap.bindings;
import bootstrap.coff;
import bootstrap.coff_format;
import bootstrap.coff_write;

const u64 COFF_MAX = 4294967295u64;
extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address data) on cpu from "ucrtbase.dll";
extern "C" address calloc(u64 count,u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void RtlMoveMemory(address to,address from,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

ResourceModule module_at(ResourceInput input, u64 index) on cpu {
    return unsafe_position<ResourceModule>(unsafe_address(address_bits(input.modules) + index * size_of<ResourceModule>()));
}
ResourceLocal local_at(ResourceInput input, u64 index) on cpu {
    return unsafe_position<ResourceLocal>(unsafe_address(address_bits(input.locals) + index * size_of<ResourceLocal>()));
}
ResourceRuntime runtime_at(ResourceInput input, u64 index) on cpu {
    return unsafe_position<ResourceRuntime>(unsafe_address(address_bits(input.runtime) + index * size_of<ResourceRuntime>()));
}
u64 order_at(address order, u64 index) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(order) + index * 8u64));
}
void order_put(address order, u64 index, u64 value) on cpu {
    unsafe_position<u64>(unsafe_address(address_bits(order) + index * 8u64)) = value;
}

bool less(ResourceInput input, u64 a, u64 b) on cpu {
    i32 order = bytes_compare(module_at(input, a).prefix, module_at(input, b).prefix);
    return order < 0 || (order == 0 && a < b);
}
void sift(ResourceInput input, address order, u64 start, u64 end) on cpu {
    u64 root = start;
    while (root < end / 2u64) {
        u64 child = root * 2u64 + 1u64;
        if (child + 1u64 < end && less(input, order_at(order, child), order_at(order, child + 1u64))) {
            child += 1u64;
        }
        u64 a = order_at(order, root);
        u64 b = order_at(order, child);
        if (!less(input, a, b)) { return; }
        order_put(order, root, b);
        order_put(order, child, a);
        root = child;
    }
}
void sort(ResourceInput input, address order) on cpu {
    u64 module_index = 0u64;
    while (module_index < input.module_count) {
        order_put(order, module_index, module_index);
        module_index += 1u64;
    }
    u64 root = input.module_count / 2u64;
    while (root > 0u64) {
        root -= 1u64;
        sift(input, order, root, input.module_count);
    }
    u64 end = input.module_count;
    while (end > 1u64) {
        end -= 1u64;
        u64 a = order_at(order, 0u64);
        u64 b = order_at(order, end);
        order_put(order, 0u64, b);
        order_put(order, end, a);
        sift(input, order, 0u64, end);
    }
}
ResourceStatus module_identities(ResourceInput input) on cpu {
    address order = malloc(input.module_count * 8u64);
    if (address_bits(order) == 0u64) { abort(); }
    sort(input, order);
    BindingBytes abi = input.has_root_abi != 0u64 ? input.root_abi : module_at(input, 0u64).abi;
    BindingBytes previous = BindingBytes(address(), 0u64);
    ResourceStatus result = ResourceStatus(0u64, input.module_count);
    u64 position = 0u64;
    while (position < input.module_count) {
        u64 index = order_at(order, position);
        ResourceModule row = module_at(input, index);
        // Equal prefixes are ordered by input index. Report the first
        // failing input, with the ABI error first on the same row.
        if (index < result.at) {
            if (bytes_compare(row.abi, abi) != 0) { result = ResourceStatus(1u64, index); }
            else if (position != 0u64 && bytes_compare(previous, row.prefix) == 0) {
                result = ResourceStatus(2u64, index);
            }
        }
        previous = row.prefix;
        position += 1u64;
    }
    free(order);
    return result;
}

struct ResourceLayout { u64 data; u64 text; ResourceStatus status; };
ResourceLayout invalid(u64 error, u64 index) on cpu {
    return ResourceLayout(0u64, 0u64, ResourceStatus(error, index));
}
ResourceLayout layout(ResourceInput input, u64 module_fields) on cpu {
    ResourceStatus status = module_identities(input);
    if (status.error != 0u64) { return ResourceLayout(0u64, 0u64, status); }
    u64 types = input.types;
    u64 programs = input.programs;
    u64 at = module_fields;
    u64 module_index = 0u64;
    while (module_index < input.module_count) {
        ResourceModule row = module_at(input, module_index);
        if (at + 4u64 > COFF_MAX) { return invalid(5u64, module_index); }
        types += row.types;
        if (types > COFF_MAX) { return invalid(3u64, module_index); }
        programs += row.programs;
        if (programs > COFF_MAX) { return invalid(4u64, module_index); }
        at += 8u64;
        module_index += 1u64;
    }
    u64 local_index = 0u64;
    while (local_index < input.local_count) {
        if (at > COFF_MAX) { return invalid(5u64, input.module_count + local_index); }
        at += 8u64;
        local_index += 1u64;
    }
    u64 text = 0u64;
    u64 runtime_index = 0u64;
    while (runtime_index < input.runtime_count) {
        if (runtime_at(input, runtime_index).used != 0u64) {
            if (text > COFF_MAX) { return invalid(5u64, input.module_count + input.local_count + text / 6u64); }
            text += 6u64;
        }
        runtime_index += 1u64;
    }
    return ResourceLayout(at, text, ResourceStatus(0u64, 0u64));
}

u8 byte_at(address data,u64 i) on cpu {return unsafe_position<u8>(unsafe_address(address_bits(data)+i));}
void put(address data,u64 i,u8 value) on cpu {unsafe_position<u8>(unsafe_address(address_bits(data)+i))=value;}
void literal(address output,u64 at,u64 value,u64 length) on cpu {u64 i=0u64;while(i<length){put(output,at+i,u8(value>>(i*8u64)));i+=1u64;}}

void generate_planned(ResourceInput input, u64 module_fields, ResourceLayout output, ResourceHost host) on cpu
    requires nonzero(host.section) requires nonzero(host.definition) requires nonzero(host.relocation) {
    array<u8,6> rdata = ".rdata";
    array<u8,20> count = "__blink_module_count";
    array<u8,24> factories = "__blink_module_factories";
    array<u8,10> factory_suffix = "_resources";
    array<u8,10> type_suffix = "_type_base";
    array<u8,13> program_suffix = "_program_base";
    BindingBytes empty = BindingBytes(address(), 0u64);
    BindingBytes factory = BindingBytes(address_of(factory_suffix[0]), 10u64);
    BindingBytes type_base = BindingBytes(address_of(type_suffix[0]), 10u64);
    BindingBytes program_base = BindingBytes(address_of(program_suffix[0]), 13u64);
    address data = host.section(host.context, BindingBytes(address_of(rdata[0]), 6u64), output.data, 1077936192);
    literal(data, 0u64, input.module_count, 8u64);
    host.definition(host.context, ResourceName(BindingBytes(address_of(count[0]), 20u64), empty), 0u64, 0, false);
    host.definition(host.context, ResourceName(BindingBytes(address_of(factories[0]), 24u64), empty), 0u64, 8, false);
    u64 types = input.types;
    u64 programs = input.programs;
    u64 at = module_fields;
    u64 module_index = 0u64;
    while (module_index < input.module_count) {
        ResourceModule row = module_at(input, module_index);
        literal(data, at, types, 4u64);
        literal(data, at + 4u64, programs, 4u64);
        host.relocation(host.context, ResourceName(row.prefix, factory), empty, 0u64, 8u64 + module_index * 8u64, u16(1));
        host.definition(host.context, ResourceName(row.prefix, type_base), 0u64, u32(at), false);
        host.definition(host.context, ResourceName(row.prefix, program_base), 0u64, u32(at + 4u64), false);
        types += row.types;
        programs += row.programs;
        at += 8u64;
        module_index += 1u64;
    }
    u64 local_index = 0u64;
    while (local_index < input.local_count) {
        ResourceLocal row = local_at(input, local_index);
        host.definition(host.context, ResourceName(row.slot, empty), 0u64, u32(at), false);
        host.relocation(host.context, ResourceName(row.name, empty), empty, 0u64, at, u16(1));
        at += 8u64;
        local_index += 1u64;
    }
    if (output.text != 0u64) {
        array<u8,5> text_name = ".text";
        address text = host.section(host.context, BindingBytes(address_of(text_name[0]), 5u64), output.text, 1615855648);
        at = 0u64;
        u64 runtime_index = 0u64;
        while (runtime_index < input.runtime_count) {
            ResourceRuntime row = runtime_at(input, runtime_index);
            if (row.used != 0u64) {
                put(text, at, u8(255));
                put(text, at + 1u64, u8(37));
                ResourceName name = ResourceName(row.name, empty);
                host.definition(host.context, name, 1u64, u32(at), true);
                host.relocation(host.context, name, input.runtime_library, 1u64, at + 2u64, u16(4));
                at += 6u64;
            }
            runtime_index += 1u64;
        }
    }
}

ResourceStatus generate(ResourceInput input, ResourceHost host) on cpu
    requires nonzero(host.section) requires nonzero(host.definition) requires nonzero(host.relocation) {
    u64 module_fields = 8u64 + 8u64 * input.module_count;
    ResourceLayout output = layout(input, module_fields);
    if (output.status.error != 0u64) { return output.status; }
    generate_planned(input, module_fields, output, host);
    return output.status;
}

u8 hex_digit(u8 value) on cpu {
    if(value<u8(10)){return value+u8(48);}return value+u8(87);
}
extern "C" u64 module_prefix(address name,u64 length,address output) on cpu {
    u64 bytes=7u64+length*2u64;
    if(address_bits(output)==0u64){return bytes;}
    literal(output,0u64,30785687480003682u64,7u64);
    u64 i=0u64;while(i<length){u64 value=u64(byte_at(name,i));
        put(output,7u64+i*2u64,hex_digit(u8(value>>4u64)));
        put(output,8u64+i*2u64,hex_digit(u8(value&15u64)));i+=1u64;
    }
    return bytes;
}

struct ResourceModules { address rows; u64 count; };

address advance(address data,u64 bytes) on cpu {
    return unsafe_address(address_bits(data)+bytes);
}

address resource_storage(u64 bytes) on cpu {
    let data=malloc(bytes);
    if(data==address()){abort();}
    return data;
}

ResourceModules collect_modules(ResourceFeed feed) on cpu requires nonzero(feed.row) {
    address rows=address();
    u64 count=0u64;
    u64 index=0u64;
    while(index<feed.count){
        let row=feed.row(feed.context,index);
        if(row.present!=0u64){
            if(count==0u64){rows=resource_storage(feed.count*size_of<ResourceModule>());}
            unsafe_position<ResourceModule>(advance(rows,count*size_of<ResourceModule>()))=row.module;
            count+=1u64;
        }
        index+=1u64;
    }
    return ResourceModules(rows,count);
}

ResourceIssue resource_issue(ResourceInput input,ResourceStatus status) on cpu {
    let prefix=status.error==2u64 ? module_at(input,status.at).prefix : BindingBytes(address(),0u64);
    return ResourceIssue(status.error,prefix);
}

struct GeneratedBuilder {
    address sections;
    address definitions;
    address relocations;
    address data;
    address names;
    u64 section_count;
    u64 definition_count;
    u64 relocation_count;
    u64 data_written;
    u64 name_written;
};

BindingBytes generated_name(address owner, ResourceName name) on cpu {
    let output = advance(unsafe_position<GeneratedBuilder>(owner).names,
        unsafe_position<GeneratedBuilder>(owner).name_written);
    u64 length = name.prefix.length + name.suffix.length;
    if (name.prefix.length != 0u64) {
        RtlMoveMemory(output, name.prefix.bytes, name.prefix.length);
    }
    if (name.suffix.length != 0u64) {
        RtlMoveMemory(advance(output, name.prefix.length), name.suffix.bytes, name.suffix.length);
    }
    unsafe_position<GeneratedBuilder>(owner).name_written += length;
    return BindingBytes(output, length);
}

extern "C" address generated_section(address owner, BindingBytes name, u64 bytes, u32 flags) on cpu {
    let index = unsafe_position<GeneratedBuilder>(owner).section_count;
    let payload = advance(unsafe_position<GeneratedBuilder>(owner).data,
        unsafe_position<GeneratedBuilder>(owner).data_written);
    unsafe_position<GeneratedBuilder>(owner).data_written += bytes;
    let stored = generated_name(owner, ResourceName(name, BindingBytes(address(), 0u64)));
    let sections = unsafe_position<GeneratedBuilder>(owner).sections;
    unsafe_position<GeneratedResourceSection>(advance(sections, index * size_of<GeneratedResourceSection>())) =
        GeneratedResourceSection(stored, payload, bytes, u64(flags));
    unsafe_position<GeneratedBuilder>(owner).section_count += 1u64;
    return payload;
}

extern "C" void generated_definition(address owner, ResourceName name, u64 section, u32 value, bool function) on cpu {
    let index = unsafe_position<GeneratedBuilder>(owner).definition_count;
    let stored = generated_name(owner, name);
    let defs = unsafe_position<GeneratedBuilder>(owner).definitions;
    unsafe_position<GeneratedResourceDefinition>(advance(defs, index * size_of<GeneratedResourceDefinition>())) =
        GeneratedResourceDefinition(stored, section, value, function ? 1 : 0);
    unsafe_position<GeneratedBuilder>(owner).definition_count += 1u64;
}

extern "C" void generated_relocation(address owner, ResourceName name, BindingBytes library,
    u64 section, u64 offset, u16 kind) on cpu {
    let index = unsafe_position<GeneratedBuilder>(owner).relocation_count;
    let stored = generated_name(owner, name);
    let rels = unsafe_position<GeneratedBuilder>(owner).relocations;
    unsafe_position<GeneratedResourceRelocation>(advance(rels, index * size_of<GeneratedResourceRelocation>())) =
        GeneratedResourceRelocation(stored, library, section, offset, u64(kind));
    unsafe_position<GeneratedBuilder>(owner).relocation_count += 1u64;
}

GeneratedResourceObject empty_generated(ResourceIssue issue) on cpu {
    return GeneratedResourceObject(issue, address(), address(), 0u64, address(), 0u64, address(), 0u64);
}

extern "C" GeneratedResourceObject generate_object(address modules, u64 module_count, ResourceRoot root) on cpu {
    ResourceIssue ok = ResourceIssue(0u64, BindingBytes(address(), 0u64));
    if (module_count == 0u64) { return empty_generated(ok); }
    let input = ResourceInput(modules, module_count, root.locals, root.local_count, root.runtime, root.runtime_count,
        root.abi, root.runtime_library, 1u64, root.types, root.programs);
    u64 module_fields = 8u64 + 8u64 * input.module_count;
    ResourceLayout planned = layout(input, module_fields);
    if (planned.status.error != 0u64) { return empty_generated(resource_issue(input, planned.status)); }

    u64 sec_cap = planned.text != 0u64 ? 2u64 : 1u64;
    u64 name_bytes = 6u64 + 20u64 + 24u64;
    u64 i = 0u64;
    while (i < input.module_count) {
        name_bytes += module_at(input, i).prefix.length * 3u64 + 10u64 + 10u64 + 13u64;
        i += 1u64;
    }
    i = 0u64;
    while (i < input.local_count) {
        let local_row = local_at(input, i);
        name_bytes += local_row.slot.length + local_row.name.length;
        i += 1u64;
    }
    if (planned.text != 0u64) { name_bytes += 5u64; }
    u64 used_runtime = 0u64;
    i = 0u64;
    while (i < input.runtime_count) {
        let rt_row = runtime_at(input, i);
        if (rt_row.used != 0u64) {
            used_runtime += 1u64;
            name_bytes += rt_row.name.length * 2u64;
        }
        i += 1u64;
    }
    u64 def_cap = 2u64 + 2u64 * input.module_count + input.local_count + used_runtime;
    u64 rel_cap = input.module_count + input.local_count + used_runtime;
    u64 defs_off = sec_cap * size_of<GeneratedResourceSection>();
    u64 rels_off = defs_off + def_cap * size_of<GeneratedResourceDefinition>();
    u64 data_off = rels_off + rel_cap * size_of<GeneratedResourceRelocation>();
    u64 names_off = data_off + planned.data + planned.text;
    address storage = calloc(1u64, names_off + name_bytes);
    if (storage == address()) { abort(); }

    GeneratedBuilder builder = GeneratedBuilder(
        storage, advance(storage, defs_off), advance(storage, rels_off),
        advance(storage, data_off), advance(storage, names_off),
        0u64, 0u64, 0u64, 0u64, 0u64);
    let host = ResourceHost(address_of(builder), c_function(generated_section),
        c_function(generated_definition), c_function(generated_relocation));
    generate_planned(input, module_fields, planned, host);
    return GeneratedResourceObject(ok, storage, builder.sections, builder.section_count,
        builder.definitions, builder.definition_count, builder.relocations, builder.relocation_count);
}

extern "C" void release_generated_object(address storage) on cpu {
    if (storage != address()) { free(storage); }
}

struct CoffResources {
    CoffSection section;
    address definitions;
    address relocations;
    address names;
    u64 definition_count;
    u64 relocation_count;
    u64 written;
    u64 next;
    BindingBytes bytes;
};

BindingBytes coff_resource_name(address owner,ResourceName name) on cpu {
    let output=advance(unsafe_position<CoffResources>(owner).names,
        unsafe_position<CoffResources>(owner).written);
    u64 length=name.prefix.length+name.suffix.length;
    RtlMoveMemory(output,name.prefix.bytes,name.prefix.length);
    if(name.suffix.length!=0u64){
        RtlMoveMemory(advance(output,name.prefix.length),name.suffix.bytes,name.suffix.length);
    }
    unsafe_position<CoffResources>(owner).written+=length;
    return BindingBytes(output,length);
}

extern "C" address coff_resource_section(address owner,BindingBytes name,u64 bytes,u32 flags) on cpu {
    address payload=calloc(1u64,bytes);
    if(payload==address()){abort();}
    BindingBytes stored=coff_resource_name(owner,ResourceName(name,BindingBytes(address(),0u64)));
    let relocations=unsafe_position<CoffResources>(owner).relocations;
    unsafe_position<CoffResources>(owner).section=CoffSection(stored.bytes,stored.length,bytes,u64(flags),
        0u64,0u64,0u64,0u64,relocations,address(),0u64,0u64,0u64,payload,0u64);
    return payload;
}

extern "C" void coff_resource_definition(address owner,ResourceName name,u64 section,u32 value,bool function) on cpu {
    let index=unsafe_position<CoffResources>(owner).definition_count;
    let definitions=unsafe_position<CoffResources>(owner).definitions;
    let stored=coff_resource_name(owner,name);
    unsafe_position<BindingDefinition>(advance(definitions,index*size_of<BindingDefinition>()))=
        BindingDefinition(stored,section,u64(value),u64(function));
    unsafe_position<CoffResources>(owner).definition_count+=1u64;
}

extern "C" void coff_resource_relocation(address owner,ResourceName name,BindingBytes library,
    u64 section,u64 offset,u16 kind) on cpu {
    let index=unsafe_position<CoffResources>(owner).relocation_count;
    let relocations=unsafe_position<CoffResources>(owner).relocations;
    let stored=coff_resource_name(owner,name);
    unsafe_position<BindingRelocation>(advance(relocations,index*size_of<BindingRelocation>()))=
        BindingRelocation(offset,kind,u16(1),0,0u64,stored,library);
    unsafe_position<CoffResources>(owner).relocation_count+=1u64;
}

extern "C" BindingRelocation read_resource_relocation(address rows,u64 index) on cpu {
    return unsafe_position<BindingRelocation>(advance(rows,index*size_of<BindingRelocation>()));
}

extern "C" BindingDefinition next_resource_definition(address owner) on cpu {
    let index=unsafe_position<CoffResources>(owner).next;
    let rows=unsafe_position<CoffResources>(owner).definitions;
    unsafe_position<CoffResources>(owner).next+=1u64;
    return unsafe_position<BindingDefinition>(advance(rows,index*size_of<BindingDefinition>()));
}

extern "C" void write_resource_coff(address owner,CoffPlan plan) on cpu {
    let output=resource_storage(plan.layout.length);
    write_layout(plan,output);
    // MSVC links the shared module factory table from its one initialized data section.
    let section=unsafe_position<CoffSection>(plan.input.sections);
    RtlMoveMemory(advance(output,section.offset),section.body,section.byte_length);
    unsafe_position<CoffResources>(owner).bytes=BindingBytes(output,plan.layout.length);
}

CoffResources coff_resources(ResourceInput input) on cpu {
    u64 names=6u64+20u64+24u64;
    u64 index=0u64;
    while(index<input.module_count){
        names+=module_at(input,index).prefix.length*3u64+10u64+10u64+13u64;
        index+=1u64;
    }
    let definitions=(2u64+2u64*input.module_count)*size_of<BindingDefinition>();
    let relocations=input.module_count*size_of<BindingRelocation>();
    let rows=resource_storage(definitions+relocations+names);
    CoffSection section=CoffSection(address(),0u64,0u64,0u64,0u64,0u64,0u64,0u64,
        address(),address(),0u64,0u64,0u64,address(),0u64);
    return CoffResources(section,rows,advance(rows,definitions),advance(rows,definitions+relocations),
        0u64,0u64,0u64,0u64,BindingBytes(address(),0u64));
}

extern "C" ResourceCoff encode_object(ResourceFeed feed) on cpu requires nonzero(feed.row) {
    let empty=BindingBytes(address(),0u64);
    ResourceCoff result=ResourceCoff(empty,ResourceIssue(0u64,empty),0);
    let rows=collect_modules(feed);
    if(rows.count!=0u64){
        let input=ResourceInput(rows.rows,rows.count,address(),0u64,address(),0u64,empty,empty,0u64,0u64,0u64);
        CoffResources output=coff_resources(input);
        let context=address_of(output);
        let host=ResourceHost(context,c_function(coff_resource_section),c_function(coff_resource_definition),
            c_function(coff_resource_relocation));
        result.issue=resource_issue(input,generate(input,host));
        if(result.issue.error==0u64){
            output.section.relocation_count=output.relocation_count;
            array<u8,17> name="@blink.resources@";
            let source=CoffSource(BindingBytes(address_of(name[0]),17u64),address_of(output.section),1u64,1u64,
                output.definition_count,cfn<CoffSection,address>(),c_function(next_resource_definition),
                c_function(read_resource_relocation));
            result.coff=with_output(source,CoffWork(context,c_function(write_resource_coff),address()));
            result.bytes=output.bytes;
        }
        free(output.section.body);
        free(output.definitions);
    }
    free(rows.rows);
    return result;
}

extern "C" void release_object(address data) on cpu { free(data); }
