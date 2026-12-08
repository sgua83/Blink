module bootstrap.names;
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address rows) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";
extern "C" i32 memcmp(address left,address right,u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void RtlMoveMemory(address output,address input,u64 bytes) on cpu from "KERNEL32.dll";

address name_allocation(address rows) on cpu {
    return unsafe_address(address_bits(rows) - size_of<u64>());
}

address allocate_name_rows(u64 count,u64 text_bytes) on cpu {
    if (count == 0u64) { return address(); }
    let storage = HeapAlloc(GetProcessHeap(), 0, size_of<u64>() + count * size_of<NameBytes>() + text_bytes);
    if (storage == address()) { abort(); }
    unsafe_position<u64>(storage) = 1u64;
    return unsafe_address(address_bits(storage) + size_of<u64>());
}

extern "C" NameRows retain_name_rows(NameRows rows) on cpu {
    if (rows.data != address()) {
        atomic_add(unsafe_position<atomic<u64>>(name_allocation(rows.data)), 1u64, relaxed);
    }
    return rows;
}

extern "C" void release_name_rows(NameRows rows) on cpu {
    if (rows.data != address()) {
        let storage = name_allocation(rows.data);
        if (atomic_sub(unsafe_position<atomic<u64>>(storage), 1u64, acq_rel) == 1u64) {
            HeapFree(GetProcessHeap(), 0, storage);
        }
    }
}

NameRows own_name_text(NameRows rows,u64 slots) on cpu {
    u64 offset = slots * size_of<NameBytes>();
    u64 index = 0u64;
    while (index < rows.count) {
        let name = name_at(rows.data,index);
        let destination = unsafe_address(address_bits(rows.data) + offset);
        RtlMoveMemory(destination,name.bytes,name.length);
        unsafe_position<NameBytes>(row_at<NameBytes>(rows.data,index)) = NameBytes(destination,name.length);
        offset += name.length;
        index += 1u64;
    }
    return rows;
}

extern "C" NameRows copy_name_rows(address source,u64 count) on cpu {
    if (count == 0u64) { return NameRows(address(),0u64); }
    u64 bytes=0u64;
    u64 index=0u64;
    while (index<count) { bytes+=name_at(source,index).length;index+=1u64; }
    let rows=allocate_name_rows(count,bytes);
    RtlMoveMemory(rows,source,count*size_of<NameBytes>());
    return own_name_text(NameRows(rows,order_imports(rows,count)),count);
}


NameBytes empty() on cpu {return NameBytes(unsafe_address(0u64),0u64);}
u8 byte_at(NameBytes value,u64 at) on cpu {return unsafe_position<u8>(unsafe_address(address_bits(value.bytes)+at));}
extern "C" NameBytes name_at(address rows,u64 index) on cpu {return unsafe_position<NameBytes>(row_at<NameBytes>(rows,index));}
bool equal(NameBytes a,NameBytes b) on cpu {
    if(a.length!=b.length){return false;}
    if(a.bytes==b.bytes||a.length==0u64){return true;}
    return memcmp(a.bytes,b.bytes,a.length)==i32(0);
}
u64 qualification_separator(NameBytes name) on cpu {
    u64 at=1u64;
    while (at<name.length) {
        if (byte_at(name,at-1u64)==58 && byte_at(name,at)==58) { return at-1u64; }
        at+=1u64;
    }
    return name.length;
}
address row_at<T>(address rows, u64 index) on cpu {
    return unsafe_address(address_bits(rows) + index * size_of<T>());
}

void sift_rows<T>(address rows, u64 start, u64 count, address context,
    cfn<bool,address,address,address> less) on cpu requires nonzero(less) {
    T value = unsafe_position<T>(row_at<T>(rows, start));
    u64 root = start;
    while (root < count / 2u64) {
        u64 child = 2u64 * root + 1u64;
        if (child + 1u64 < count && less(row_at<T>(rows, child), row_at<T>(rows, child + 1u64), context)) {
            child += 1u64;
        }
        address next = row_at<T>(rows, child);
        if (!less(address_of(value), next, context)) { break; }
        unsafe_position<T>(row_at<T>(rows, root)) = unsafe_position<T>(next);
        root = child;
    }
    unsafe_position<T>(row_at<T>(rows, root)) = value;
}

void sort_rows<T>(address rows, u64 count, address context,
    cfn<bool,address,address,address> less) on cpu requires nonzero(less) {
    if (count <= 1u64) { return; }
    if (count <= 24u64) {
        u64 i = 1u64;
        while (i < count) {
            T value = unsafe_position<T>(row_at<T>(rows, i));
            u64 j = i;
            while (j > 0u64) {
                address prev = row_at<T>(rows, j - 1u64);
                if (!less(address_of(value), prev, context)) { break; }
                unsafe_position<T>(row_at<T>(rows, j)) = unsafe_position<T>(prev);
                j -= 1u64;
            }
            unsafe_position<T>(row_at<T>(rows, j)) = value;
            i += 1u64;
        }
        return;
    }
    u64 root = count / 2u64;
    while (root != 0u64) {
        root -= 1u64;
        sift_rows<T>(rows, root, count, context, less);
    }
    u64 end = count;
    while (end > 1u64) {
        end -= 1u64;
        address last = row_at<T>(rows, end);
        T first = unsafe_position<T>(rows);
        unsafe_position<T>(rows) = unsafe_position<T>(last);
        unsafe_position<T>(last) = first;
        sift_rows<T>(rows, 0u64, end, context, less);
    }
}

i32 compare_name(NameBytes left, NameBytes right) on cpu {
    u64 common = min(left.length, right.length);
    if (common != 0u64 && left.bytes != right.bytes) {
        i32 order = memcmp(left.bytes, right.bytes, common);
        if (order != i32(0)) { return order < i32(0) ? i32(-1) : i32(1); }
    }
    if (left.length < right.length) { return i32(-1); }
    if (left.length > right.length) { return i32(1); }
    return i32(0);
}

extern "C" bool name_before(address left, address right, address context) on cpu {
    return compare_name(unsafe_position<NameBytes>(left), unsafe_position<NameBytes>(right)) < i32(0);
}

extern "C" u64 order_imports(address names, u64 count) on cpu {
    sort_rows<NameBytes>(names, count, address(), c_function(name_before));

    u64 unique = 0u64;
    u64 at = 0u64;
    NameBytes previous = empty();
    while (at < count) {
        NameBytes name = name_at(names, at);
        if (unique == 0u64 || !equal(name, previous)) {
            unsafe_position<NameBytes>(row_at<NameBytes>(names, unique)) = name;
            previous = name;
            unique += 1u64;
        }
        at += 1u64;
    }
    return unique;
}

extern "C" i32 compare_pair(NamePair left, NamePair right) on cpu {
    i32 first = compare_name(left.first, right.first);
    return first != 0 ? first : compare_name(left.second, right.second);
}

extern "C" bool pair_before(address left, address right, address context) on cpu {
    return compare_pair(unsafe_position<NamePair>(left), unsafe_position<NamePair>(right)) < i32(0);
}

extern "C" u64 order_name_pairs(address pairs, u64 count) on cpu {
    sort_rows<NamePair>(pairs, count, address(), c_function(pair_before));
    u64 unique = 0u64;
    u64 index = 0u64;
    NamePair previous = NamePair(empty(), empty());
    while (index < count) {
        NamePair pair = unsafe_position<NamePair>(row_at<NamePair>(pairs, index));
        if (unique == 0u64 || compare_pair(previous, pair) != 0) {
            unsafe_position<NamePair>(row_at<NamePair>(pairs, unique)) = pair;
            previous = pair;
            unique += 1u64;
        }
        index += 1u64;
    }
    return unique;
}

extern "C" void pair_functions(address names, u64 declarations, u64 implementations, address output) on cpu {
    u64 count = declarations + implementations;
    sort_rows<FunctionName>(names, count, address(), c_function(name_before));
    u64 first = 0u64;
    while (first < count) {
        FunctionName initial = unsafe_position<FunctionName>(row_at<FunctionName>(names, first));
        u64 end = first;
        u64 earliest = count;
        u64 declaration = declarations;
        while (end < count) {
            FunctionName current = unsafe_position<FunctionName>(row_at<FunctionName>(names, end));
            if (!equal(initial.name, current.name)) { break; }
            if (current.ordinal < declarations) {
                if (current.ordinal < declaration) { declaration = current.ordinal; }
            } else if (current.ordinal < earliest) {
                earliest = current.ordinal;
            }
            end += 1u64;
        }
        u64 at = first;
        while (at < end) {
            u64 ordinal = unsafe_position<FunctionName>(row_at<FunctionName>(names, at)).ordinal;
            u64 result = declaration;
            if (ordinal < declarations) { result = earliest - declarations; }
            unsafe_position<u64>(row_at<u64>(output, ordinal)) = result;
            at += 1u64;
        }
        first = end;
    }
}

bool local_module_name(address local, u64 count, NameBytes name) on cpu {
    u64 first = 0u64;
    u64 last = count;
    while (first < last) {
        u64 middle = first + (last - first) / 2u64;
        i32 order = compare_name(name_at(local, middle), name);
        if (order == 0) { return true; }
        if (order < 0) { first = middle + 1u64; }
        else { last = middle; }
    }
    return false;
}

extern "C" void collect_external_module_names(address local, u64 local_count,
    address references, cfn<NameBytes,address> next, address external,
    cfn<void,address,NameBytes> push) on cpu requires nonzero(next) requires nonzero(push) {
    NameBytes name = next(references);
    while (address_bits(name.bytes) != 0u64) {
        if (!local_module_name(local, local_count, name)) { push(external, name); }
        name = next(references);
    }
}

extern "C" void write_domain_symbol(NameBytes name,u32 cpu,NameOutput output) on cpu
    requires nonzero(output.append) {
    output.append(output.context,name.bytes,name.length);
    if (cpu != 0) {
        array<u8,10> suffix = "#domaincpu";
        output.append(output.context,address_of(suffix[0]),10u64);
    } else {
        array<u8,10> suffix = "#domaingpu";
        output.append(output.context,address_of(suffix[0]),10u64);
    }
}
