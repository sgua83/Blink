module bootstrap.build_graph;
import bootstrap.names;
import bootstrap.build_schedule;

struct GraphRange { u64 start; u64 count; };
enum GraphUnitKind : u64 { Entry=0u64; Object=1u64; Module=2u64; Archive=3u64; LinkedEntry=4u64; };
struct GraphRow { address dependencies; u64 count; GraphUnitKind kind; };
// An external edge's input index is the identity of its borrowed Object.
struct GraphEdge { u64 index; u64 external; };

struct GraphSource {
    address units;
    u64 count;
    u64 sources;
    cfn<GraphRow,address,u64> row;
    cfn<GraphEdge,address,u64> edge;
};
struct GraphStorage {
    address providers; address following; address waiting; address followers;
    address ready; address counts; address captures; address contracts; address interfaces; address stages;
};

// The allocation starts with borrowed external identities. Provider IDs below
// the unit count name units, and the remaining IDs index that prefix.
struct GraphPlan {
    address ids; u64 count; GraphStorage storage;
    u64 units; u64 jobs; u64 entries; u64 status; u64 unit; u64 detail;
};
extern "C" void release_plan(address ids,GraphStorage storage) on cpu;

enum DestinationKind : u32 { Available=0; MissingName=1; Conflict=2; SystemError=3; };
struct DestinationRegistration {
    DestinationKind kind;
    u32 status;
    u64 first;
    u32 exists;
};

// The host only lends the canonical paths for the current entry.
struct CapturePath { NameBytes path; NameBytes root; };
// Borrowed only while the original unit capture callback is running.
struct ProviderNames { address rows; u64 count; address ids; };
struct CaptureSource {
    address context;
    cfn<bool,address,u64,address> key;
    cfn<NameBytes,address,address,u64> ensures memory(read) provider;
    cfn<i32,address,address,u64,bool,ProviderNames> capture;
};

struct PreparedPath { address data; u64 units; address replace; };
struct GraphPreparation {
    CaptureSource capture;
    cfn<PreparedPath,address,u64,bool> prepare;
    cfn<bool,address,u64> header;
};

// Preparation owns destination registration and assigns the final capture indices.
extern "C" GraphPlan prepare_graph(GraphSource source,GraphPreparation host) on cpu
    requires nonzero(source.row) requires nonzero(source.edge)
    requires nonzero(host.capture.key) requires nonzero(host.capture.provider) requires nonzero(host.capture.capture)
    requires nonzero(host.prepare) requires nonzero(host.header);

// The returned ID names the first original provider, or the maximum u64 if absent.
extern "C" u64 lookup_capture_provider(ProviderNames providers,NameBytes name) on cpu;

enum ArtifactReuse : u32 { Missing = 0; Retain = 1; Refresh = 2; Failed = 3; };
enum BuiltArtifact : u32 { Fresh = 0; Reused = 1; Failed = 2; };

enum ArtifactGeneration : u32 { Prepared = 0; Ready = 1; Failed = 2; };

struct ArtifactProduction {
    cfn<ArtifactReuse,address> cached;
    cfn<ArtifactGeneration,address> generate;
    cfn<bool,address,bool> publish;
};

extern "C" BuiltArtifact build_artifact(address context,bool replace,ArtifactProduction host) on cpu
    requires nonzero(host.cached) requires nonzero(host.generate) requires nonzero(host.publish);

struct GraphOutput { address slots; u64 stride; address error; };
struct GraphJoin { cfn<void,address,address,u64> join; cfn<void,address> drop_output; };
extern "C" u32 run_graph(address owner,address context,u64 capacity,handle done,GraphOutput output,GraphJoin host) on cpu
    requires nonzero(host.join) requires nonzero(host.drop_output);
