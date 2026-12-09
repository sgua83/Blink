module blink.windows.vulkan_buffers;
import blink.windows.native_rows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 size) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output, address input, u64 size) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

const u64 BLOCK_BYTES = 1048576u64;
struct Span { u64 start; u64 end; };
struct MemoryClass { u32 index; u32 addressable; u32 mapped; };
struct MemoryType { u32 flags; u32 heap; };
struct VkMemoryHeap { u64 size; u32 flags; };
struct VkPhysicalDeviceMemoryProperties {
    u32 type_count;
    array<MemoryType,32> types;
    u32 heap_count;
    array<VkMemoryHeap,16> heaps;
};
struct VkMemoryProperties2 { u32 kind; address next; VkPhysicalDeviceMemoryProperties memory; };
struct VkMemoryBudgetProperties { u32 kind; address next; array<u64,16> budget; array<u64,16> usage; };
struct MemoryLane {
    address previous;
    address next;
    address first;
    address last;
    MemoryClass kind;
};
struct Block {
    address previous;
    address next;
    address lane;
    u64 memory;
    u64 size;
    u32 memory_type;
    address mapped;
    u64 users;
    Rows available;
};
struct RangeChoice { BufferRange range; BufferFailure failure; i32 status; u64 allocation_bytes; };
struct VkBufferCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    u64 size;
    u32 usage;
    u32 sharing;
    u32 family_count;
    address families;
};
struct VkBufferMemoryRequirementsInfo2 { u32 kind; address next; u64 buffer; };
struct VkMemoryDedicatedRequirements { u32 kind; address next; u32 preferred; u32 required; };
struct VkMemoryRequirements2 { u32 kind; address next; VkMemoryRequirements requirements; };
struct VkMemoryDedicatedAllocateInfo { u32 kind; address next; u64 image; u64 buffer; };
struct VkMemoryAllocateFlagsInfo { u32 kind; address next; u32 flags; u32 mask; };
struct VkBufferDeviceAddressInfo { u32 kind; address next; u64 buffer; };

address byte_offset(address base, u64 bytes) on cpu { return unsafe_address(address_bits(base) + bytes); }
address span_slot(Rows rows, u64 index) on cpu { return byte_offset(rows.data, index * size_of<Span>()); }
BufferRange no_range() on cpu { return BufferRange(address(), 0u64, 0u64); }

void insert_span(inout Rows rows, u64 index, Span span) on cpu {
    if (!reserve_one(rows, size_of<Span>())) { abort(); }
    shift_rows(rows, index, size_of<Span>());
    unsafe_position<Span>(span_slot(rows, index)) = span;
    rows.count += 1u64;
}

void remove_span(inout Rows rows, u64 index) on cpu {
    rows.count -= 1u64;
    if (index < rows.count) {
        RtlMoveMemory(span_slot(rows, index), span_slot(rows, index + 1u64),
            (rows.count - index) * size_of<Span>());
    }
}

void return_span(inout Rows rows, Span range) on cpu {
    u64 low = 0u64;
    u64 high = rows.count;
    while (low < high) {
        u64 middle = low + (high - low) / 2u64;
        if (unsafe_position<Span>(span_slot(rows, middle)).start < range.start) {
            low = middle + 1u64;
        } else {
            high = middle;
        }
    }
    bool joins_right = low < rows.count && unsafe_position<Span>(span_slot(rows, low)).start == range.end;
    if (low != 0u64 && unsafe_position<Span>(span_slot(rows, low - 1u64)).end == range.start) {
        u64 end = range.end;
        if (joins_right) {
            end = unsafe_position<Span>(span_slot(rows, low)).end;
            remove_span(rows, low);
        }
        unsafe_position<Span>(span_slot(rows, low - 1u64)).end = end;
    } else if (joins_right) {
        unsafe_position<Span>(span_slot(rows, low)).start = range.start;
    } else {
        insert_span(rows, low, range);
    }
}

