module codec.scalar_ranges;
import blink.windows.native_rows;

u32 conflict_width(u64 bits) on cpu {
    u64 value = bits;
    u32 width = 1;
    if (value >= 4294967296u64) { value = value >> 32u64; width += 32; }
    if (value >= 65536u64) { value = value >> 16u64; width += 16; }
    if (value >= 256u64) { value = value >> 8u64; width += 8; }
    if (value >= 16u64) { value = value >> 4u64; width += 4; }
    if (value >= 4u64) { value = value >> 2u64; width += 2; }
    if (value >= 2u64) { width += 1; }
    return width;
}

bool bits_intersect(BitRange range, BitPattern bits, u64 order_bias) on cpu {
    u64 fixed = (bits.value ^ order_bias) & bits.mask;
    u64 value = range.lower;
    while (value <= range.upper) {
        u64 conflict = (value ^ fixed) & bits.mask;
        if (conflict == 0u64) { return true; }
        u32 carry = conflict_width(conflict);
        u64 increment = (fixed & (1u64 << u64(carry - 1))) == 0u64 ? 1u64 : 0u64;
        // The search can move beyond the complete u64 domain. Only that
        // carry is needed; no wide value or enumerated machine values remain.
        if (carry == 64) {
            if (increment != 0u64) { return false; }
            value = fixed;
        } else {
            u64 high = (value >> u64(carry)) + increment;
            if ((high >> (64u64 - u64(carry))) != 0u64) { return false; }
            value = (high << u64(carry)) | fixed;
        }
    }
    return false;
}

bool implies_bits(read RangeQuery query) on cpu {
    u64 mask = query.required.mask;
    while (mask != 0u64) {
        u64 bit = mask & (0u64 - mask);
        mask = mask ^ bit;
        if ((query.known.mask & bit) != 0u64 && ((query.known.value ^ query.required.value) & bit) == 0u64) { continue; }
        u64 opposite = (query.known.value & ~bit) | ((query.required.value ^ bit) & bit);
        if (bits_intersect(query.range, BitPattern(query.known.mask | bit, opposite), query.order_bias)) { return false; }
    }
    return true;
}

bool covers_from(read RangeQuery query, address intervals, u64 start, u64 count,
    cfn<BitRange,address,u64> interval) on cpu requires nonzero(interval) {
    u64 cursor = query.range.lower;
    u64 index = start;
    while (index < count) {
        BitRange required = interval(intervals, index);
        if (cursor < required.lower) {
            u64 upper = min(query.range.upper, required.lower - 1u64);
            if (bits_intersect(BitRange(cursor, upper), query.known, query.order_bias)) { return false; }
        }
        // required.upper+1 is unnecessary once the current range ends here,
        // including MAX_U64; proceed directly to the same required-bit query.
        if (cursor > query.range.upper || required.upper >= query.range.upper) { return implies_bits(query); }
        cursor = max(cursor, required.upper + 1u64);
        index += 1u64;
    }
    if (bits_intersect(BitRange(cursor, query.range.upper), query.known, query.order_bias)) { return false; }
    return implies_bits(query);
}

extern "C" bool covers_range(read RangeQuery query, address intervals, u64 count,
    cfn<BitRange,address,u64> interval) on cpu requires nonzero(interval) {
    return covers_from(query, intervals, 0u64, count, interval);
}

extern "C" bool element_ranges_within(RangeInput actual, RangeInput allowed,
    u64 order_bias, BitPattern known, BitPattern required) on cpu
    requires nonzero(actual.get) requires nonzero(allowed.get) {
    u64 index = 0u64;
    u64 start = 0u64;
    u64 previous = 0u64;
    while (index < actual.count) {
        BitRange value = actual.get(actual.values, index);
        if (value.lower < previous) { start = 0u64; }
        previous = value.lower;
        while (start < allowed.count) {
            BitRange candidate = allowed.get(allowed.values, start);
            if (max(candidate.lower, candidate.upper) >= value.lower) { break; }
            start += 1u64;
        }
        RangeQuery query = RangeQuery(order_bias, value, known, required);
        if (!covers_from(query, allowed.values, start, allowed.count, allowed.get)) { return false; }
        index += 1u64;
    }
    return true;
}

bool range_set_less(BitRange a,BitRange b) on cpu {
    return a.lower<b.lower||(a.lower==b.lower&&a.upper<b.upper);
}
bool range_set_joined(BitRange a,BitRange b) on cpu {
    return b.lower<=a.upper||(a.upper!=18446744073709551615u64&&b.lower==a.upper+1u64);
}
RangeSetNext range_set_accept(RangeSetNext pending,BitRange value,address output,cfn<void,address,BitRange> push) on cpu
    requires nonzero(push) {
    if(pending.present==0){return RangeSetNext(value,1);}
    if(range_set_joined(pending.value,value)){
        u64 upper=value.upper>pending.value.upper?value.upper:pending.value.upper;
        return RangeSetNext(BitRange(pending.value.lower,upper),1);
    }
    push(output,pending.value);return RangeSetNext(value,1);
}

