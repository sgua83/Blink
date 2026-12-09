module blink.windows.gpu_dependencies;
import blink.windows.native_rows;
import blink.windows.vulkan_fence;

extern "C" void RtlMoveMemory(address output, address input, u64 size) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

SubmissionDependencies empty_dependencies() on cpu {
    return SubmissionDependencies(SubmissionEntry(0u64, address(), address(), address()), empty_rows());
}

address dependency_slot(address data, u64 index) on cpu {
    return unsafe_address(address_bits(data) + index * size_of<SubmissionEntry>());
}

SubmissionEntry dependency_at(SubmissionDependencies dependencies, u64 index) on cpu {
    return address_bits(dependencies.rows.data) == 0u64 ? dependencies.first
        : unsafe_position<SubmissionEntry>(dependency_slot(dependencies.rows.data, index));
}

void set_dependency(inout SubmissionDependencies dependencies, u64 index, SubmissionEntry entry) on cpu {
    if (address_bits(dependencies.rows.data) == 0u64) {
        dependencies.first = entry;
    } else {
        unsafe_position<SubmissionEntry>(dependency_slot(dependencies.rows.data, index)) = entry;
    }
}

void insert_at(inout SubmissionDependencies dependencies, u64 index, SubmissionEntry entry) on cpu {
    if (dependencies.rows.count != 0u64) {
        bool was_inline = address_bits(dependencies.rows.data) == 0u64;
        if (!reserve_one(dependencies.rows, size_of<SubmissionEntry>())) { abort(); }
        if (was_inline) {
            unsafe_position<SubmissionEntry>(dependencies.rows.data) = dependencies.first;
        }
        shift_rows(dependencies.rows, index, size_of<SubmissionEntry>());
    }
    set_dependency(dependencies, index, entry);
    dependencies.rows.count += 1u64;
}

void insert_dependency(inout SubmissionDependencies dependencies, SubmissionEntry entry, u32 owned,
    cfn<void,address> retain, cfn<void,address> release)
    on cpu requires nonzero(retain) requires nonzero(release) {
    u64 index = dependencies.rows.count;
    if (index != 0u64 && dependency_at(dependencies, index - 1u64).sequence >= entry.sequence) {
        u64 low = 0u64;
        while (low < index) {
            u64 middle = low + (index - low) / 2u64;
            u64 sequence = dependency_at(dependencies, middle).sequence;
            if (sequence == entry.sequence) {
                if (owned != 0) { release(entry.source); }
                return;
            }
            if (sequence < entry.sequence) { low = middle + 1u64; } else { index = middle; }
        }
    }
    if (owned == 0) { retain(entry.source); }
    insert_at(dependencies, index, entry);
}

extern "C" void insert_submission_dependency(address owner, SubmissionEntry entry, u32 owned,
    cfn<void,address> retain, cfn<void,address> release)
    on cpu requires nonzero(retain) requires nonzero(release) {
    insert_dependency(unsafe_position<SubmissionDependencies>(owner), entry, owned, retain, release);
}

extern "C" SubmissionObservation observe_submission(SubmissionEntry entry, SubmissionObserve mode, SubmissionHost host)
    on cpu requires nonzero(host.wait) requires nonzero(host.poll) requires nonzero(host.queue_lost)
    requires nonzero(host.release) requires nonzero(host.release_resources) {
    if (mode == SubmissionObserve::Recorded) {
        let observed = terminal_fence(entry.fence, host.queue_lost(entry.source));
        return SubmissionObservation(observed.status, observed.known, 0);
    }
    FenceObservation observed = FenceObservation(i32(0), 0);
    u32 waited = 0;
    if (mode == SubmissionObserve::Wait) {
        observed = FenceObservation(host.wait(entry.source), 1);
        waited = 1;
    } else {
        observed = host.poll(entry.source);
    }
    finish_submission(entry, host.queue_lost(entry.source), host.release, host.release_resources);
    return SubmissionObservation(observed.status, observed.known, waited);
}

extern "C" SubmissionObservation observe_submission_dependencies(address owner, SubmissionObserve mode, SubmissionHost host)
    on cpu requires nonzero(host.wait) requires nonzero(host.poll) requires nonzero(host.queue_lost)
    requires nonzero(host.release) requires nonzero(host.release_resources) {
    let dependencies = unsafe_position<SubmissionDependencies>(owner);
    u64 index = 0u64;
    SubmissionObservation status = SubmissionObservation(i32(0), 1, 0);
    while (index < dependencies.rows.count) {
        let entry = dependency_at(dependencies, index);
        let current = observe_submission(entry, status.known != 0 ? mode : SubmissionObserve::Recorded, host);
        if (current.status != i32(0)) { return current; }
        if (current.known == 0) { status = current; }
        index += 1u64;
    }
    return status;
}
void remove_prefix(inout SubmissionDependencies dependencies, u64 removed) on cpu {
    u64 remaining = dependencies.rows.count - removed;
    if (remaining == 0u64) {
        free_bytes(dependencies.rows.data);
        dependencies = empty_dependencies();
    } else if (remaining == 1u64) {
        dependencies.first = dependency_at(dependencies, removed);
        free_bytes(dependencies.rows.data);
        dependencies.rows = empty_rows();
        dependencies.rows.count = 1u64;
    } else {
        RtlMoveMemory(dependencies.rows.data, dependency_slot(dependencies.rows.data, removed),
            remaining * size_of<SubmissionEntry>());
        dependencies.rows.count = remaining;
    }
}

