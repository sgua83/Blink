module blink.windows.vulkan_fence;

struct FenceState { u64 handle; i32 status; u32 known; };
struct FenceObservation { i32 status; u32 known; };

extern "C" i32 create_fence_state(address owner, address device,
    cfn<i32,address,address,address,address> create) on cpu requires nonzero(create);
extern "C" i32 reset_fence_state(address owner, address device,
    cfn<i32,address,u32,address> reset) on cpu requires nonzero(reset);
extern "C" FenceObservation terminal_fence(address owner, u32 queue_lost) on cpu;
extern "C" i32 wait_fence(address owner, address device, u32 queue_lost,
    cfn<i32,address,u32,address,u32,u64> wait, address queue,
    cfn<void,address> report_loss) on cpu requires nonzero(wait) requires nonzero(report_loss);
extern "C" FenceObservation poll_fence(address owner, address device, u32 queue_lost,
    cfn<i32,address,u64> poll, address queue, cfn<void,address> report_loss)
    on cpu requires nonzero(poll) requires nonzero(report_loss);
extern "C" void inherit_fence_observation(address owner, address completed) on cpu;
extern "C" void complete_fence_dependency(address owner, i32 result) on cpu;
extern "C" void release_fence_state(address owner, address device,
    cfn<void,address,u64,address> destroy) on cpu requires nonzero(destroy);
extern "C" i32 wait_fence_for_release(address owner, address device, u32 queue_lost,
    cfn<i32,address,u32,address,u32,u64> wait, address queue,
    cfn<void,address> report_loss, cfn<void,i32> report_wait_error)
    on cpu requires nonzero(wait) requires nonzero(report_loss) requires nonzero(report_wait_error);
