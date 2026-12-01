module bootstrap.native_resources;
import bootstrap.bindings;

const u64 COFF_MAX = 4294967295u64;
extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address data) on cpu from "ucrtbase.dll";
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

extern "C" ResourceStatus generate(ResourceInput input, ResourceHost host) on cpu
    requires nonzero(host.section) requires nonzero(host.definition) requires nonzero(host.relocation) {
    u64 module_fields = 8u64 + 8u64 * input.module_count;
    ResourceLayout output = layout(input, module_fields);
    if (output.status.error != 0u64) { return output.status; }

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