BufferRange take_span(address owner, u64 bytes, u64 alignment) on cpu requires nonzero(alignment) {
    u64 index = 0u64;
    while (index < unsafe_position<Block>(owner).available.count) {
        let record = span_slot(unsafe_position<Block>(owner).available, index);
        let span = unsafe_position<Span>(record);
        let remainder = span.start % alignment;
        let padding = remainder == 0u64 ? 0u64 : alignment - remainder;
        if (padding <= span.end - span.start && bytes <= span.end - span.start - padding) {
            u64 offset = span.start + padding;
            u64 end = offset + bytes;
            if (span.start < offset) {
                unsafe_position<Span>(record).end = offset;
                if (end < span.end) {
                    insert_span(unsafe_position<Block>(owner).available, index + 1u64, Span(end, span.end));
                }
            } else if (end < span.end) {
                unsafe_position<Span>(record).start = end;
            } else {
                remove_span(unsafe_position<Block>(owner).available, index);
            }
            unsafe_position<Block>(owner).users += 1u64;
            return BufferRange(owner, offset, bytes);
        }
        index += 1u64;
    }
    return no_range();
}

MemoryType memory_type(address memory, u32 index) on cpu {
    let entries = address_of(unsafe_position<VkPhysicalDeviceMemoryProperties>(memory).types[0]);
    return unsafe_position<MemoryType>(byte_offset(entries, u64(index) * size_of<MemoryType>()));
}

MemoryHeapInfo heap_info(address memory, u32 index) on cpu {
    let kind = memory_type(memory, index);
    let heaps = address_of(unsafe_position<VkPhysicalDeviceMemoryProperties>(memory).heaps[0]);
    let heap = unsafe_position<VkMemoryHeap>(byte_offset(heaps, u64(kind.heap) * size_of<VkMemoryHeap>()));
    return MemoryHeapInfo(kind.flags, kind.heap, heap.size);
}

extern "C" address capture_device_memory(address physical,cfn<void,address,address> query) on cpu requires nonzero(query) {
    let memory=alloc_bytes(size_of<VkPhysicalDeviceMemoryProperties>());
    query(physical,memory);
    return memory;
}

extern "C" void release_device_memory(address memory) on cpu {
    free_bytes(memory);
}

extern "C" TypeChoice select_memory_type(address memory, u32 mask, u32 properties, bool prefer_cache) on cpu {
    TypeChoice choice = TypeChoice(0, false);
    u32 index = 0;
    let count = unsafe_position<VkPhysicalDeviceMemoryProperties>(memory).type_count;
    while (index < count) {
        let kind = memory_type(memory, index);
        if ((mask & (1 << index)) != 0 && (kind.flags & properties) == properties) {
            if (!prefer_cache || (kind.flags & 8) != 0) { return TypeChoice(index, true); }
            if (!choice.found) { choice = TypeChoice(index, true); }
        }
        index += 1;
    }
    return choice;
}

address find_lane(address pool, MemoryClass kind) on cpu {
    address current = unsafe_position<BufferPool>(pool).first;
    while (current != address()) {
        let lane = unsafe_position<MemoryLane>(current);
        if (lane.kind.index == kind.index && lane.kind.addressable == kind.addressable && lane.kind.mapped == kind.mapped) {
            return current;
        }
        current = lane.next;
    }
    return address();
}

address attach_lane(address pool, MemoryClass kind) on cpu {
    address owner = HeapAlloc(GetProcessHeap(), 0, size_of<MemoryLane>());
    if (owner == address()) { abort(); }
    let last = unsafe_position<BufferPool>(pool).last;
    unsafe_position<MemoryLane>(owner) = MemoryLane(last, address(), address(), address(), kind);
    if (last != address()) {
        unsafe_position<MemoryLane>(last).next = owner;
    } else {
        unsafe_position<BufferPool>(pool).first = owner;
    }
    unsafe_position<BufferPool>(pool).last = owner;
    return owner;
}

