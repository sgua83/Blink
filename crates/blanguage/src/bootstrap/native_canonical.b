module bootstrap.native_canonical;
import bootstrap.ordered_tree;

struct CanonicalReturned { u32 tag; address payload; };

extern "C" void visit_borrow_sources(BorrowEdgeGroup sources, address context,
    cfn<void,address,address> visit) on cpu
    requires nonzero(sources.stride) requires nonzero(visit)
{
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    while (true) {
        address edge = ordered_tree_step(sources.tree, sources.stride, address_of(cursor), 0);
        if (edge == address()) { return; }
        visit(context, edge);
    }
}

void visit_element_facts(address elements, address context, usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads, cfn<void,address,address> prefixes) on cpu
    requires nonzero(payloads) requires nonzero(prefixes)
{
    u32 tag = unsafe_position<u32>(elements);
    u64 base = address_bits(elements);
    if (tag == 1) {
        visit_prefix_model(unsafe_position<address>(unsafe_address(base + 8u64)), context,
            owner_payloads, data_elements, payloads, prefixes);
    } else if (tag == 3) {
        visit_element_facts(unsafe_position<address>(unsafe_address(base + 8u64)), context,
            owner_payloads, data_elements, payloads, prefixes);
        visit_element_facts(unsafe_position<address>(unsafe_address(base + 16u64)), context,
            owner_payloads, data_elements, payloads, prefixes);
    } else if (tag == 4) {
        visit_element_facts(unsafe_position<address>(unsafe_address(base + 16u64)), context,
            owner_payloads, data_elements, payloads, prefixes);
        visit_element_facts(unsafe_position<address>(unsafe_address(base + 24u64)), context,
            owner_payloads, data_elements, payloads, prefixes);
    }
}

void visit_source_model(address model, address context, usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads, cfn<void,address,address> sources) on cpu
    requires nonzero(payloads) requires nonzero(sources)
{
    CanonicalReturned entry = unsafe_position<CanonicalReturned>(model);
    if (entry.tag == 1 || entry.tag == 3) {
        sources(context, model);
    }
    if (entry.tag == 2) {
        address elements = unsafe_address(address_bits(entry.payload) + data_elements);
        if (unsafe_position<u32>(elements) == 1) {
            address element = unsafe_position<address>(unsafe_address(address_bits(elements) + 8u64));
            visit_source_model(element, context, owner_payloads, data_elements, payloads, sources);
        }
        return;
    }
    if (entry.tag == 3) {
        usize count = 0u64;
        address list = payloads(unsafe_address(address_bits(entry.payload) + owner_payloads),
            address_of(count));
        usize index = 0u64;
        while (index < count) {
            address child = unsafe_position<address>(unsafe_address(address_bits(list) + index * size_of<address>()));
            if (child != address()) {
                visit_source_model(child, context, owner_payloads, data_elements, payloads, sources);
            }
            index += 1u64;
        }
    }
}

void visit_prefix_model(address model, address context, usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads, cfn<void,address,address> prefixes) on cpu
    requires nonzero(payloads) requires nonzero(prefixes)
{
    CanonicalReturned entry = unsafe_position<CanonicalReturned>(model);
    if (entry.tag == 2) {
        prefixes(context, model);
        visit_element_facts(unsafe_address(address_bits(entry.payload) + data_elements), context,
            owner_payloads, data_elements, payloads, prefixes);
        return;
    }
    if (entry.tag == 3) {
        usize count = 0u64;
        address list = payloads(unsafe_address(address_bits(entry.payload) + owner_payloads),
            address_of(count));
        usize index = 0u64;
        while (index < count) {
            address child = unsafe_position<address>(unsafe_address(address_bits(list) + index * size_of<address>()));
            if (child != address()) {
                visit_prefix_model(child, context, owner_payloads, data_elements, payloads, prefixes);
            }
            index += 1u64;
        }
    }
}

void bind_canonical_memory(address context, usize count,
    cfn<usize,address,usize> width, cfn<void,address,usize,usize> bind) on cpu
    requires nonzero(width) requires nonzero(bind)
{
    usize index = 0u64;
    while (index < count) {
        usize parts = width(context, index);
        usize part = 0u64;
        while (part < parts) {
            bind(context, index, part);
            part += 1u64;
        }
        index += 1u64;
    }
}

extern "C" void canonical_body(address context, usize count, usize use_count,
    usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads,
    cfn<address,address,usize,u32> output,
    cfn<void,address,usize,address> capture,
    cfn<void,address,address> sources,
    cfn<void,address> bind_sources,
    cfn<usize,address,usize> memory_width,
    cfn<void,address,usize,usize> bind_memory,
    cfn<void,address,usize> model) on cpu
    requires nonzero(payloads) requires nonzero(output) requires nonzero(capture)
    requires nonzero(sources) requires nonzero(bind_sources)
    requires nonzero(memory_width) requires nonzero(bind_memory) requires nonzero(model)
{
    usize index = 0u64;
    while (index < count) {
        address entry = output(context, index, 0);
        if (entry != address()) {
            visit_source_model(entry, context, owner_payloads, data_elements, payloads, sources);
        }
        index += 1u64;
    }
    bind_sources(context);
    index = 0u64;
    while (index < count) {
        address entry = output(context, index, 0);
        if (entry != address()) { capture(context, index, entry); }
        index += 1u64;
    }
    bind_canonical_memory(context, use_count, memory_width, bind_memory);
    index = 0u64;
    while (index < count) {
        model(context, index);
        index += 1u64;
    }
}

