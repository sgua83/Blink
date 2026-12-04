module blink.windows.gpu_dependencies;
import blink.windows.native_rows;

extern "C" void RtlMoveMemory(address output, address input, u64 size) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

SubmissionDependencies empty_dependencies() on cpu {
    return SubmissionDependencies(SubmissionEntry(0u64, unsafe_address(0u64)), empty_rows());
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

extern "C" DependencyObservation observe_submission_dependencies(address owner, address context,
    cfn<DependencyObservation,address,address,u32> observe) on cpu requires nonzero(observe) {
    SubmissionDependencies dependencies = unsafe_position<SubmissionDependencies>(owner);
    u64 index = 0u64;
    DependencyObservation status = DependencyObservation::Complete;
    while (index < dependencies.rows.count) {
        address source = dependency_at(dependencies, index).source;
        DependencyObservation current = observe(context, source, status == DependencyObservation::Complete ? 0 : 1);
        if (current == DependencyObservation::Failed) { return current; }
        if (current == DependencyObservation::Waiting) { status = current; }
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

DependencyObservation prepare_dependencies(inout SubmissionDependencies dependencies, address context,
    cfn<DependencyObservation,address,address,u32> observe, cfn<void,address> release)
    on cpu requires nonzero(observe) requires nonzero(release) {
    u64 completed = 0u64;
    u64 count = dependencies.rows.count;
    DependencyObservation status = DependencyObservation::Complete;
    while (completed < count) {
        address source = dependency_at(dependencies, completed).source;
        status = observe(context, source, 0);
        if (status != DependencyObservation::Complete) { break; }
        release(source);
        completed += 1u64;
    }
    if (completed != 0u64) { remove_prefix(dependencies, completed); }
    if (status == DependencyObservation::Waiting) {
        u64 index = 1u64;
        while (index < dependencies.rows.count) {
            DependencyObservation later = observe(context, dependency_at(dependencies, index).source, 1);
            if (later == DependencyObservation::Failed) { return later; }
            index += 1u64;
        }
    }
    return status;
}

extern "C" DependencyObservation prepare_submission_dependencies(address owner, address context,
    cfn<DependencyObservation,address,address,u32> observe, cfn<void,address> release)
    on cpu requires nonzero(observe) requires nonzero(release) {
    return prepare_dependencies(unsafe_position<SubmissionDependencies>(owner), context, observe, release);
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

extern "C" void retire_submission_dependencies(address owner, i32 result,
    cfn<u32,address,i32,address> take, cfn<void,address> release, cfn<void,address> retire)
    on cpu requires nonzero(take) requires nonzero(release) requires nonzero(retire) {
    SubmissionDependencies completed = unsafe_position<SubmissionDependencies>(owner);
    unsafe_position<SubmissionDependencies>(owner) = empty_dependencies();
    u64 index = 0u64;
    while (index < completed.rows.count) {
        address source = dependency_at(completed, index).source;
        SubmissionDependencies children = empty_dependencies();
        if (take(source, result, address_of(children)) == 0) {
            completed.rows.count -= 1u64;
            SubmissionEntry last = dependency_at(completed, completed.rows.count);
            set_dependency(completed, index, last);
            release(source);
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
        retire(dependency_at(completed, index).source);
    }
    free_bytes(completed.rows.data);
}
