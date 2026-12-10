module bootstrap.native_canonical;

enum SourceAccess:u32 { Value = 0; Read = 1; InOut = 2; Other = 3; };
enum ResourceKind:u32 { None = 0; Application = 1; Owned = 2; };
enum MemoryKind:u32 { None = 0; Snapshot = 1; Dataset = 2; };

struct CanonicalBodyHost {
    cfn<void,address> elements;
    cfn<void,address> bind_sources;
    cfn<void,address> memory;
    cfn<void,address> names;
    cfn<void,address> initialization;
    cfn<void,address> publish_names;
};

struct CanonicalOutputsHost {
    cfn<address,address,usize,u32> output;
    cfn<void,address,usize,address> capture;
    cfn<void,address,usize> model;
    cfn<void,address> empty;
    cfn<void,address,address> translate;
};

struct CanonicalModelHost {
    usize owner_payloads;
    usize data_elements;
    cfn<address,address,address> payloads;
    cfn<void,address,address> sources;
    cfn<void,address,address> prefixes;
};

extern "C" void canonical_body(address context, usize count, CanonicalBodyHost body,
    CanonicalOutputsHost outputs, CanonicalModelHost model) on cpu
    requires nonzero(body.elements) requires nonzero(body.bind_sources) requires nonzero(body.memory)
    requires nonzero(body.names) requires nonzero(body.initialization) requires nonzero(body.publish_names)
    requires nonzero(outputs.output) requires nonzero(outputs.capture)
    requires nonzero(outputs.model) requires nonzero(outputs.empty)
    requires nonzero(model.payloads) requires nonzero(model.sources);

extern "C" void translate_canonical_outputs(address context, usize count,
    CanonicalOutputsHost outputs, CanonicalModelHost model) on cpu
    requires nonzero(outputs.output) requires nonzero(outputs.translate)
    requires nonzero(model.payloads) requires nonzero(model.prefixes);

struct SourceResources { ResourceKind kind; usize count; };

struct BoundSourceFacts {
    SourceAccess access;
    u32 dataset;
    u32 tile;
    usize content_width;
    SourceResources resources;
};

struct BoundSourceHost {
    cfn<void,address,usize> storage;
    cfn<void,address,usize,usize> content;
    cfn<void,address,usize,usize> resource;
};

extern "C" void bind_canonical_source(address context, usize index, BoundSourceFacts facts,
    BoundSourceHost host) on cpu
    requires nonzero(host.storage) requires nonzero(host.content) requires nonzero(host.resource);

struct MemoryInfo { MemoryKind kind; usize width; };

extern "C" void bind_canonical_memory(address context, usize count,
    cfn<MemoryInfo,address,usize> inspect, cfn<void,address,usize,usize> bind) on cpu
    requires nonzero(inspect) requires nonzero(bind);

struct InitialPositionFacts { u32 position; u32 pending; };

extern "C" u32 collect_canonical_initializations(address context, usize count,
    cfn<InitialPositionFacts,address,usize> inspect, cfn<void,address,usize> keep) on cpu
    requires nonzero(inspect) requires nonzero(keep);

extern "C" void bind_canonical_initializations(address context, usize count,
    cfn<u32,address,usize> local, cfn<void,address,usize> bind) on cpu
    requires nonzero(local) requires nonzero(bind);

struct PrefixParameterLayout { u32 dataset; u32 reference; usize width; usize source; };

extern "C" usize bind_canonical_prefix(address context, usize slot, PrefixParameterLayout layout,
    cfn<void,address,usize,usize> bind) on cpu
    requires nonzero(bind);

struct Completion { u32 present; u64 address; u64 components; u64 tasks; };
struct Known { u32 present; u32 known; };

struct SeedHost {
    cfn<Completion,address> next_completion;
    cfn<void,address,u64,u64> input_binding;
    cfn<void,address,u64> return_binding;
    cfn<void,address,u64,u64,u64> completion_binding;
};

struct BindingHost { cfn<Known,address> next; cfn<void,address> apply; };

struct ReturnModelHost {
    cfn<usize,address> capture;
    cfn<void,address,usize,usize> rebind;
    cfn<u32,address,usize,usize> register_binding;
    cfn<void,address,usize> identity;
    cfn<void,address> resources;
};

struct ReturnResourceHost {
    cfn<void,address> borrowed;
    cfn<void,address> owned;
    cfn<void,address,usize,usize> element;
    cfn<void,address> nested;
    cfn<void,address> root;
    cfn<void,address> returned;
    cfn<void,address,usize> written;
};

extern "C" usize bind_return_model(address context, usize base, ReturnModelHost host) on cpu
    requires nonzero(host.capture) requires nonzero(host.rebind)
    requires nonzero(host.register_binding) requires nonzero(host.identity) requires nonzero(host.resources);

extern "C" void bind_return_resource(address context, usize depth, usize model, u32 borrowed,
    ReturnResourceHost host) on cpu
    requires nonzero(host.borrowed) requires nonzero(host.owned) requires nonzero(host.element)
    requires nonzero(host.nested) requires nonzero(host.root)
    requires nonzero(host.returned) requires nonzero(host.written);

extern "C" void seed(address context, address inputs, u64 input_count,
    address returns, u64 return_count, SeedHost host) on cpu
    requires nonzero(host.next_completion) requires nonzero(host.input_binding)
    requires nonzero(host.return_binding) requires nonzero(host.completion_binding);

extern "C" void apply_known(address context, BindingHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.apply);
