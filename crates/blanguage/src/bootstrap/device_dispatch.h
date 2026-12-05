module bootstrap.device_dispatch;
import bootstrap.device_batch;

struct DeviceDispatchSettings { u32 lanes; u32 steps; };
struct DeviceDispatchLaunch {
 array<DeviceWords,8> inputs;
 array<u32,11> buffers;
 u32 first_jobs;
};
struct DeviceDownloaded { address words; u32 failed; };
struct DeviceDispatchHost {
 cfn<u32,address,DeviceDispatchLaunch> prepare;
 cfn<u32,address,u32> submit;
 cfn<DeviceDownloaded,address,u32> download;
 cfn<u32,address,u32,address,u32,u32> publish;
};
extern "C" u32 dispatch_device_graphs(DevicePackedBatch batch,DeviceDispatchSettings settings,
 address context,DeviceDispatchHost host) on cpu
 requires nonzero(host.prepare) requires nonzero(host.submit)
 requires nonzero(host.download) requires nonzero(host.publish);
