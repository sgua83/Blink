module bootstrap.device_graph_rows;
import bootstrap.condition_required_evaluate;

struct DeviceSourceBuffers {
 address graph;
 address nodes;
 address atoms;
 address codes;
 address roots;
 address plans;
 address layers;
 address jobs;
 address query;
};

struct EncodedDeviceRows { u32 environment; u64 alternatives; u64 codes; };
extern "C" EncodedDeviceRows encode_device_rows(address topology,address environment,address roots,address source,DeviceSourceBuffers memory) on cpu;
