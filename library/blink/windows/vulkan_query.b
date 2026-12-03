module blink.windows.vulkan_query;

const u32 QueryPoolCreateInfoType = 11;
const u32 TimestampQueryType = 2;
const u32 ComputeShaderStage = 0x800;
const u32 QueryResult64Bit = 1;

struct QueryPoolCreateInfo {
    u32 structure_type;
    address next;
    u32 flags;
    u32 query_type;
    u32 count;
    u32 statistics;
};

extern "C" i32 begin_timestamp_queries(address owner, address device, address commands, u32 count,
    cfn<i32,address,address,address,address> create, cfn<void,address,u64,u32,u32> reset)
    on cpu requires nonzero(create) requires nonzero(reset) {
    let info = QueryPoolCreateInfo(QueryPoolCreateInfoType, address(), 0, TimestampQueryType, count, 0);
    u64 pool = 0u64;
    let status = create(device, address_of(info), address(), address_of(pool));
    if (status == i32(0)) {
        unsafe_position<TimestampQueries>(owner) = TimestampQueries(pool, count);
        reset(commands, pool, 0, count);
    }
    return status;
}

extern "C" void write_timestamp(address owner, address commands, u32 index,
    cfn<void,address,u32,u64,u32> record) on cpu requires nonzero(record) {
    record(commands, ComputeShaderStage, unsafe_position<TimestampQueries>(owner).pool, index);
}

extern "C" i32 read_timestamps(address owner, address device, address output,
    cfn<i32,address,u64,u32,u32,usize,address,u64,u32> results) on cpu requires nonzero(results) {
    let queries = unsafe_position<TimestampQueries>(owner);
    return results(device, queries.pool, 0, queries.count, u64(queries.count) * size_of<u64>(),
        output, size_of<u64>(), QueryResult64Bit);
}

extern "C" void release_timestamp_queries(address owner, address device,
    cfn<void,address,u64,address> destroy) on cpu requires nonzero(destroy) {
    let pool = unsafe_position<TimestampQueries>(owner).pool;
    if (pool != 0u64) {
        unsafe_position<TimestampQueries>(owner) = TimestampQueries(0u64, 0);
        destroy(device, pool, address());
    }
}

u64 timestamp_at(address stamps, u32 index) on cpu {
    return unsafe_position<u64>(unsafe_address(address_bits(stamps) + u64(index) * size_of<u64>()));
}

f64 duration_ms(u64 start, u64 end, u64 mask, f64 period_ns) on cpu {
    return f64((end - start) & mask) * period_ns / f64(1000000);
}

extern "C" f64 timestamp_milliseconds(address stamps, u32 count, u32 bits, f32 period_ns, address stages) on cpu {
    let mask = bits == 64 ? 18446744073709551615u64 : (1u64 << u64(bits)) - 1u64;
    let period = f64(period_ns);
    u32 index = 0;
    while (index < count / 2) {
        let start = timestamp_at(stamps, index * 2);
        let end = timestamp_at(stamps, index * 2 + 1);
        unsafe_position<f64>(unsafe_address(address_bits(stages) + u64(index) * size_of<f64>())) =
            duration_ms(start, end, mask, period);
        index += 1;
    }
    return duration_ms(timestamp_at(stamps, 0), timestamp_at(stamps, count - 1), mask, period);
}