void sift_ranges(address values, u64 root, u64 count, cfn<BitRange,address,u64> get,
    cfn<void,address,u64,BitRange> set) on cpu requires nonzero(get) requires nonzero(set) {
    u64 current = root;
    while (current < count / 2u64) {
        u64 child = current + current + 1u64;
        if (child + 1u64 < count && range_set_less(get(values, child), get(values, child + 1u64))) {
            child += 1u64;
        }
        BitRange parent = get(values, current);
        BitRange value = get(values, child);
        if (!range_set_less(parent, value)) { return; }
        set(values, current, value);
        set(values, child, parent);
        current = child;
    }
}

void sort_ranges(address values, u64 count, cfn<BitRange,address,u64> get,
    cfn<void,address,u64,BitRange> set) on cpu requires nonzero(get) requires nonzero(set) {
    u64 root = count / 2u64;
    while (root != 0u64) {
        root -= 1u64;
        sift_ranges(values, root, count, get, set);
    }
    u64 end = count;
    while (end > 1u64) {
        end -= 1u64;
        BitRange first = get(values, 0u64);
        BitRange last = get(values, end);
        set(values, 0u64, last);
        set(values, end, first);
        sift_ranges(values, 0u64, end, get, set);
    }
}

address range_location(address values, u64 index) on cpu {
    return unsafe_address(address_bits(values) + index * size_of<BitRange>());
}

extern "C" BitRange read_range_buffer(address values, u64 index) on cpu {
    return unsafe_position<BitRange>(range_location(values, index));
}

extern "C" void write_range_buffer(address values, u64 index, BitRange value) on cpu {
    unsafe_position<BitRange>(range_location(values, index)) = value;
}

extern "C" void push_range_rows(address output, BitRange value) on cpu {
    Rows backing = unsafe_position<Rows>(output);
    if (!reserve_one(backing, size_of<BitRange>())) { abort_memory(); }
    unsafe_position<BitRange>(range_location(backing.data, backing.count)) = value;
    backing.count += 1u64;
    unsafe_position<Rows>(output) = backing;
}

extern "C" bool element_bit_ranges_within(address actual, u64 actual_count,
    address allowed, u64 allowed_count, u64 order_bias, BitPattern known, BitPattern required) on cpu {
    return element_ranges_within(
        RangeInput(actual, actual_count, c_function(read_range_buffer)),
        RangeInput(allowed, allowed_count, c_function(read_range_buffer)),
        order_bias, known, required
    );
}

extern "C" BitPattern intersect_bit_ranges(address left, u64 left_count,
    address right, u64 right_count, BitPattern left_bits, BitPattern right_bits, address output) on cpu {
    return intersect_element_ranges(
        RangeInput(left, left_count, c_function(read_range_buffer)),
        RangeInput(right, right_count, c_function(read_range_buffer)),
        left_bits, right_bits, output, c_function(push_range_rows)
    );
}

bool range_input_ordered(RangeInput input) on cpu requires nonzero(input.get) {
    if (input.count == 0u64) { return true; }
    BitRange previous = input.get(input.values, 0u64);
    u64 index = 1u64;
    while (index < input.count) {
        let current = input.get(input.values, index);
        if (range_set_less(current, previous)) { return false; }
        previous = current;
        index += 1u64;
    }
    return true;
}

address sort_range_input(RangeInput input) on cpu requires nonzero(input.get) {
    if (range_input_ordered(input)) { return address(); }
    let storage = alloc_bytes(input.count * size_of<BitRange>());
    u64 index = 0u64;
    while (index < input.count) {
        write_range_buffer(storage, index, input.get(input.values, index));
        index += 1u64;
    }
    sort_ranges(storage, input.count, c_function(read_range_buffer), c_function(write_range_buffer));
    return storage;
}

u64 intersect<const Mode:u32>(RangeInput left, RangeInput right,
    address output, cfn<void,address,BitRange> push) on cpu
    requires nonzero(left.get) requires nonzero(right.get) requires nonzero(push) {
    if (left.count == 0u64 || right.count == 0u64) { return 0u64; }
    u64 i = 0u64;
    u64 j = 0u64;
    BitRange a = left.get(left.values, i);
    BitRange b = right.get(right.values, j);
    RangeSetNext pending = RangeSetNext(BitRange(0u64, 0u64), 0);
    u64 count = 0u64;
    while (true) {
        u64 lower = max(a.lower, b.lower);
        u64 upper = min(a.upper, b.upper);
        if (lower <= upper) {
            if (Mode == 2) { return 1u64; }
            BitRange value = BitRange(lower, upper);
            if (Mode == 1) {
                pending = range_set_accept(pending, value, output, push);
            } else {
                push(output, value);
                count += 1u64;
            }
        }
        bool move_left = a.upper <= b.upper;
        bool move_right = b.upper <= a.upper;
        i += move_left ? 1u64 : 0u64;
        j += move_right ? 1u64 : 0u64;
        if (i == left.count || j == right.count) { break; }
        if (move_left) { a = left.get(left.values, i); }
        if (move_right) { b = right.get(right.values, j); }
    }
    if (Mode == 1 && pending.present != 0) { push(output, pending.value); }
    return count;
}