void attach_block(address lane, address block) on cpu {
    let last = unsafe_position<MemoryLane>(lane).last;
    unsafe_position<Block>(block).lane = lane;
    unsafe_position<Block>(block).previous = last;
    if (last != address()) {
        unsafe_position<Block>(last).next = block;
    } else {
        unsafe_position<MemoryLane>(lane).first = block;
    }
    unsafe_position<MemoryLane>(lane).last = block;
}

void detach_lane(address pool, address owner) on cpu {
    let lane = unsafe_position<MemoryLane>(owner);
    if (lane.previous != address()) {
        unsafe_position<MemoryLane>(lane.previous).next = lane.next;
    } else {
        unsafe_position<BufferPool>(pool).first = lane.next;
    }
    if (lane.next != address()) {
        unsafe_position<MemoryLane>(lane.next).previous = lane.previous;
    } else {
        unsafe_position<BufferPool>(pool).last = lane.previous;
    }
    free_bytes(owner);
}

void detach_block(address pool, Block block) on cpu {
    let lane = block.lane;
    if (block.previous != address()) {
        unsafe_position<Block>(block.previous).next = block.next;
    } else {
        unsafe_position<MemoryLane>(lane).first = block.next;
    }
    if (block.next != address()) {
        unsafe_position<Block>(block.next).previous = block.previous;
    } else {
        unsafe_position<MemoryLane>(lane).last = block.previous;
    }
    if (unsafe_position<MemoryLane>(lane).first == address()) { detach_lane(pool, lane); }
}

void release_range(address pool, address device, BufferRange range, BufferRelease release)
    on cpu requires nonzero(release.free_memory) requires nonzero(release.unmap) {
    let owner = range.block;
    unsafe_position<Block>(owner).users -= 1u64;
    let block = unsafe_position<Block>(owner);
    if (block.users != 0u64) {
        return_span(unsafe_position<Block>(owner).available, Span(range.offset, range.offset + range.bytes));
        return;
    }
    if (block.lane != address()) { detach_block(pool, block); }
    if (block.mapped != address()) { release.unmap(device, block.memory); }
    release.free_memory(device, block.memory, address());
    free_bytes(block.available.data);
    free_bytes(owner);
}

RangeChoice create_block(address pool, address device, u64 bytes, u64 size, u64 dedicated,
    bool pooled, address lane, MemoryClass kind, BufferDriver driver) on cpu requires nonzero(driver.allocate)
    requires nonzero(driver.map) requires nonzero(driver.release.free_memory) {
    let dedicated_info = VkMemoryDedicatedAllocateInfo(1000127001, address(), 0u64, dedicated);
    let dedicated_link = dedicated != 0u64 ? address_of(dedicated_info) : address();
    let flags = VkMemoryAllocateFlagsInfo(1000060000, dedicated_link, 2, 0);
    let info = VkMemoryAllocateInfo(5, kind.addressable != 0 ? address_of(flags) : dedicated_link, size, kind.index);
    u64 memory = 0u64;
    i32 status = driver.allocate(device, address_of(info), address(), address_of(memory));
    if (status != 0) { return RangeChoice(no_range(), BufferFailure::Allocate, status, size); }
    address mapped = address();
    if (kind.mapped != 0) {
        status = driver.map(device, memory, 0u64, size, 0, address_of(mapped));
        if (status != 0) {
            driver.release.free_memory(device, memory, address());
            return RangeChoice(no_range(), BufferFailure::Map, status, size);
        }
    }
    address owner = HeapAlloc(GetProcessHeap(), 0, size_of<Block>());
    if (owner == address()) { abort(); }
    Rows available = empty_rows();
    if (bytes < size) { insert_span(available, 0u64, Span(bytes, size)); }
    unsafe_position<Block>(owner) = Block(address(), address(), address(), memory, size, kind.index, mapped, 1u64, available);
    if (pooled) {
        address selected = lane == address() ? attach_lane(pool, kind) : lane;
        attach_block(selected, owner);
    }
    return RangeChoice(BufferRange(owner, 0u64, bytes), BufferFailure::None, i32(0), size);
}

