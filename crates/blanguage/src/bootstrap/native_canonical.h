module bootstrap.native_canonical;
import bootstrap.borrow_storage;

enum SourceAccess:u32 { Value = 0; Read = 1; InOut = 2; Other = 3; };

extern "C" void visit_borrow_sources(BorrowEdgeGroup sources, address context,
    cfn<void,address,address> visit) on cpu
    requires nonzero(sources.stride) requires nonzero(visit);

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
    requires nonzero(memory_width) requires nonzero(bind_memory) requires nonzero(model);

extern "C" void translate_canonical_outputs(address context, usize count,
    usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads,
    cfn<address,address,usize,u32> output,
    cfn<void,address,address> translate,
    cfn<void,address,address> prefixes) on cpu
    requires nonzero(payloads) requires nonzero(output)
    requires nonzero(translate) requires nonzero(prefixes);

struct BoundSourceFacts {
    SourceAccess access;
    u32 dataset;
    u32 tile;
    usize content_width;
    usize resources;
};

extern "C" void bind_canonical_source(address context, usize index, BoundSourceFacts facts,
    cfn<void,address,usize> storage,
    cfn<void,address,usize,usize> content,
    cfn<void,address,usize,usize> resource) on cpu
    requires nonzero(storage) requires nonzero(content) requires nonzero(resource);

extern "C" u32 collect_canonical_initializations(address context, usize count,
    cfn<u32,address,usize> valid, cfn<void,address,usize> keep) on cpu
    requires nonzero(valid) requires nonzero(keep);

extern "C" void bind_canonical_initializations(address context, usize count,
    cfn<u32,address,usize> local, cfn<void,address,usize> bind) on cpu
    requires nonzero(local) requires nonzero(bind);

struct PrefixParameterLayout { u32 dataset; u32 reference; usize width; usize source; };

extern "C" usize bind_canonical_prefix(address context, usize slot, PrefixParameterLayout layout,
    cfn<void,address,usize,usize> bind) on cpu
    requires nonzero(bind);

struct Completion { u64 address; u64 count; };
struct Known { u32 present; u32 known; };

extern "C" usize bind_return_model(address context, usize base,
    cfn<usize,address> capture,
    cfn<void,address,usize,usize> rebind,
    cfn<u32,address,usize,usize> register_binding,
    cfn<void,address,usize> identity,
    cfn<void,address> resources) on cpu
    requires nonzero(capture) requires nonzero(rebind)
    requires nonzero(register_binding) requires nonzero(identity) requires nonzero(resources);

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
    requires nonzero(returned) requires nonzero(written);

extern "C" void seed(address context, address inputs, u64 input_count,
    address returns, u64 return_count, address completions, u64 completion_count,
    cfn<void,address,u64,u64> input_binding,
    cfn<void,address,u64> return_binding,
    cfn<void,address,u64,u64,u64> completion_binding) on cpu
    requires nonzero(input_binding)
    requires nonzero(return_binding) requires nonzero(completion_binding);

extern "C" void apply_known(address context, cfn<Known,address> next, cfn<void,address> apply) on cpu
    requires nonzero(next) requires nonzero(apply);
