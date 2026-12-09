module blink.windows.vulkan_fence;

extern "C" void abort() on cpu from "ucrtbase.dll";

const u32 FenceCreateInfoType = 8;
const i32 DeviceLost = i32(-4);
const i32 NotReady = i32(1);

struct FenceCreateInfo {
    u32 structure_type;
    address next;
    u32 flags;
};

extern "C" i32 create_fence_state(address owner, address device,
    cfn<i32,address,address,address,address> create) on cpu requires nonzero(create) {
    let info = FenceCreateInfo(FenceCreateInfoType, address(), 0);
    u64 handle = 0u64;
    let status = create(device, address_of(info), address(), address_of(handle));
    if (status == i32(0)) {
        unsafe_position<FenceState>(owner) = FenceState(handle, i32(0), 0);
    }
    return status;
}

extern "C" i32 reset_fence_state(address owner, address device,
    cfn<i32,address,u32,address> reset) on cpu requires nonzero(reset) {
    let handle = unsafe_position<FenceState>(owner).handle;
    let status = reset(device, 1, address_of(handle));
    if (status == i32(0)) {
        unsafe_position<FenceState>(owner).known = 0;
    }
    return status;
}

extern "C" FenceObservation terminal_fence(address owner, u32 queue_lost) on cpu {
    let state = unsafe_position<FenceState>(owner);
    if (state.known != 0) { return FenceObservation(state.status, 1); }
    if (queue_lost != 0) { return FenceObservation(DeviceLost, 1); }
    return FenceObservation(i32(0), 0);
}

void observe_fence(address owner, i32 status, address queue, cfn<void,address> report_loss)
    on cpu requires nonzero(report_loss) {
    if (status == DeviceLost) {
        report_loss(queue);
    }
    if (status == i32(0) || status == DeviceLost) {
        unsafe_position<FenceState>(owner).status = status;
        unsafe_position<FenceState>(owner).known = 1;
    }
}

extern "C" i32 wait_fence(address owner, address device, u32 queue_lost,
    cfn<i32,address,u32,address,u32,u64> wait, address queue,
    cfn<void,address> report_loss) on cpu requires nonzero(wait) requires nonzero(report_loss) {
    let observed = terminal_fence(owner, queue_lost);
    if (observed.known != 0) { return observed.status; }
    let handle = unsafe_position<FenceState>(owner).handle;
    let status = wait(device, 1, address_of(handle), 1, 18446744073709551615u64);
    observe_fence(owner, status, queue, report_loss);
    return status;
}

extern "C" FenceObservation poll_fence(address owner, address device, u32 queue_lost,
    cfn<i32,address,u64> poll, address queue, cfn<void,address> report_loss)
    on cpu requires nonzero(poll) requires nonzero(report_loss) {
    let observed = terminal_fence(owner, queue_lost);
    if (observed.known != 0) { return observed; }
    let status = poll(device, unsafe_position<FenceState>(owner).handle);
    observe_fence(owner, status, queue, report_loss);
    if (status == NotReady) { return FenceObservation(i32(0), 0); }
    return FenceObservation(status, 1);
}

extern "C" void complete_fence_dependency(address owner, i32 result) on cpu {
    if (unsafe_position<FenceState>(owner).known == 0) {
        unsafe_position<FenceState>(owner).status = result;
        unsafe_position<FenceState>(owner).known = 1;
    }
}

extern "C" void inherit_fence_observation(address owner, address completed) on cpu {
    let observed = terminal_fence(completed, 0);
    if (observed.known != 0) {
        complete_fence_dependency(owner, observed.status);
    }
}

extern "C" void release_fence_state(address owner, address device,
    cfn<void,address,u64,address> destroy) on cpu requires nonzero(destroy) {
    let handle = unsafe_position<FenceState>(owner).handle;
    if (handle != 0u64) {
        unsafe_position<FenceState>(owner).handle = 0u64;
        destroy(device, handle, address());
    }
}

extern "C" i32 wait_fence_for_release(address owner, address device, u32 queue_lost,
    cfn<i32,address,u32,address,u32,u64> wait, address queue,
    cfn<void,address> report_loss, cfn<void,i32> report_wait_error)
    on cpu requires nonzero(wait) requires nonzero(report_loss) requires nonzero(report_wait_error) {
    let observed = terminal_fence(owner, queue_lost);
    if (observed.known != 0) { return observed.status; }
    let status = wait_fence(owner, device, queue_lost, wait, queue, report_loss);
    // A failed wait does not grant release while work can still be in flight.
    if (status != i32(0) && status != DeviceLost) {
        report_wait_error(status);
        abort();
    }
    return status;
}
