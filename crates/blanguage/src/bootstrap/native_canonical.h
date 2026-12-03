module bootstrap.native_canonical;

enum OutputMode:u32 {Sources=0;Capture=1;Models=2;Translate=3;};
enum SourceAccess:u32 {Value=0;Read=1;InOut=2;Other=3;};
enum ResourceKind:u32 {None=0;Application=1;Owned=2;};
enum MemoryKind:u32 {None=0;Snapshot=1;Dataset=2;};
enum CanonicalModelKind:u32 {Unit=0;Value=1;Owned=2;Data=3;};
enum ModelWalkMode:u32 {Collect=0;Prefix=1;};

struct CanonicalBodyHost {
    cfn<void,address> elements;
    cfn<void,address> sources;
    cfn<void,address> bind_sources;
    cfn<void,address> capture;
    cfn<void,address> memory;
    cfn<void,address> models;
    cfn<void,address> names;
    cfn<void,address> initialization;
    cfn<void,address> publish_names;
};
extern "C" void canonical_body(address context,CanonicalBodyHost host) on cpu
    requires nonzero(host.elements) requires nonzero(host.sources) requires nonzero(host.bind_sources)
    requires nonzero(host.capture) requires nonzero(host.memory) requires nonzero(host.models)
    requires nonzero(host.names) requires nonzero(host.initialization) requires nonzero(host.publish_names);

struct CanonicalOutputsHost {
    cfn<u32,address,usize,OutputMode> present;
    cfn<void,address,usize> sources;
    cfn<void,address,usize> capture;
    cfn<void,address,usize> model;
    cfn<void,address> empty;
    cfn<void,address,usize> translate;
    cfn<void,address,usize> prefix;
};
extern "C" void visit_canonical_outputs(address context,usize count,OutputMode mode,CanonicalOutputsHost host) on cpu
    requires nonzero(host.present) requires nonzero(host.sources) requires nonzero(host.capture)
    requires nonzero(host.model) requires nonzero(host.empty) requires nonzero(host.translate) requires nonzero(host.prefix);

struct BoundSourceFacts {SourceAccess access;u32 dataset;u32 tile;};
struct SourceResources {ResourceKind kind;usize count;};
struct BoundSourceHost {
    cfn<void,address,usize> storage;
    cfn<usize,address> content_width;
    cfn<void,address,usize,usize> content;
    cfn<SourceResources,address> resources;
    cfn<void,address,usize,usize> resource;
};
extern "C" void bind_canonical_source(address context,usize index,BoundSourceFacts facts,BoundSourceHost host) on cpu
    requires nonzero(host.storage) requires nonzero(host.content_width) requires nonzero(host.content)
    requires nonzero(host.resources) requires nonzero(host.resource);

struct MemoryInfo {MemoryKind kind;usize width;};
extern "C" void bind_canonical_memory(address context,usize count,cfn<MemoryInfo,address,usize> inspect,
    cfn<void,address,usize,usize> bind) on cpu requires nonzero(inspect) requires nonzero(bind);

struct InitialPositionFacts {u32 position;u32 pending;};
extern "C" u32 collect_canonical_initializations(address context,usize count,
    cfn<InitialPositionFacts,address,usize> inspect,cfn<void,address,usize> keep) on cpu
    requires nonzero(inspect) requires nonzero(keep);
extern "C" void bind_canonical_initializations(address context,usize count,
    cfn<u32,address,usize> local,cfn<void,address,usize> bind) on cpu requires nonzero(local) requires nonzero(bind);

struct PrefixParameterLayout {u32 dataset;u32 reference;usize width;usize source;};
extern "C" usize bind_canonical_prefix(address context,usize slot,PrefixParameterLayout layout,
    cfn<void,address,usize,usize> bind) on cpu requires nonzero(bind);

struct CanonicalModelFacts {CanonicalModelKind kind;usize payloads;};
struct CanonicalModelHost {
    cfn<CanonicalModelFacts,address> inspect;
    cfn<address,address,usize,ModelWalkMode> payload;
    cfn<address,address> element;
    cfn<void,address,address> sources;
    cfn<void,address,address> prefixes;
    cfn<void,address,address> elements;
};
extern "C" void visit_canonical_model(address model,address context,ModelWalkMode mode,CanonicalModelHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.payload) requires nonzero(host.element)
    requires nonzero(host.sources) requires nonzero(host.prefixes) requires nonzero(host.elements);

struct Index {u32 present;u64 value;};
struct Completion {u32 present;u64 address;u64 components;u64 tasks;};
struct Known {u32 present;u32 known;};
struct SeedHost {
 cfn<u64,address> count;cfn<u64,address,u64> input;
 cfn<void,address> prepare_returns;cfn<Index,address> next_return;cfn<Completion,address> next_completion;
 cfn<void,address,u64,u64> input_binding;cfn<void,address,u64> return_binding;
 cfn<void,address,u64,u64,u64> completion_binding;
};
struct BindingHost {cfn<Known,address> next;cfn<void,address> apply;};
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
extern "C" void seed(address context,u32 task_source,u32 returned_view,SeedHost host) on cpu
 requires nonzero(host.count) requires nonzero(host.input) requires nonzero(host.prepare_returns)
 requires nonzero(host.next_return) requires nonzero(host.next_completion)
 requires nonzero(host.input_binding) requires nonzero(host.return_binding) requires nonzero(host.completion_binding);
extern "C" void apply_known(address context,BindingHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.apply);
