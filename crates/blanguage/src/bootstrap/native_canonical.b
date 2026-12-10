module bootstrap.native_canonical;

enum OutputMode:u32 { Sources = 0; Capture = 1; Models = 2; };

struct CanonicalReturned { u32 tag; address payload; };

void visit_element_facts(address elements, address context, CanonicalModelHost host) on cpu
    requires nonzero(host.payloads) requires nonzero(host.prefixes)
{
    u32 tag = unsafe_position<u32>(elements);
    u64 base = address_bits(elements);
    if (tag == 1) {
        visit_prefix_model(unsafe_position<address>(unsafe_address(base + 8u64)), context, host);
    } else if (tag == 3) {
        visit_element_facts(unsafe_position<address>(unsafe_address(base + 8u64)), context, host);
        visit_element_facts(unsafe_position<address>(unsafe_address(base + 16u64)), context, host);
    } else if (tag == 4) {
        visit_element_facts(unsafe_position<address>(unsafe_address(base + 16u64)), context, host);
        visit_element_facts(unsafe_position<address>(unsafe_address(base + 24u64)), context, host);
    }
}

void visit_source_model(address model, address context, CanonicalModelHost host) on cpu
    requires nonzero(host.payloads) requires nonzero(host.sources)
{
    CanonicalReturned entry = unsafe_position<CanonicalReturned>(model);
    if (entry.tag == 1 || entry.tag == 3) {
        host.sources(context, model);
    }
    if (entry.tag == 2) {
        address elements = unsafe_address(address_bits(entry.payload) + host.data_elements);
        if (unsafe_position<u32>(elements) == 1) {
            address element = unsafe_position<address>(unsafe_address(address_bits(elements) + 8u64));
            visit_source_model(element, context, host);
        }
        return;
    }
    if (entry.tag == 3) {
        usize count = 0u64;
        address list = host.payloads(unsafe_address(address_bits(entry.payload) + host.owner_payloads),
            address_of(count));
        usize index = 0u64;
        while (index < count) {
            address child = unsafe_position<address>(unsafe_address(address_bits(list) + index * size_of<address>()));
            if (child != address()) { visit_source_model(child, context, host); }
            index += 1u64;
        }
    }
}

void visit_prefix_model(address model, address context, CanonicalModelHost host) on cpu
    requires nonzero(host.payloads) requires nonzero(host.prefixes)
{
    CanonicalReturned entry = unsafe_position<CanonicalReturned>(model);
    if (entry.tag == 2) {
        host.prefixes(context, model);
        visit_element_facts(unsafe_address(address_bits(entry.payload) + host.data_elements), context, host);
        return;
    }
    if (entry.tag == 3) {
        usize count = 0u64;
        address list = host.payloads(unsafe_address(address_bits(entry.payload) + host.owner_payloads),
            address_of(count));
        usize index = 0u64;
        while (index < count) {
            address child = unsafe_position<address>(unsafe_address(address_bits(list) + index * size_of<address>()));
            if (child != address()) { visit_prefix_model(child, context, host); }
            index += 1u64;
        }
    }
}

void visit_outputs(address context, usize count, OutputMode mode, CanonicalOutputsHost outputs,
    CanonicalModelHost model) on cpu
    requires nonzero(outputs.output) requires nonzero(outputs.capture)
    requires nonzero(outputs.model) requires nonzero(outputs.empty)
    requires nonzero(model.payloads) requires nonzero(model.sources)
{
    usize index = 0u64;
    while (index < count) {
        address entry = outputs.output(context, index, 0);
        if (mode == OutputMode::Models) {
            if (entry != address()) { outputs.model(context, index); }
            else { outputs.empty(context); }
        } else if (entry != address()) {
            if (mode == OutputMode::Sources) { visit_source_model(entry, context, model); }
            else if (mode == OutputMode::Capture) { outputs.capture(context, index, entry); }
        }
        index += 1u64;
    }
}

extern "C" void canonical_body(address context, usize count, CanonicalBodyHost body,
    CanonicalOutputsHost outputs, CanonicalModelHost model) on cpu
    requires nonzero(body.elements) requires nonzero(body.bind_sources) requires nonzero(body.memory)
    requires nonzero(body.names) requires nonzero(body.initialization) requires nonzero(body.publish_names)
    requires nonzero(outputs.output) requires nonzero(outputs.capture)
    requires nonzero(outputs.model) requires nonzero(outputs.empty)
    requires nonzero(model.payloads) requires nonzero(model.sources)
{
    body.elements(context);
    visit_outputs(context, count, OutputMode::Sources, outputs, model);
    body.bind_sources(context);
    visit_outputs(context, count, OutputMode::Capture, outputs, model);
    body.memory(context);
    visit_outputs(context, count, OutputMode::Models, outputs, model);
    body.names(context);
    body.initialization(context);
    body.publish_names(context);
}

extern "C" void translate_canonical_outputs(address context, usize count,
    CanonicalOutputsHost outputs, CanonicalModelHost model) on cpu
    requires nonzero(outputs.output) requires nonzero(outputs.translate)
    requires nonzero(model.payloads) requires nonzero(model.prefixes)
{
    usize index = 0u64;
    while (index < count) {
        address entry = outputs.output(context, index, 1);
        if (entry != address()) {
            outputs.translate(context, entry);
            visit_prefix_model(entry, context, model);
        }
        index += 1u64;
    }
}

