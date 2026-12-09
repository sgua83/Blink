module bootstrap.proof_range_storage;
import codec.scalar_ranges;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output, address input, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

address proof_range_address(address base, u64 bytes) on cpu {
    return unsafe_address(address_bits(base) + bytes);
}

extern "C" address proof_range_records(address storage) on cpu {
    if (unsafe_position<ProofRangeStorage>(storage).count <= 1u64) {
        return address_of(unsafe_position<ProofRangeStorage>(storage).payload);
    }
    return unsafe_address(unsafe_position<ProofRangeStorage>(storage).payload.upper);
}

extern "C" BitRange proof_range_record(address records, u64 index) on cpu {
    return unsafe_position<BitRange>(proof_range_address(records, index * size_of<BitRange>()));
}

extern "C" BitRange proof_range_side(address sides, u32 side, u64 index) on cpu {
    address records = unsafe_position<address>(proof_range_address(sides, u64(side) * size_of<address>()));
    return proof_range_record(records, index);
}

extern "C" BitRange proof_range_get(address storage, u64 index) on cpu {
    return proof_range_record(proof_range_records(storage), index);
}

extern "C" void proof_range_set(address storage, u64 index, BitRange value) on cpu {
    unsafe_position<BitRange>(proof_range_address(proof_range_records(storage),
        index * size_of<BitRange>())) = value;
}

extern "C" void proof_range_push(address storage, BitRange value) on cpu {
    ProofRangeStorage current = unsafe_position<ProofRangeStorage>(storage);
    u64 count = current.count;
    if (count == 0u64) {
        unsafe_position<ProofRangeStorage>(storage) = ProofRangeStorage(1u64, value);
        return;
    }

    u64 capacity = current.payload.lower;
    address records = unsafe_address(current.payload.upper);
    if (count == 1u64) {
        capacity = 4u64;
        records = HeapAlloc(GetProcessHeap(), 0, capacity * size_of<BitRange>());
        if (records == address()) { abort(); return; }
        unsafe_position<BitRange>(records) = current.payload;
    } else if (count == capacity) {
        u64 limit = 9223372036854775807u64 / size_of<BitRange>();
        if (count == limit) { abort(); return; }
        capacity = count + min(count, limit - count);
        records = HeapReAlloc(GetProcessHeap(), 0, records, capacity * size_of<BitRange>());
        if (records == address()) { abort(); return; }
    }
    unsafe_position<BitRange>(proof_range_address(records, count * size_of<BitRange>())) = value;
    unsafe_position<ProofRangeStorage>(storage) = ProofRangeStorage(count + 1u64, BitRange(capacity, address_bits(records)));
}

extern "C" void proof_range_push_ends(address storage, u64 lower, u64 upper) on cpu {
    proof_range_push(storage, BitRange(lower, upper));
}

extern "C" void proof_range_truncate(address storage, u64 count) on cpu {
    ProofRangeStorage current = unsafe_position<ProofRangeStorage>(storage);
    if (count >= current.count) { return; }
    if (count <= 1u64 && current.count > 1u64) {
        address records = unsafe_address(current.payload.upper);
        current.payload = count == 1u64 ? unsafe_position<BitRange>(records) : BitRange(0u64, 0u64);
        HeapFree(GetProcessHeap(), 0, records);
    }
    current.count = count;
    unsafe_position<ProofRangeStorage>(storage) = current;
}

extern "C" void proof_range_clone(address storage, address output) on cpu {
    ProofRangeStorage current = unsafe_position<ProofRangeStorage>(storage);
    if (current.count > 1u64) {
        u64 bytes = current.count * size_of<BitRange>();
        address copy = HeapAlloc(GetProcessHeap(), 0, bytes);
        if (copy == address()) { abort(); return; }
        RtlMoveMemory(copy, unsafe_address(current.payload.upper), bytes);
        current.payload = BitRange(current.count, address_bits(copy));
    }
    unsafe_position<ProofRangeStorage>(output) = current;
}

extern "C" void proof_range_drop(address storage) on cpu {
    proof_range_truncate(storage, 0u64);
}

extern "C" u64 proof_range_append(address storage, address source) on cpu {
    u64 count = unsafe_position<ProofRangeStorage>(source).count;
    address records = proof_range_records(source);
    u64 index = 0u64;
    while (index < count) {
        proof_range_push(storage, proof_range_record(records, index));
        index += 1u64;
    }
    return unsafe_position<ProofRangeStorage>(storage).count;
}

extern "C" void proof_range_collect(address input, cfn<RangeSetNext,address> pull, address storage) on cpu
    requires nonzero(pull) {
    while (true) {
        RangeSetNext next = pull(input);
        if (next.present == 0) { break; }
        proof_range_push(storage, next.value);
    }
    proof_range_finish(storage, unsafe_position<ProofRangeStorage>(storage).count);
}

extern "C" void proof_range_finish(address storage, u64 count) on cpu {
    proof_range_truncate(storage, range_set_normalize(storage, count));
}

u64 range_set_normalize(address output,u64 count) on cpu {
    u64 used=0u64;
    u64 range_index_0=0u64;while(range_index_0<count){
        BitRange value=proof_range_get(output,range_index_0);
        if(value.lower<=value.upper){proof_range_set(output,used,value);used+=1u64;}
    range_index_0+=1u64;}
    sort_ranges(output,used,c_function(proof_range_get),c_function(proof_range_set));
    if(used==0u64){return 0u64;}
    BitRange pending=proof_range_get(output,0u64);u64 result=0u64;
    u64 range_index_1=1u64;while(range_index_1<used){
        BitRange value=proof_range_get(output,range_index_1);
        if(range_set_joined(pending,value)){
            if(value.upper>pending.upper){pending.upper=value.upper;}
        }else{proof_range_set(output,result,pending);result+=1u64;pending=value;}
    range_index_1+=1u64;}
    proof_range_set(output,result,pending);return result+1u64;
}
extern "C" void range_set_sorted(address input,cfn<RangeSetNext,address> pull,address output) on cpu requires nonzero(pull) {
    RangeSetNext pending=RangeSetNext(BitRange(0u64,0u64),0);
    while(true){
        RangeSetNext value=pull(input);if(value.present==0){break;}
        pending=range_set_accept(pending,value.value,output,c_function(proof_range_push));
    }
    if(pending.present!=0){proof_range_push(output,pending.value);}
}
extern "C" void range_set_full(address output) on cpu {
    proof_range_push(output, BitRange(0u64, 18446744073709551615u64));
}
extern "C" void range_set_interval(address output,u64 lower,u64 upper) on cpu {
    if(lower<=upper){proof_range_push(output,BitRange(lower,upper));}
}

extern "C" ProofRangeSpan proof_range_span(address storage) on cpu {
    return ProofRangeSpan(proof_range_records(storage), unsafe_position<ProofRangeStorage>(storage).count);
}
