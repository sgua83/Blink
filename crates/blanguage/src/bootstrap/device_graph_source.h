module bootstrap.device_graph_source;
import bootstrap.device_batch;
import bootstrap.condition_required_evaluate;
import bootstrap.device_graph_rows;

struct DeviceSourceGraph {
 address owner;
 DeviceBatchRequest work;
 u32 widest;
};
extern "C" bool prepare_device_source(RequiredDeviceRound round,address context,
 cfn<DeviceSourceBuffers,address,u64,u64,u64> allocate,address output) on cpu requires nonzero(allocate);