extern "C" void bind_canonical_source(address context, usize index, BoundSourceFacts facts,
    BoundSourceHost host) on cpu
    requires nonzero(host.storage) requires nonzero(host.content) requires nonzero(host.resource)
{
    if (facts.access != SourceAccess::Value && facts.dataset == 0 && facts.tile == 0) {
        host.storage(context, index);
    }
    if (facts.access == SourceAccess::Read || facts.access == SourceAccess::InOut) {
        usize part = 0u64;
        while (part < facts.content_width) {
            host.content(context, index, part);
            part += 1u64;
        }
    }
    usize width = facts.resources.kind == ResourceKind::Application ? 1u64
        : facts.resources.kind == ResourceKind::Owned ? facts.resources.count : 0u64;
    usize part = 0u64;
    while (part < width) {
        host.resource(context, index, part);
        part += 1u64;
    }
}

extern "C" void bind_canonical_memory(address context, usize count,
    cfn<MemoryInfo,address,usize> inspect, cfn<void,address,usize,usize> bind) on cpu
    requires nonzero(inspect) requires nonzero(bind)
{
    usize index = 0u64;
    while (index < count) {
        MemoryInfo facts = inspect(context, index);
        usize width = facts.kind == MemoryKind::Snapshot ? facts.width
            : facts.kind == MemoryKind::Dataset ? 1u64 : 0u64;
        usize part = 0u64;
        while (part < width) {
            bind(context, index, part);
            part += 1u64;
        }
        index += 1u64;
    }
}

extern "C" u32 collect_canonical_initializations(address context, usize count,
    cfn<InitialPositionFacts,address,usize> inspect, cfn<void,address,usize> keep) on cpu
    requires nonzero(inspect) requires nonzero(keep)
{
    usize index = 0u64;
    while (index < count) {
        InitialPositionFacts facts = inspect(context, index);
        if (facts.position == 0 || facts.pending != 0) { return 0; }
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

extern "C" usize bind_canonical_prefix(address context, usize slot, PrefixParameterLayout layout,
    cfn<void,address,usize,usize> bind) on cpu
    requires nonzero(bind)
{
    if (layout.dataset != 0) { bind(context, slot, layout.source); }
    return slot + (layout.reference != 0 ? 2u64 : layout.width);
}

extern "C" usize bind_return_model(address context, usize base, ReturnModelHost host) on cpu
    requires nonzero(host.capture) requires nonzero(host.rebind)
    requires nonzero(host.register_binding) requires nonzero(host.identity) requires nonzero(host.resources)
{
    usize width = host.capture(context);
    host.rebind(context, base, width);
    usize component = 0u64;
    while (component < width) {
        usize target = base + component;
        if (host.register_binding(context, component, target) != 0) { host.identity(context, target); }
        component += 1u64;
    }
    host.resources(context);
    return base + width;
}

extern "C" void bind_return_resource(address context, usize depth, usize model, u32 borrowed,
    ReturnResourceHost host) on cpu
    requires nonzero(host.borrowed) requires nonzero(host.owned) requires nonzero(host.element)
    requires nonzero(host.nested) requires nonzero(host.root)
    requires nonzero(host.returned) requires nonzero(host.written)
{
    if (borrowed != 0) { host.borrowed(context); }
    else { host.owned(context); }
    usize field = 0u64;
    while (field < depth) {
        host.element(context, field, depth - 1u64 - field);
        field += 1u64;
    }
    if (depth == 0u64) { host.root(context); }
    else { host.nested(context); }
    if (model == 0u64) { host.returned(context); }
    else { host.written(context, model - 1u64); }
}

extern "C" void seed(address context, address inputs, u64 input_count,
    address returns, u64 return_count, SeedHost host) on cpu
    requires nonzero(host.next_completion) requires nonzero(host.input_binding)
    requires nonzero(host.return_binding) requires nonzero(host.completion_binding)
{
    u64 index = 0u64;
    while (index < input_count) {
        u64 source = unsafe_position<u64>(unsafe_address(address_bits(inputs) + index * size_of<u64>()));
        host.input_binding(context, source, index);
        index += 1u64;
    }
    u64 ret = 0u64;
    while (ret < return_count) {
        u64 component = unsafe_position<u64>(unsafe_address(address_bits(returns) + ret * size_of<u64>()));
        host.return_binding(context, component);
        ret += 1u64;
    }
    Completion completion = host.next_completion(context);
    while (completion.present != 0) {
        u64 input = 0u64;
        while (input < input_count) {
            u64 candidate = unsafe_position<u64>(unsafe_address(address_bits(inputs) + input * size_of<u64>()));
            if (candidate == completion.address) { break; }
            input += 1u64;
        }
        u64 component = 0u64;
        while (component < completion.components + completion.tasks) {
            host.completion_binding(context, completion.address, component, input);
            component += 1u64;
        }
        completion = host.next_completion(context);
    }
}

extern "C" void apply_known(address context, BindingHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.apply)
{
    Known item = host.next(context);
    while (item.present != 0) {
        if (item.known != 0) { host.apply(context); }
        item = host.next(context);
    }
}
