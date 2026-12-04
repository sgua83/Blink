module bootstrap.device_graph_layout;

// Postorder device rows and per-row scratch are borrowed from the original pack.
struct DeviceFactEnvelope {
 u64 universe;
 u64 projection;
 u64 copies_per_fact;
 u64 equalities_per_join;
 u64 known_bits;
 u32 limits;
};

// The caller supplies one component row per identity and one index per atom.
struct DeviceEnvelopeInput {
 address facts;
 address codes;
 address roots;
 u64 alternatives;
 u32 count;
 u32 names;
};
struct DeviceEnvelopeComponent { u32 parent; u32 root; u32 count; };
extern "C" DeviceFactEnvelope device_fact_envelope(
 DeviceEnvelopeInput input,address components,address indices) on cpu;

// Physical result spans and scratch used by one dependency level.
struct DeviceFrontierNode {
 u32 level;
 u32 last_use;
 u32 facts_begin;
 u32 facts_limit;
 u32 class_begin;
 u32 projection_begin;
 u32 projection_limit;
};
struct DeviceFrontierLevel {
 u32 begin;
 u32 count;
 u32 release_head;
};
struct DeviceFrontierBuffers {
 address nodes;
 address extents;
 address plans;
 address levels;
 address jobs;
 address moves;
 address live;
 usize count;
 u32 names;
 u32 environment;
};
struct DeviceFrontierLayout {
 u32 valid;
 u32 facts;
 u32 projection;
 u32 class_words;
 u32 levels;
 u32 jobs;
 u32 widest;
 u32 root_facts;
};
extern "C" u32 device_pruned_reachability(address nodes,usize count,u32 environment,
                                         address live,address outputs,usize output_count) on cpu;
extern "C" DeviceFrontierLayout device_region_frontier_layout(DeviceFrontierBuffers buffers,DeviceFactEnvelope envelope,
                                                               address outputs,usize output_count) on cpu;