SubmissionObservation prepare_dependencies(inout SubmissionDependencies dependencies, SubmissionHost host)
    on cpu requires nonzero(host.wait) requires nonzero(host.poll) requires nonzero(host.queue_lost)
    requires nonzero(host.release) requires nonzero(host.release_resources) {
    u64 completed = 0u64;
    let count = dependencies.rows.count;
    SubmissionObservation status = SubmissionObservation(i32(0), 1, 0);
    while (completed < count) {
        let entry = dependency_at(dependencies, completed);
        status = observe_submission(entry, SubmissionObserve::Poll, host);
        if (status.status != i32(0) || status.known == 0) { break; }
        host.release(entry.source);
        completed += 1u64;
    }
    if (completed != 0u64) { remove_prefix(dependencies, completed); }
    if (status.status == i32(0) && status.known == 0) {
        u64 index = 1u64;
        while (index < dependencies.rows.count) {
            let later = observe_submission(dependency_at(dependencies, index), SubmissionObserve::Recorded, host);
            if (later.status != i32(0)) { return later; }
            index += 1u64;
        }
    }
    return status;
}

extern "C" SubmissionObservation prepare_submission_dependencies(address owner, SubmissionHost host)
    on cpu requires nonzero(host.wait) requires nonzero(host.poll) requires nonzero(host.queue_lost)
    requires nonzero(host.release) requires nonzero(host.release_resources) {
    return prepare_dependencies(unsafe_position<SubmissionDependencies>(owner), host);
}
extern "C" void drop_submission_dependencies(address owner, cfn<void,address> release)
    on cpu requires nonzero(release) {
    SubmissionDependencies dependencies = unsafe_position<SubmissionDependencies>(owner);
    unsafe_position<SubmissionDependencies>(owner) = empty_dependencies();
    u64 index = 0u64;
    while (index < dependencies.rows.count) {
        release(dependency_at(dependencies, index).source);
        index += 1u64;
    }
    free_bytes(dependencies.rows.data);
}

extern "C" void attach_submission_dependencies(address state, address owner) on cpu {
    unsafe_position<SubmissionState>(state) = SubmissionState(unsafe_position<SubmissionDependencies>(owner), 1);
    unsafe_position<SubmissionDependencies>(owner) = empty_dependencies();
}

bool publish_dependency(SubmissionEntry entry, i32 result, address output) on cpu {
    if (unsafe_position<SubmissionState>(entry.state).pending == 0) { return false; }
    complete_fence_dependency(entry.fence, result);
    unsafe_position<SubmissionDependencies>(output) = unsafe_position<SubmissionState>(entry.state).dependencies;
    unsafe_position<SubmissionState>(entry.state) = SubmissionState(empty_dependencies(), 0);
    return true;
}

void retire_dependencies(SubmissionDependencies roots, i32 result,
    cfn<void,address> release, cfn<void,address> release_resources)
    on cpu requires nonzero(release) requires nonzero(release_resources) {
    SubmissionDependencies completed = roots;
    u64 index = 0u64;
    while (index < completed.rows.count) {
        let entry = dependency_at(completed, index);
        SubmissionDependencies children = empty_dependencies();
        if (!publish_dependency(entry, result, address_of(children))) {
            completed.rows.count -= 1u64;
            SubmissionEntry last = dependency_at(completed, completed.rows.count);
            set_dependency(completed, index, last);
            release(entry.source);
            continue;
        }
        u64 child = 0u64;
        while (child < children.rows.count) {
            u64 end = completed.rows.count;
            insert_at(completed, end, dependency_at(children, child));
            child += 1u64;
        }
        free_bytes(children.rows.data);
        index += 1u64;
    }
    // Every reachable point is published before a resource destructor can query it.
    while (index != 0u64) {
        index -= 1u64;
        let source = dependency_at(completed, index).source;
        release_resources(source);
        release(source);
    }
    free_bytes(completed.rows.data);
}

extern "C" void finish_submission(SubmissionEntry entry, u32 queue_lost,
    cfn<void,address> release, cfn<void,address> release_resources)
    on cpu requires nonzero(release) requires nonzero(release_resources) {
    let observation = terminal_fence(entry.fence, queue_lost);
    if (observation.known == 0) { return; }
    SubmissionDependencies dependencies = empty_dependencies();
    if (publish_dependency(entry, observation.status, address_of(dependencies))) {
        retire_dependencies(dependencies, observation.status, release, release_resources);
        release_resources(entry.source);
    }
}