RangeChoice choose_range(address pool, address device, VkMemoryRequirements required, u64 dedicated,
    u64 minimum_alignment, MemoryClass kind, BufferDriver driver) on cpu requires nonzero(driver.allocate)
    requires nonzero(driver.map) requires nonzero(driver.release.free_memory) {
    let bytes = required.size;
    if (dedicated != 0u64 || bytes >= BLOCK_BYTES) {
        return create_block(pool, device, bytes, bytes, dedicated, false, address(), kind, driver);
    }
    let alignment = max(minimum_alignment, required.alignment);
    let lane = find_lane(pool, kind);
    if (lane != address() && alignment != 0u64) {
        address current = unsafe_position<MemoryLane>(lane).first;
        while (current != address()) {
            let range = take_span(current, bytes, alignment);
            if (range.block != address()) {
                return RangeChoice(range, BufferFailure::None, i32(0), BLOCK_BYTES);
            }
            current = unsafe_position<Block>(current).next;
        }
    }
    return create_block(pool, device, bytes, BLOCK_BYTES, 0u64, true, lane, kind, driver);
}

extern "C" BufferStart create_buffer(address pool, address device, BufferRequest request,
    address memory, BufferDriver driver) on cpu requires nonzero(driver.create_buffer)
    requires nonzero(driver.requirements) requires nonzero(driver.allocate) requires nonzero(driver.map)
    requires nonzero(driver.bind) requires nonzero(driver.release.destroy_buffer)
    requires nonzero(driver.release.free_memory) requires nonzero(driver.release.unmap) {
    let size = max((request.bytes / 4u64 + u64(request.bytes % 4u64 != 0u64)) * 4u64, 4u64);
    if (request.limited != 0 && size > request.limit) {
        return BufferStart(0u64, size, no_range(), BufferFailure::Limit, i32(0), 0, 0u64, MemoryHeapInfo(0, 0, 0u64));
    }
    let info = VkBufferCreateInfo(12, address(), 0, size, request.usage, 0, 0, address());
    u64 buffer = 0u64;
    i32 status = driver.create_buffer(device, address_of(info), address(), address_of(buffer));
    if (status != 0) { return BufferStart(0u64, size, no_range(), BufferFailure::Buffer, status, 0, 0u64, MemoryHeapInfo(0, 0, 0u64)); }

    let input = VkBufferMemoryRequirementsInfo2(1000146000, address(), buffer);
    VkMemoryDedicatedRequirements dedicated = VkMemoryDedicatedRequirements(1000127000, address(), 0, 0);
    VkMemoryRequirements2 output = VkMemoryRequirements2(1000146003, address_of(dedicated), VkMemoryRequirements(0u64, 0u64, 0));
    driver.requirements(device, address_of(input), address_of(output));
    let selected = select_memory_type(memory, output.requirements.types, request.properties,
        request.usage == 2 && (request.properties & 2) != 0);
    if (!selected.found) {
        driver.release.destroy_buffer(device, buffer, address());
        return BufferStart(0u64, size, no_range(), BufferFailure::MemoryType, i32(0), 0, 0u64, MemoryHeapInfo(0, 0, 0u64));
    }
    let kind = MemoryClass(selected.index, u32((request.usage & 0x20000) != 0), u32((request.properties & 2) != 0));
    let placement = choose_range(pool, device, output.requirements, dedicated.required != 0 ? buffer : 0u64,
        request.alignment, kind, driver);
    if (placement.failure != BufferFailure::None) {
        driver.release.destroy_buffer(device, buffer, address());
        let heap = placement.failure == BufferFailure::Allocate ? heap_info(memory, kind.index) : MemoryHeapInfo(0, 0, 0u64);
        return BufferStart(0u64, size, no_range(), placement.failure, placement.status,
            kind.index, placement.allocation_bytes, heap);
    }
    let range = placement.range;
    status = driver.bind(device, buffer, unsafe_position<Block>(range.block).memory, range.offset);
    if (status != 0) {
        release_buffer(pool, device, buffer, address_of(range), driver.release);
        return BufferStart(0u64, size, no_range(), BufferFailure::Bind, status, kind.index, placement.allocation_bytes, MemoryHeapInfo(0, 0, 0u64));
    }
    return BufferStart(buffer, size, range, BufferFailure::None, i32(0), kind.index, placement.allocation_bytes, MemoryHeapInfo(0, 0, 0u64));
}