extern "C" u64 intersect_ranges(RangeInput left, RangeInput right,
    address output, cfn<void,address,BitRange> push) on cpu
    requires nonzero(left.get) requires nonzero(right.get) requires nonzero(push) {
    return intersect<0>(left, right, output, push);
}

extern "C" void ignore_intersection(address output, BitRange range) on cpu {}

bool ranges_overlap(RangeInput left, RangeInput right) on cpu
    requires nonzero(left.get) requires nonzero(right.get) {
    return intersect<2>(left, right, address(), c_function(ignore_intersection)) != 0u64;
}

extern "C" BitPattern intersect_element_ranges(RangeInput left, RangeInput right,
    BitPattern left_bits, BitPattern right_bits, address output, cfn<void,address,BitRange> push) on cpu
    requires nonzero(left.get) requires nonzero(right.get) requires nonzero(push) {
    let combined = BitPattern(left_bits.mask | right_bits.mask, left_bits.value | right_bits.value);
    let conflict = (left_bits.value ^ right_bits.value) & left_bits.mask & right_bits.mask;
    if (conflict != 0u64 || left.count == 0u64 || right.count == 0u64) { return combined; }
    let a = sort_range_input(left);
    let b = sort_range_input(right);
    let first = a == address() ? left : RangeInput(a, left.count, c_function(read_range_buffer));
    let second = b == address() ? right : RangeInput(b, right.count, c_function(read_range_buffer));
    intersect<1>(first, second, output, push);
    if (a != address()) { free_bytes(a); }
    if (b != address()) { free_bytes(b); }
    return combined;
}

struct SpanStarts { u64 origin; u64 step; u64 count; };

// Sum floor((base + i * step) / modulus) by exchanging the two axes.
u64 span_pair_floors(u64 count, u64 divisor, u64 stride, u64 offset) on cpu {
    u64 length = count;
    u64 modulus = divisor;
    u64 step = stride;
    u64 base = offset;
    u64 total = 0u64;
    while (modulus != 0u64) {
        total += (length * (length - 1u64) / 2u64) * (step / modulus) + length * (base / modulus);
        step %= modulus;
        base %= modulus;
        let limit = step * length + base;
        if (limit < modulus) { break; }
        length = limit / modulus;
        base = limit % modulus;
        let next = step;
        step = modulus;
        modulus = next;
    }
    return total;
}

u64 span_first_at(SpanStarts starts, u64 threshold) on cpu requires nonzero(starts.step) {
    if (threshold <= starts.origin) { return 0u64; }
    return (threshold - starts.origin - 1u64) / starts.step + 1u64;
}

// Count pairs where the right start is at or before the left start. Only
// the portion of the write that can reach a field row enters the quotient sum.
u64 span_pair_count(SpanStarts left, SpanStarts right) on cpu {
    let last = left.origin + (left.count - 1u64) * left.step;
    if (right.origin > last) { return 0u64; }
    u64 reachable = right.count;
    if (right.step != 0u64) {
        reachable = min(reachable - 1u64, (last - right.origin) / right.step) + 1u64;
    }
    if (left.step == 0u64) { return left.count * reachable; }

    let first = span_first_at(left, right.origin);
    if (right.step == 0u64) { return (left.count - first) * reachable; }
    let right_last = right.origin + (reachable - 1u64) * right.step;
    let full = span_first_at(left, right_last);
    let complete = (left.count - full) * reachable;
    if (first == full) { return complete; }

    let partial = full - first;
    let base = left.origin + first * left.step - right.origin;
    return complete + partial + span_pair_floors(partial, right.step, left.step, base);
}

extern "C" bool domain_write_intersects(DomainFieldSpans field, DomainWriteSpans write) on cpu {
    if (field.count == 0 || write.count == 0 || write.bytes == 0) { return false; }
    // With u32 field dimensions, even the last field byte fits in u64.
    let left = SpanStarts(u64(field.offset), u64(field.stride), u64(field.count));
    let right = SpanStarts(write.offset, write.stride, u64(write.count));
    let max_offset = ~0u64;
    // For overlap, right.start <= field.end - 1 and right.end > field.start.
    let eligible = span_pair_count(SpanStarts(left.origin + u64(field.bytes) - 1u64,
        left.step, left.count), right);
    if (eligible == 0u64) { return false; }
    if (right.origin > max_offset - u64(write.bytes)) { return true; }
    let finished = span_pair_count(left,
        SpanStarts(right.origin + u64(write.bytes), right.step, right.count));
    return eligible > finished;
}
