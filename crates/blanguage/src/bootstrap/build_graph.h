module bootstrap.build_graph;
import bootstrap.names;
import bootstrap.build_schedule;

struct GraphRange { u64 start; u64 count; };
enum GraphUnitKind : u64 { Entry=0u64; Object=1u64; Module=2u64; LinkedEntry=4u64; };
struct GraphRow { u64 edge_start; u64 edge_count; GraphUnitKind kind; };
// An external edge's input index is the identity of its borrowed Object.
struct GraphEdge { u64 index; u64 external; };

struct GraphSource {
    address rows;
    u64 row_count;
    address edges;
    u64 edge_count;
};
struct GraphStorage {
    address providers;
    address captures;
    address contracts;
    address interfaces;
    address queue;
};

// The allocation starts with borrowed external identities. Provider IDs below
// the unit count name units, and the remaining IDs index that prefix.
struct GraphPlan {
    address ids; u64 count; GraphStorage storage;
    u64 units; u64 jobs; u64 entries; u64 externals; u64 status; u64 unit; u64 detail;
};
extern "C" void release_plan(address ids,GraphStorage storage) on cpu;

enum DestinationKind : u32 { Available=0; MissingName=1; Conflict=2; SystemError=3; };
struct DestinationRegistration {
    DestinationKind kind;
    u32 status;
    u64 first;
    u32 exists;
};

struct DestinationPath { address data; u64 units; };
struct PreparationStatus { u64 kind; u64 unit; u64 detail; };

// The host lends canonical paths for entry units while planning captures.
struct CapturePath { NameBytes path; NameBytes root; };
struct CaptureTask { u64 unit; u64 provider_start; u64 provider_count; u32 shared; };
struct CapturePlan { address tasks; u64 task_count; address providers; u64 provider_count; i32 status; };

extern "C" GraphPlan plan_graph(GraphSource source,u32 device) on cpu;
extern "C" PreparationStatus register_destinations(address paths,u64 count,address replace_out) on cpu;
extern "C" CapturePlan plan_captures(address owner,address entry_keys,address provider_names) on cpu;
extern "C" void release_capture_plan(CapturePlan plan) on cpu;

enum ArtifactReuse : u32 { Missing = 0; Retain = 1; Failed = 2; };
enum BuiltArtifact : u32 { Fresh = 0; Reused = 1; Failed = 2; };

struct ArtifactProduction {
    cfn<ArtifactReuse,address> cached;
    cfn<u32,address> generate;
};

extern "C" BuiltArtifact build_artifact(address context,u32 replace,ArtifactProduction host) on cpu
    requires nonzero(host.cached) requires nonzero(host.generate);

struct GraphOutput { address slots; u64 stride; address error; };
struct GraphJoin { cfn<void,address,address,u64> join; cfn<void,address> drop_output; };
extern "C" u32 run_graph(address owner,address context,u64 capacity,handle done,GraphOutput output,GraphJoin host) on cpu
    requires nonzero(host.join) requires nonzero(host.drop_output);
