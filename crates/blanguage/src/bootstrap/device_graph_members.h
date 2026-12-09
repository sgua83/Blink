module bootstrap.device_graph_members;

struct SourceGraph {
 address names;
 address code_source;
 address live;
 u64 names_count;
 u64 codes_count;
 u64 live_count;
};
struct OpenSource { address owner; u64 atoms; };


extern "C" OpenSource open_source_graph(address topology,usize root,address environment,address roots) on cpu;
extern "C" void release_device_source(address source) on cpu;
