module bootstrap.device_graph_members;
import bootstrap.condition_required_evaluate;

struct SourceGraph {
 address records;
 address leaves;
 address reach;
 address names;
 address code_source;
 u64 nodes;
 u64 names_count;
 u64 codes_count;
};
struct OpenSource { address owner; u64 atoms; };


extern "C" OpenSource open_source_graph(RequiredDeviceRound round) on cpu;
extern "C" void release_device_source(address source) on cpu;