extern "C" void translate_canonical_outputs(address context, usize count,
    usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads,
    cfn<address,address,usize,u32> output,
    cfn<void,address,address> translate,
    cfn<void,address,address> prefixes) on cpu
    requires nonzero(payloads) requires nonzero(output)
    requires nonzero(translate) requires nonzero(prefixes)
{
    usize index = 0u64;
    while (index < count) {
        address entry = output(context, index, 1);
        if (entry != address()) {
            translate(context, entry);
            visit_prefix_model(entry, context, owner_payloads, data_elements, payloads, prefixes);
        }
        index += 1u64;
    }
}

extern "C" void bind_canonical_source(address context, usize index, SourceAccess access,
    u32 dataset, u32 tile, usize content_width, usize resources,
    cfn<void,address,usize> storage,
    cfn<void,address,usize,usize> content,
    cfn<void,address,usize,usize> resource) on cpu
    requires nonzero(storage) requires nonzero(content) requires nonzero(resource)
{
    if (access != SourceAccess::Value && dataset == 0 && tile == 0) {
        storage(context, index);
    }
    if (access == SourceAccess::Read || access == SourceAccess::InOut) {
        usize part = 0u64;
        while (part < content_width) {
            content(context, index, part);
            part += 1u64;
        }
    }
    usize part = 0u64;
    while (part < resources) {
        resource(context, index, part);
        part += 1u64;
    }
}

extern "C" u32 collect_canonical_initializations(address context, usize count,
    cfn<u32,address,usize> valid, cfn<void,address,usize> keep) on cpu
    requires nonzero(valid) requires nonzero(keep)
{
    usize index = 0u64;
    while (index < count) {
        if (valid(context, index) == 0) { return 0; }
        keep(context, index);
        index += 1u64;
    }
    return 1;
}

extern "C" void bind_canonical_initializations(address context, usize count,
    cfn<u32,address,usize> local, cfn<void,address,usize> bind) on cpu
    requires nonzero(local) requires nonzero(bind)
{
    usize index = 0u64;
    while (index < count) {
        if (local(context, index) == 0) { bind(context, index); }
        index += 1u64;
    }
}

extern "C" usize bind_canonical_prefix(address context, usize slot, u32 dataset, u32 reference,
    usize width, usize source, cfn<void,address,usize,usize> bind) on cpu
    requires nonzero(bind)
{
    if (dataset != 0) { bind(context, slot, source); }
    return slot + (reference != 0 ? 2u64 : width);
}

extern "C" usize bind_return_model(address context, usize base,
    cfn<usize,address> capture,
    cfn<void,address,usize,usize> rebind,
    cfn<u32,address,usize,usize> register_binding,
    cfn<void,address,usize> identity,
    cfn<void,address> resources) on cpu
    requires nonzero(capture) requires nonzero(rebind)
    requires nonzero(register_binding) requires nonzero(identity) requires nonzero(resources)
{
    usize width = capture(context);
    rebind(context, base, width);
    usize component = 0u64;
    while (component < width) {
        usize target = base + component;
        if (register_binding(context, component, target) != 0) { identity(context, target); }
        component += 1u64;
    }
    resources(context);
    return base + width;
}

extern "C" void bind_return_resource(address context, usize depth, usize model, u32 borrowed,
    BorrowEdgeGroup nested_sources,
    cfn<void,address> borrowed_name,
    cfn<void,address> owned_name,
    cfn<void,address,usize,usize> element,
    cfn<void,address,address> nested,
    cfn<void,address> root,
    cfn<void,address> returned,
    cfn<void,address,usize> written) on cpu
    requires nonzero(nested_sources.stride)
    requires nonzero(borrowed_name) requires nonzero(owned_name) requires nonzero(element)
    requires nonzero(nested) requires nonzero(root)
    requires nonzero(returned) requires nonzero(written)
{
    if (borrowed != 0) { borrowed_name(context); }
    else { owned_name(context); }
    usize field = 0u64;
    while (field < depth) {
        element(context, field, depth - 1u64 - field);
        field += 1u64;
    }
    if (depth == 0u64) { root(context); }
    else { visit_borrow_sources(nested_sources, context, nested); }
    if (model == 0u64) { returned(context); }
    else { written(context, model - 1u64); }
}

extern "C" void seed(address context, address inputs, u64 input_count,
    address returns, u64 return_count, address completions, u64 completion_count,
    cfn<void,address,u64,u64> input_binding,
    cfn<void,address,u64> return_binding,
    cfn<void,address,u64,u64,u64> completion_binding) on cpu
    requires nonzero(input_binding)
    requires nonzero(return_binding) requires nonzero(completion_binding)
{
    u64 index = 0u64;
    while (index < input_count) {
        u64 source = unsafe_position<u64>(unsafe_address(address_bits(inputs) + index * size_of<u64>()));
        input_binding(context, source, index);
        index += 1u64;
    }
    u64 ret = 0u64;
    while (ret < return_count) {
        u64 component = unsafe_position<u64>(unsafe_address(address_bits(returns) + ret * size_of<u64>()));
        return_binding(context, component);
        ret += 1u64;
    }
    u64 item = 0u64;
    while (item < completion_count) {
        Completion completion = unsafe_position<Completion>(unsafe_address(address_bits(completions) + item * size_of<Completion>()));
        u64 input = 0u64;
        while (input < input_count) {
            u64 candidate = unsafe_position<u64>(unsafe_address(address_bits(inputs) + input * size_of<u64>()));
            if (candidate == completion.address) { break; }
            input += 1u64;
        }
        u64 component = 0u64;
        while (component < completion.count) {
            completion_binding(context, completion.address, component, input);
            component += 1u64;
        }
        item += 1u64;
    }
}

extern "C" void apply_known(address context, cfn<u32,address> next, cfn<void,address> apply) on cpu
    requires nonzero(next) requires nonzero(apply)
{
    u32 item = next(context);
    while (item != 0) {
        if (item == 2) { apply(context); }
        item = next(context);
    }
}