extern "C" BufferMemoryInfo buffer_memory_info(address range, address memory) on cpu {
    let selected = unsafe_position<BufferRange>(range);
    let block = unsafe_position<Block>(selected.block);
    let kind = memory_type(memory, block.memory_type);
    return BufferMemoryInfo(block.memory, block.size, block.memory_type, kind.flags, kind.heap);
}

extern "C" address buffer_mapping(address range) on cpu {
    let selected = unsafe_position<BufferRange>(range);
    let mapped = unsafe_position<Block>(selected.block).mapped;
    return mapped == address() ? address() : byte_offset(mapped, selected.offset);
}

extern "C" u32 memory_heap_budget(address physical, cfn<void,address,address> query, address rows) on cpu
    requires nonzero(query) {
    VkMemoryBudgetProperties budget = VkMemoryBudgetProperties(1000237000, address(),
        array<u64,16>(0u64), array<u64,16>(0u64));
    let empty = VkPhysicalDeviceMemoryProperties(0, array<MemoryType,32>(MemoryType(0, 0)),
        0, array<VkMemoryHeap,16>(VkMemoryHeap(0u64, 0)));
    VkMemoryProperties2 properties = VkMemoryProperties2(1000059006, address_of(budget), empty);
    query(physical, address_of(properties));
    let count = properties.memory.heap_count;
    u32 index = 0;
    // The Vulkan driver provides one budget and one usage value per reported heap.
    while (index < count) {
        let offset = u64(index);
        let heap = unsafe_position<VkMemoryHeap>(byte_offset(address_of(properties.memory.heaps[0]),
            offset * size_of<VkMemoryHeap>()));
        let bytes = offset * size_of<u64>();
        let available = unsafe_position<u64>(byte_offset(address_of(budget.budget[0]), bytes));
        let used = unsafe_position<u64>(byte_offset(address_of(budget.usage[0]), bytes));
        let row = byte_offset(rows, offset * size_of<MemoryHeapBudgetRow>());
        unsafe_position<MemoryHeapBudgetRow>(row) =
            MemoryHeapBudgetRow(u32((heap.flags & 1) != 0), heap.size, available, used);
        index += 1;
    }
    return count;
}

extern "C" u64 buffer_device_address(address device, u64 buffer, cfn<u64,address,address> address_for)
    on cpu requires nonzero(address_for) {
    let info = VkBufferDeviceAddressInfo(1000244001, address(), buffer);
    return address_for(device, address_of(info));
}

extern "C" void release_buffer(address pool, address device, u64 buffer, address range, BufferRelease release)
    on cpu requires nonzero(release.destroy_buffer) requires nonzero(release.free_memory) requires nonzero(release.unmap) {
    release.destroy_buffer(device, buffer, address());
    release_range(pool, device, unsafe_position<BufferRange>(range), release);
}

struct VkBufferCopy {
    u64 src_offset;
    u64 dst_offset;
    u64 size;
};

extern "C" void copy_buffer_region(address commands,
    cfn<void,address,u64,u64,u32,address> copy_fn,
    u64 src, u64 dst, u64 src_offset, u64 dst_offset, u64 size) on cpu
    requires nonzero(copy_fn) {
    let region = VkBufferCopy(src_offset, dst_offset, size);
    copy_fn(commands, src, dst, 1, address_of(region));
}
