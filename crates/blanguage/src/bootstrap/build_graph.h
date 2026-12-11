module bootstrap.build_graph;
import bootstrap.names;
import bootstrap.build_schedule;

enum GraphUnitKind : u64 { Entry=0u64; Object=1u64; Module=2u64; LinkedEntry=4u64; };
struct GraphUnitInput {
    NameBytes path;
    NameBytes root;
    NameBytes output;
    NameBytes entry;
    NameBytes target;
    u64 edge_start;
    u64 edge_count;
    GraphUnitKind kind;
};
// An external edge's input index is the identity of its borrowed Object.
struct GraphEdge { u64 index; u64 external; };

struct GraphPlanHandle {
    address plan;
    address ids;
    u64 units;
    u64 jobs;
    u64 externals;
    u64 status;
    u64 detail;
    address error_data;
    u64 error_length;
};

struct GraphUnitInfo {
    NameBytes path;
    NameBytes root;
    NameBytes artifact;
    address dependencies;
    u64 dependency_count;
    u64 contract;
    u64 interface_slot;
    u64 capture;
    u32 replace_existing;
};

struct GraphProviderNames { address rows; u64 count; address ids; };
struct CaptureTask { u64 unit; GraphProviderNames providers; u32 shared; };
struct CaptureTasks { address tasks; u64 count; i32 status; };

extern "C" GraphPlanHandle plan_graph(address rows, u64 row_count, address edges, u64 edge_count, u32 device) on cpu;
extern "C" GraphUnitInfo graph_unit_info(address plan, u64 unit) on cpu;
extern "C" CaptureTasks plan_captures(address plan, address provider_names) on cpu;
extern "C" void release_plan(address plan) on cpu;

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
extern "C" u32 run_graph(address plan,address context,u64 capacity,handle done,GraphOutput output,GraphJoin host) on cpu
    requires nonzero(host.join) requires nonzero(host.drop_output);
