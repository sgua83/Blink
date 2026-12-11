module bootstrap.build_graph;
import blink.windows.memory;
import bootstrap.build_schedule;
import bootstrap.build_digest;
import bootstrap.names;
import bootstrap.ordered_tree;
import blink.windows.path_core;


extern "C" BuiltArtifact build_artifact(address context,u32 replace,ArtifactProduction host) on cpu
    requires nonzero(host.cached) requires nonzero(host.generate) {
    if (replace != 0) {
        let cached = host.cached(context);
        if (cached == ArtifactReuse::Failed) { return BuiltArtifact::Failed; }
        if (cached == ArtifactReuse::Retain) { return BuiltArtifact::Reused; }
    }
    return host.generate(context) != 0 ? BuiltArtifact::Fresh : BuiltArtifact::Failed;
}

const u64 OUT_OF_RANGE = 1u64;
const u64 DEPENDENCY_CYCLE = 2u64;
const u64 ENTRY_PROVIDER = 3u64;
const u64 DESTINATION_NAME = 4u64;
const u64 DESTINATION_CONFLICT = 5u64;
const u64 SYSTEM_ERROR = 6u64;
const u64 PATH_NUL = 7u64;
const u64 EMPTY_PATH = 8u64;
const u64 ERROR_NOT_ENOUGH_MEMORY = 8u64;

enum DestinationKind : u32 { Available=0; MissingName=1; Conflict=2; SystemError=3; };
struct DestinationRegistration {
    DestinationKind kind;
    u32 status;
    u64 first;
    u32 exists;
};
struct DestinationEntry { UnitSpan directory; UnitSpan name; u32 case_sensitive; u64 unit; };

address offset(address data,u64 bytes) on cpu {
    return unsafe_address(address_bits(data)+bytes);
}
u64 word(address data,u64 index) on cpu {
    return unsafe_position<u64>(offset(data,index*8u64));
}
void put_word(address data,u64 index,u64 value) on cpu {
    unsafe_position<u64>(offset(data,index*8u64))=value;
}

struct ByteArena { address data; u64 count; u64 capacity; };
struct ByteSpan { u64 off; u64 len; };

bool arena_reserve(inout ByteArena buf, handle heap, u64 extra) on cpu {
    if (extra > 0xffffffffffffffffu64 - buf.count) { return false; }
    u64 needed = buf.count + extra;
    if (needed <= buf.capacity) { return true; }
    u64 cap = buf.capacity == 0u64 ? 512u64 : buf.capacity;
    while (cap < needed) {
        if (cap > 0x7fffffffffffffffu64) { return false; }
        cap = cap * 2u64;
    }
    address next = buf.data == address()
        ? HeapAlloc(heap, 0, cap)
        : HeapReAlloc(heap, 0, buf.data, cap);
    if (next == address()) { return false; }
    buf.data = next;
    buf.capacity = cap;
    return true;
}

bool arena_push_bytes(inout ByteArena buf, handle heap, address src, u64 len) on cpu {
    if (len == 0u64) { return true; }
    if (!arena_reserve(buf, heap, len)) { return false; }
    RtlMoveMemory(offset(buf.data, buf.count), src, len);
    buf.count += len;
    return true;
}

bool arena_push_byte(inout ByteArena buf, handle heap, u8 value) on cpu {
    if (!arena_reserve(buf, heap, 1u64)) { return false; }
    unsafe_position<u8>(offset(buf.data, buf.count)) = value;
    buf.count += 1u64;
    return true;
}

bool arena_push_u64(inout ByteArena buf, handle heap, u64 value) on cpu {
    array<u8,24> digits = array<u8,24>(u8(0));
    u32 pos = 24;
    u64 v = value;
    if (v == 0u64) {
        pos = 23;
        digits[23] = u8(48);
    } else {
        while (v != 0u64 && pos > 0) {
            pos -= 1;
            if (pos < 24) {
                digits[pos] = u8(48u64 + (v % 10u64));
            }
            v = v / 10u64;
        }
    }
    return arena_push_bytes(buf, heap, offset(address_of(digits[0]), u64(pos)), u64(24 - pos));
}

// Decodes WTF-8 bytes into a newly heap-allocated NUL-terminated UTF-16 buffer.
// Sets has_nul=1 on embedded NUL; returns address() on error or OOM.
struct DecodedUtf16 { address data; u64 units; u32 status; };
const u32 DECODE_OK = 0;
const u32 DECODE_NUL = 1;
const u32 DECODE_OOM = 2;

DecodedUtf16 decode_wtf8_to_utf16(NameBytes src, handle heap) on cpu {
    address out = HeapAlloc(heap, 0, (src.length + 1u64) * 2u64);
    if (out == address()) { return DecodedUtf16(address(), 0u64, DECODE_OOM); }
    u64 i = 0u64;
    u64 n = 0u64;
    while (i < src.length) {
        u32 b0 = u32(unsafe_position<u8>(offset(src.bytes, i)));
        if (b0 == 0) {
            HeapFree(heap, 0, out);
            return DecodedUtf16(address(), 0u64, DECODE_NUL);
        }
        if (b0 < 128) {
            unsafe_position<u16>(offset(out, n * 2u64)) = u16(b0);
            n += 1u64;
            i += 1u64;
        } else if ((b0 & 224) == 192 && i + 1u64 < src.length) {
            u32 b1 = u32(unsafe_position<u8>(offset(src.bytes, i + 1u64)));
            u32 cp = ((b0 & 31) << 6) | (b1 & 63);
            unsafe_position<u16>(offset(out, n * 2u64)) = u16(cp);
            n += 1u64;
            i += 2u64;
        } else if ((b0 & 240) == 224 && i + 2u64 < src.length) {
            u32 b1 = u32(unsafe_position<u8>(offset(src.bytes, i + 1u64)));
            u32 b2 = u32(unsafe_position<u8>(offset(src.bytes, i + 2u64)));
            u32 cp = ((b0 & 15) << 12) | ((b1 & 63) << 6) | (b2 & 63);
            unsafe_position<u16>(offset(out, n * 2u64)) = u16(cp);
            n += 1u64;
            i += 3u64;
        } else if ((b0 & 248) == 240 && i + 3u64 < src.length) {
            u32 b1 = u32(unsafe_position<u8>(offset(src.bytes, i + 1u64)));
            u32 b2 = u32(unsafe_position<u8>(offset(src.bytes, i + 2u64)));
            u32 b3 = u32(unsafe_position<u8>(offset(src.bytes, i + 3u64)));
            u32 cp = ((b0 & 7) << 18) | ((b1 & 63) << 12) | ((b2 & 63) << 6) | (b3 & 63);
            u32 v = cp - 65536;
            unsafe_position<u16>(offset(out, n * 2u64)) = u16(55296 | (v >> 10));
            unsafe_position<u16>(offset(out, (n + 1u64) * 2u64)) = u16(56320 | (v & 1023));
            n += 2u64;
            i += 4u64;
        } else {
            unsafe_position<u16>(offset(out, n * 2u64)) = u16(65533);
            n += 1u64;
            i += 1u64;
        }
    }
    unsafe_position<u16>(offset(out, n * 2u64)) = u16(0);
    return DecodedUtf16(out, n, DECODE_OK);
}

bool append_utf16_as_wtf8(inout ByteArena buf, handle heap, address units_ptr, u64 units_len, bool lossy, write ByteSpan out_span) on cpu {
    u64 start = buf.count;
    if (!arena_reserve(buf, heap, units_len * 3u64)) {
        out_span = ByteSpan(start, 0u64);
        return false;
    }
    u64 i = 0u64;
    while (i < units_len) {
        u32 u = u32(unsafe_position<u16>(offset(units_ptr, i * 2u64)));
        if (u < 128) {
            unsafe_position<u8>(offset(buf.data, buf.count)) = u8(u);
            buf.count += 1u64;
            i += 1u64;
        } else if (u < 2048) {
            unsafe_position<u8>(offset(buf.data, buf.count)) = u8(192 | (u >> 6));
            unsafe_position<u8>(offset(buf.data, buf.count + 1u64)) = u8(128 | (u & 63));
            buf.count += 2u64;
            i += 1u64;
        } else if (u >= 55296 && u <= 56319 && i + 1u64 < units_len) {
            u32 u2 = u32(unsafe_position<u16>(offset(units_ptr, (i + 1u64) * 2u64)));
            if (u2 >= 56320 && u2 <= 57343) {
                u32 cp = 65536 + ((u - 55296) << 10) + (u2 - 56320);
                unsafe_position<u8>(offset(buf.data, buf.count)) = u8(240 | (cp >> 18));
                unsafe_position<u8>(offset(buf.data, buf.count + 1u64)) = u8(128 | ((cp >> 12) & 63));
                unsafe_position<u8>(offset(buf.data, buf.count + 2u64)) = u8(128 | ((cp >> 6) & 63));
                unsafe_position<u8>(offset(buf.data, buf.count + 3u64)) = u8(128 | (cp & 63));
                buf.count += 4u64;
                i += 2u64;
            } else {
                u32 code = lossy ? 65533 : u;
                unsafe_position<u8>(offset(buf.data, buf.count)) = u8(224 | (code >> 12));
                unsafe_position<u8>(offset(buf.data, buf.count + 1u64)) = u8(128 | ((code >> 6) & 63));
                unsafe_position<u8>(offset(buf.data, buf.count + 2u64)) = u8(128 | (code & 63));
                buf.count += 3u64;
                i += 1u64;
            }
        } else if (u >= 55296 && u <= 57343) {
            u32 code = lossy ? 65533 : u;
            unsafe_position<u8>(offset(buf.data, buf.count)) = u8(224 | (code >> 12));
            unsafe_position<u8>(offset(buf.data, buf.count + 1u64)) = u8(128 | ((code >> 6) & 63));
            unsafe_position<u8>(offset(buf.data, buf.count + 2u64)) = u8(128 | (code & 63));
            buf.count += 3u64;
            i += 1u64;
        } else {
            unsafe_position<u8>(offset(buf.data, buf.count)) = u8(224 | (u >> 12));
            unsafe_position<u8>(offset(buf.data, buf.count + 1u64)) = u8(128 | ((u >> 6) & 63));
            unsafe_position<u8>(offset(buf.data, buf.count + 2u64)) = u8(128 | (u & 63));
            buf.count += 3u64;
            i += 1u64;
        }
    }
    out_span = ByteSpan(start, buf.count - start);
    return true;
}

bool append_wtf8_lossy(inout ByteArena buf, handle heap, NameBytes src) on cpu {
    u64 i = 0u64;
    while (i < src.length) {
        u32 b0 = u32(unsafe_position<u8>(offset(src.bytes, i)));
        if (b0 < 128) {
            if (!arena_push_byte(buf, heap, u8(b0))) { return false; }
            i += 1u64;
        } else if ((b0 & 224) == 192 && i + 1u64 < src.length) {
            if (!arena_push_bytes(buf, heap, offset(src.bytes, i), 2u64)) { return false; }
            i += 2u64;
        } else if ((b0 & 240) == 224 && i + 2u64 < src.length) {
            u32 b1 = u32(unsafe_position<u8>(offset(src.bytes, i + 1u64)));
            u32 b2 = u32(unsafe_position<u8>(offset(src.bytes, i + 2u64)));
            u32 cp = ((b0 & 15) << 12) | ((b1 & 63) << 6) | (b2 & 63);
            if (cp >= 55296 && cp <= 57343) {
                array<u8,3> repl = array<u8,3>(u8(239), u8(191), u8(189));
                if (!arena_push_bytes(buf, heap, address_of(repl[0]), 3u64)) { return false; }
            } else {
                if (!arena_push_bytes(buf, heap, offset(src.bytes, i), 3u64)) { return false; }
            }
            i += 3u64;
        } else if ((b0 & 248) == 240 && i + 3u64 < src.length) {
            if (!arena_push_bytes(buf, heap, offset(src.bytes, i), 4u64)) { return false; }
            i += 4u64;
        } else {
            array<u8,3> repl = array<u8,3>(u8(239), u8(191), u8(189));
            if (!arena_push_bytes(buf, heap, address_of(repl[0]), 3u64)) { return false; }
            i += 1u64;
        }
    }
    return true;
}

u16 hex_nibble_u16(u32 v) on cpu {
    return u16(v < 10 ? 48 + v : 87 + v);
}

void write_entry_image_u16(NameBytes source, NameBytes root, NameBytes entry, NameBytes target, address out69) on cpu {
    DigestState state = sha256_start();
    digest_field(state, DigestField(source.bytes, source.length));
    digest_field(state, DigestField(root.bytes, root.length));
    digest_field(state, DigestField(entry.bytes, entry.length));
    digest_field(state, DigestField(target.bytes, target.length));
    array<u8,32> digest = array<u8,32>(u8(0));
    sha256_finish(state, address_of(digest[0]));
    u32 i = 0;
    while (i < 32) {
        u32 b = u32(digest[i]);
        unsafe_position<u16>(offset(out69, (u64(i) * 2u64) * 2u64)) = hex_nibble_u16(b >> 4);
        unsafe_position<u16>(offset(out69, (u64(i) * 2u64 + 1u64) * 2u64)) = hex_nibble_u16(b & 15);
        i += 1;
    }
    unsafe_position<u16>(offset(out69, 64u64 * 2u64)) = u16(46);
    unsafe_position<u16>(offset(out69, 65u64 * 2u64)) = u16(98);
    unsafe_position<u16>(offset(out69, 66u64 * 2u64)) = u16(108);
    unsafe_position<u16>(offset(out69, 67u64 * 2u64)) = u16(98);
    unsafe_position<u16>(offset(out69, 68u64 * 2u64)) = u16(105);
}

u64 destination_stride() on cpu {
    return size_of<OrderedNode>()+size_of<DestinationEntry>();
}

extern "C" i32 order_destination(address key,address entry) on cpu {
    DestinationEntry left=unsafe_position<DestinationEntry>(key);
    DestinationEntry right=unsafe_position<DestinationEntry>(entry);
    i32 directory=output_name_order(left.directory,right.directory,1);
    if (directory!=i32(0)) { return directory; }
    if (left.case_sensitive!=right.case_sensitive) {
        return left.case_sensitive<right.case_sensitive ? i32(-1) : i32(1);
    }
    return output_name_order(left.name,right.name,left.case_sensitive);
}

DestinationRegistration register_destination(address owner,address path,u64 units,u64 unit) on cpu {
    array<u16,512> file=array<u16,512>(u16(0));
    array<u16,512> directory=array<u16,512>(u16(0));
    OutputDestination selected=output_destination(path,units,address_of(file[0]),address_of(directory[0]),512);
    if (selected.directory.status!=0) {
        return DestinationRegistration(DestinationKind::SystemError,selected.directory.status,0u64,0);
    }
    if (selected.name.units==0u64) {
        return DestinationRegistration(DestinationKind::MissingName,0,0u64,0);
    }
    DestinationEntry key=DestinationEntry(UnitSpan(selected.directory.name,selected.directory.units),
        UnitSpan(selected.name.name,selected.name.units),selected.case_sensitive,unit);
    u64 stride=destination_stride();
    OrderedPlace place=ordered_tree_seek(owner,stride,address_of(key),c_function(order_destination));
    DestinationRegistration result;
    if (place.entry!=address()) {
        result=DestinationRegistration(DestinationKind::Conflict,0,unsafe_position<DestinationEntry>(place.entry).unit,0);
    } else {
        u64 directory_bytes=key.directory.length*2u64;
        u64 name_bytes=key.name.length*2u64;
        address bytes=HeapAlloc(GetProcessHeap(),0,directory_bytes+name_bytes);
        if (bytes==address()) {
            result=DestinationRegistration(DestinationKind::SystemError,u32(ERROR_NOT_ENOUGH_MEMORY),0u64,0);
        } else {
            address suffix=unsafe_address(address_bits(bytes)+directory_bytes);
            RtlMoveMemory(bytes,key.directory.data,directory_bytes);
            RtlMoveMemory(suffix,key.name.data,name_bytes);
            key.directory.data=bytes;
            key.name.data=suffix;
            address slot=ordered_tree_insert_slot(owner,stride,place.parent,place.order);
            unsafe_position<DestinationEntry>(slot)=key;
            result=DestinationRegistration(DestinationKind::Available,0,0u64,selected.exists);
        }
    }
    release_native_path(selected.name);
    release_native_path(selected.directory);
    return result;
}

void release_destinations(address owner) on cpu {
    u64 stride=destination_stride();
    FactCursor cursor=ordered_tree_cursor(owner,stride);
    address entry=ordered_tree_step(owner,stride,address_of(cursor),0);
    while (entry!=address()) {
        HeapFree(GetProcessHeap(),0,unsafe_position<DestinationEntry>(entry).directory.data);
        entry=ordered_tree_step(owner,stride,address_of(cursor),0);
    }
    fact_tree_clear(owner);
}

bool entry_kind(GraphUnitKind kind) on cpu {
    return kind==GraphUnitKind::Entry || kind==GraphUnitKind::LinkedEntry;
}

bool separate_preparation(GraphUnitKind kind) on cpu {
    return kind==GraphUnitKind::Module || kind==GraphUnitKind::LinkedEntry;
}

struct GraphRange { u64 start; u64 count; };
struct GraphSource { address rows; u64 row_count; address edges; u64 edge_count; };
struct GraphStorage { address providers; address captures; address contracts; address interfaces; address queue; };
struct PreparedSpan { ByteSpan path; ByteSpan root; ByteSpan artifact; u32 replace_existing; u32 reserved; GraphUnitKind kind; };
struct PreparedUnit { NameBytes path; NameBytes root; NameBytes artifact; u32 replace_existing; u32 reserved; GraphUnitKind kind; };
struct GraphPlan {
    address ids; u64 count; GraphStorage storage;
    address arena_data;
    address prepared_units;
    address capture_tasks;
    address capture_providers;
    u64 units; u64 jobs; u64 entries; u64 externals;
};
struct GraphUnit { GraphRange dependencies; GraphUnitKind kind; };
struct GraphInput { address units; address edges; u64 count; };
struct GraphShape { u64 external_edges; u64 entries; };
struct Visit { u64 unit; u64 next; };
struct Scratch { address states; address order; address visits; address seen; };
struct Providers { address ids; u64 count; u64 capacity; };
struct PlanStatus { u64 status; u64 unit; };

GraphUnit unit_at(GraphInput input,u64 index) on cpu {
    return unsafe_position<GraphUnit>(offset(input.units,index*size_of<GraphUnit>()));
}
GraphEdge edge_at(GraphInput input,u64 index) on cpu {
    return unsafe_position<GraphEdge>(offset(input.edges,index*size_of<GraphEdge>()));
}
void put_edge(GraphInput input,u64 index,GraphEdge edge) on cpu {
    unsafe_position<GraphEdge>(offset(input.edges,index*size_of<GraphEdge>()))=edge;
}
GraphRange range_at(address rows,u64 index) on cpu {
    return unsafe_position<GraphRange>(offset(rows,index*size_of<GraphRange>()));
}
void put_range(address rows,u64 index,GraphRange range) on cpu {
    unsafe_position<GraphRange>(offset(rows,index*size_of<GraphRange>()))=range;
}
struct EntryKey { NameBytes path; NameBytes root; GraphRange providers; u64 unit; };
EntryKey entry_key(address entries,u64 index) on cpu {
    return unsafe_position<EntryKey>(offset(entries,index*size_of<EntryKey>()));
}
i32 compare_entries(EntryKey first,EntryKey second,address ids) on cpu {
    i32 path=compare_name(first.path,second.path);
    if (path!=i32(0)) { return path; }
    i32 root=compare_name(first.root,second.root);
    if (root!=i32(0)) { return root; }
    if (first.providers.count!=second.providers.count) {
        return first.providers.count<second.providers.count ? i32(-1) : i32(1);
    }
    u64 index=0u64;
    while (index<first.providers.count) {
        u64 left=word(ids,first.providers.start+index);
        u64 right=word(ids,second.providers.start+index);
        if (left!=right) { return left<right ? i32(-1) : i32(1); }
        index+=1u64;
    }
    return i32(0);
}
struct EntryOrder { address entries; address ids; };
extern "C" bool entry_before(address left,address right,address context) on cpu {
    EntryOrder input=unsafe_position<EntryOrder>(context);
    EntryKey first=entry_key(input.entries,word(left,0u64));
    EntryKey second=entry_key(input.entries,word(right,0u64));
    i32 order=compare_entries(first,second,input.ids);
    return order==i32(0) ? first.unit<second.unit : order<i32(0);
}

void capture_owners(GraphPlan graph,address entries) on cpu {
    address indices=graph.storage.captures;
    u64 index=0u64;
    while (index<graph.units) { put_word(indices,index,graph.units); index+=1u64; }
    address order=offset(entries,graph.entries*size_of<EntryKey>());
    u64 unit=0u64;
    u64 at=0u64;
    while (unit<graph.units && at<graph.entries) {
        PreparedUnit pu=unsafe_position<PreparedUnit>(offset(graph.prepared_units,unit*size_of<PreparedUnit>()));
        if (entry_kind(pu.kind)) {
            address row=offset(entries,at*size_of<EntryKey>());
            unsafe_position<EntryKey>(row)=EntryKey(pu.path,pu.root,range_at(graph.storage.providers,unit),unit);
            put_word(order,at,at);
            at+=1u64;
        }
        unit+=1u64;
    }
    EntryOrder input=EntryOrder(entries,graph.ids);
    sort_rows<u64>(order,graph.entries,address_of(input),c_function(entry_before));
    u64 first=0u64;
    while (first<graph.entries) {
        EntryKey owner=entry_key(entries,word(order,first));
        u64 end=first+1u64;
        while (end<graph.entries) {
            EntryKey member=entry_key(entries,word(order,end));
            if (compare_entries(owner,member,graph.ids)!=i32(0)) { break; }
            put_word(indices,member.unit,owner.unit);
            end+=1u64;
        }
        if (end>first+1u64) { put_word(indices,owner.unit,owner.unit); }
        first=end;
    }
}

struct ProviderName { NameBytes name; u64 input; };

extern "C" bool capture_provider_before(address left,address right,address context) on cpu {
    ProviderName first=unsafe_position<ProviderName>(left);
    ProviderName second=unsafe_position<ProviderName>(right);
    i32 order=compare_name(first.name,second.name);
    return order==i32(0) ? first.input<second.input : order<i32(0);
}

void fill_unit_providers(GraphPlan graph,address provider_names,GraphRange providers,address dest) on cpu {
    u64 at=0u64;
    while (at<providers.count) {
        u64 input=providers.start+at;
        u64 id=word(graph.ids,input);
        NameBytes name=unsafe_position<NameBytes>(offset(provider_names,id*size_of<NameBytes>()));
        unsafe_position<ProviderName>(offset(dest,at*size_of<ProviderName>()))=ProviderName(name,input);
        at+=1u64;
    }
    if (providers.count>1u64) {
        sort_rows<array<u64,3>>(dest,providers.count,address(),c_function(capture_provider_before));
    }
}

extern "C" CaptureTasks plan_captures(address plan,address provider_names) on cpu {
    GraphPlan graph=unsafe_position<GraphPlan>(plan);
    handle heap=GetProcessHeap();
    if (graph.capture_tasks!=address()) { HeapFree(heap,0,graph.capture_tasks); graph.capture_tasks=address(); }
    if (graph.capture_providers!=address()) { HeapFree(heap,0,graph.capture_providers); graph.capture_providers=address(); }
    address indices=graph.storage.captures;
    bool grouped=graph.entries>1u64;
    if (grouped) {
        address entries=HeapAlloc(heap,0,graph.entries*(size_of<EntryKey>()+8u64));
        if (address_bits(entries)==0u64) {
            unsafe_position<GraphPlan>(plan)=graph;
            return CaptureTasks(address(),0u64,i32(ERROR_NOT_ENOUGH_MEMORY));
        }
        capture_owners(graph,entries);
        HeapFree(heap,0,entries);
    }
    u64 task_count=0u64;
    u64 total_providers=0u64;
    u64 unit=0u64;
    while (unit<graph.units) {
        u64 source_unit=grouped ? word(indices,unit) : graph.units;
        if (!(source_unit<unit)) {
            task_count+=1u64;
            total_providers+=range_at(graph.storage.providers,unit).count;
        }
        unit+=1u64;
    }
    address tasks=task_count==0u64 ? address() : HeapAlloc(heap,0,task_count*size_of<CaptureTask>());
    if (task_count!=0u64 && tasks==address()) {
        unsafe_position<GraphPlan>(plan)=graph;
        return CaptureTasks(address(),0u64,i32(ERROR_NOT_ENOUGH_MEMORY));
    }
    address rows=total_providers==0u64 ? address() : HeapAlloc(heap,0,total_providers*size_of<ProviderName>());
    if (total_providers!=0u64 && rows==address()) {
        if (tasks!=address()) { HeapFree(heap,0,tasks); }
        unsafe_position<GraphPlan>(plan)=graph;
        return CaptureTasks(address(),0u64,i32(ERROR_NOT_ENOUGH_MEMORY));
    }
    // The earliest original unit fills its snapshot index before borrowers.
    u64 task_cursor=0u64;
    u64 row_cursor=0u64;
    unit=0u64;
    while (unit<graph.units) {
        u64 source_unit=grouped ? word(indices,unit) : graph.units;
        if (source_unit<unit) {
            put_word(indices,unit,word(indices,source_unit));
        } else {
            GraphRange providers=range_at(graph.storage.providers,unit);
            address row_ptr=address();
            if (providers.count!=0u64) {
                row_ptr=offset(rows,row_cursor*size_of<ProviderName>());
                fill_unit_providers(graph,provider_names,providers,row_ptr);
            }
            unsafe_position<CaptureTask>(offset(tasks,task_cursor*size_of<CaptureTask>()))=
                CaptureTask(unit,GraphProviderNames(row_ptr,providers.count,graph.ids),u32(source_unit==unit));
            put_word(indices,unit,task_cursor);
            row_cursor+=providers.count;
            task_cursor+=1u64;
        }
        unit+=1u64;
    }
    graph.capture_tasks=tasks;
    graph.capture_providers=rows;
    unsafe_position<GraphPlan>(plan)=graph;
    return CaptureTasks(tasks,task_count,i32(0));
}

Visit visit_at(address visits,u64 index) on cpu {
    return unsafe_position<Visit>(offset(visits,index*size_of<Visit>()));
}
void put_visit(address visits,u64 index,Visit visit) on cpu {
    unsafe_position<Visit>(offset(visits,index*size_of<Visit>()))=visit;
}

GraphPlanHandle fail_system(u64 os_code) on cpu {
    return GraphPlanHandle(address(),address(),0u64,0u64,0u64,SYSTEM_ERROR,os_code,address(),0u64);
}

GraphPlanHandle fail_message(u64 status, ByteArena msg, handle heap) on cpu {
    if (msg.data == address() && msg.count != 0u64) { return fail_system(ERROR_NOT_ENOUGH_MEMORY); }
    return GraphPlanHandle(address(),address(),0u64,0u64,0u64,status,0u64,msg.data,msg.count);
}

GraphPlanHandle fail_literal(u64 status, address text, u64 len, handle heap) on cpu {
    ByteArena msg = ByteArena(address(), 0u64, 0u64);
    if (!arena_push_bytes(msg, heap, text, len)) {
        if (msg.data != address()) { HeapFree(heap, 0, msg.data); }
        return fail_system(ERROR_NOT_ENOUGH_MEMORY);
    }
    return fail_message(status, msg, heap);
}

GraphPlanHandle fail_order(PlanStatus order, address raw_units, handle heap) on cpu {
    ByteArena msg = ByteArena(address(), 0u64, 0u64);
    bool ok = true;
    if (order.status == OUT_OF_RANGE) {
        array<u8,27> p = "构建单元引用越界：";
        ok = arena_push_bytes(msg, heap, address_of(p[0]), 27u64) && arena_push_u64(msg, heap, order.unit);
    } else if (order.status == DEPENDENCY_CYCLE) {
        array<u8,33> p = "构建依赖形成循环：单元";
        array<u8,1> sp = " ";
        GraphUnitInput u = unsafe_position<GraphUnitInput>(offset(raw_units, order.unit * size_of<GraphUnitInput>()));
        ok = arena_push_bytes(msg, heap, address_of(p[0]), 33u64)
            && arena_push_u64(msg, heap, order.unit)
            && arena_push_bytes(msg, heap, address_of(sp[0]), 1u64)
            && append_wtf8_lossy(msg, heap, u.path);
    } else {
        array<u8,6> p1 = "单元";
        array<u8,19> p2 = "不提供COFF对象";
        ok = arena_push_bytes(msg, heap, address_of(p1[0]), 6u64)
            && arena_push_u64(msg, heap, order.unit)
            && arena_push_bytes(msg, heap, address_of(p2[0]), 19u64);
    }
    if (!ok) {
        if (msg.data != address()) { HeapFree(heap, 0, msg.data); }
        return fail_system(ERROR_NOT_ENOUGH_MEMORY);
    }
    return fail_message(order.status, msg, heap);
}

GraphPlanHandle fail_conflict(u64 first, u64 second, address art_u16, u64 art_len, handle heap) on cpu {
    ByteArena msg = ByteArena(address(), 0u64, 0u64);
    array<u8,16> p1 = "构建图单元 ";
    array<u8,5> p2 = " 与 ";
    array<u8,28> p3 = " 使用同一产物路径：";
    ByteSpan unused = ByteSpan(0u64, 0u64);
    bool ok = arena_push_bytes(msg, heap, address_of(p1[0]), 16u64)
        && arena_push_u64(msg, heap, first)
        && arena_push_bytes(msg, heap, address_of(p2[0]), 5u64)
        && arena_push_u64(msg, heap, second)
        && arena_push_bytes(msg, heap, address_of(p3[0]), 28u64)
        && append_utf16_as_wtf8(msg, heap, art_u16, art_len, true, unused);
    if (!ok) {
        if (msg.data != address()) { HeapFree(heap, 0, msg.data); }
        return fail_system(ERROR_NOT_ENOUGH_MEMORY);
    }
    return fail_message(DESTINATION_CONFLICT, msg, heap);
}

void release_allocation(handle heap,address data) on cpu {
    if (data!=address()) { HeapFree(heap,0,data); }
}

GraphStorage allocate_storage(u64 units,u64 jobs,handle heap,u32 device) on cpu {
    u64 captures=units*size_of<GraphRange>();
    u64 contracts=captures+units*8u64;
    u64 interfaces=contracts+units*8u64;
    let memory=HeapAlloc(heap,0,interfaces+units*8u64);
    if (memory==address()) { return GraphStorage(address(),address(),address(),address(),address()); }
    let queue=create_build_queue(jobs,device);
    if (queue==address()) {
        HeapFree(heap,0,memory);
        return GraphStorage(address(),address(),address(),address(),address());
    }
    return GraphStorage(memory,offset(memory,captures),offset(memory,contracts),offset(memory,interfaces),queue);
}

GraphShape read_dependencies(GraphSource source,GraphInput input,GraphStorage output,address external_order) on cpu {
    u64 unit=0u64;
    u64 at=0u64;
    u64 external_count=0u64;
    u64 entries=0u64;
    u64 modules=0u64;
    while (unit<source.row_count) {
        GraphUnitInput row=unsafe_position<GraphUnitInput>(offset(source.rows,unit*size_of<GraphUnitInput>()));
        entries+=u64(entry_kind(row.kind));
        BuildWork output_kind=BuildWork::Object;
        u64 contract=unit;
        u64 interface=unit;
        if (row.kind==GraphUnitKind::Module) {
            output_kind=BuildWork::ModuleObject;
            contract=source.row_count+modules;
            interface=contract+1u64;
            modules+=2u64;
            set_build_node(output.queue,contract,BuildNode(unit,BuildWork::ModuleContract,0u64,0u64));
            set_build_node(output.queue,interface,BuildNode(unit,BuildWork::SourceDeclarations,0u64,0u64));
        } else if (row.kind==GraphUnitKind::LinkedEntry) {
            output_kind=BuildWork::EntryLink;
            contract=source.row_count+modules;
            interface=contract;
            modules+=1u64;
            set_build_node(output.queue,contract,BuildNode(unit,BuildWork::EntryCode,0u64,0u64));
        } else if (row.kind==GraphUnitKind::Entry) {
            output_kind=BuildWork::EntryCode;
        }
        set_build_node(output.queue,unit,BuildNode(unit,output_kind,0u64,0u64));
        put_word(output.contracts,unit,contract);
        put_word(output.interfaces,unit,interface);
        unsafe_position<GraphUnit>(offset(input.units,unit*size_of<GraphUnit>()))=
            GraphUnit(GraphRange(at,row.edge_count),row.kind);
        u64 index=0u64;
        while (index<row.edge_count) {
            GraphEdge edge=unsafe_position<GraphEdge>(offset(source.edges,(row.edge_start+index)*size_of<GraphEdge>()));
            put_edge(input,at,edge);
            if (edge.external!=0u64) {
                put_word(external_order,external_count,at);
                external_count+=1u64;
            }
            at+=1u64;
            index+=1u64;
        }
        unit+=1u64;
    }
    return GraphShape(external_count,entries);
}

PlanStatus dependency_order(GraphInput input,Scratch work) on cpu {
    u64 ordered=0u64;
    u64 root=0u64;
    while (root<input.count) {
        if (word(work.states,root)==0u64) {
            put_word(work.states,root,1u64);
            put_visit(work.visits,0u64,Visit(root,0u64));
            u64 depth=1u64;
            while (depth>0u64) {
                u64 top=depth-1u64;
                Visit visit=visit_at(work.visits,top);
                GraphRange direct=unit_at(input,visit.unit).dependencies;
                if (visit.next==direct.count) {
                    put_word(work.states,visit.unit,2u64);
                    put_word(work.order,ordered,visit.unit);
                    ordered+=1u64;
                    depth-=1u64;
                } else {
                    GraphEdge edge=edge_at(input,direct.start+visit.next);
                    put_visit(work.visits,top,Visit(visit.unit,visit.next+1u64));
                    if (edge.external==0u64) {
                        if (edge.index>=input.count) { return PlanStatus(OUT_OF_RANGE,edge.index); }
                        GraphUnitKind kind=unit_at(input,edge.index).kind;
                        if (entry_kind(kind)) {
                            return PlanStatus(ENTRY_PROVIDER,edge.index);
                        }
                        u64 state=word(work.states,edge.index);
                        if (state==1u64) { return PlanStatus(DEPENDENCY_CYCLE,edge.index); }
                        if (state==0u64) {
                            put_word(work.states,edge.index,1u64);
                            put_visit(work.visits,depth,Visit(edge.index,0u64));
                            depth+=1u64;
                        }
                    }
                }
            }
        }
        root+=1u64;
    }
    return PlanStatus(0u64,0u64);
}

bool append_id(inout Providers providers,handle heap,u64 id) on cpu {
    if (providers.count==providers.capacity) {
        u64 capacity=providers.capacity==0u64 ? 16u64 : providers.capacity*2u64;
        address data=providers.capacity==0u64 ? HeapAlloc(heap,0,capacity*8u64) :
            HeapReAlloc(heap,0,providers.ids,capacity*8u64);
        if (address_bits(data)==0u64) { return false; }
        providers.ids=data;
        providers.capacity=capacity;
    }
    put_word(providers.ids,providers.count,id);
    providers.count+=1u64;
    return true;
}

extern "C" bool external_before(address left,address right,address context) on cpu {
    GraphInput input=unsafe_position<GraphInput>(context);
    return edge_at(input,word(left,0u64)).index<edge_at(input,word(right,0u64)).index;
}

bool index_externals(GraphInput input,address order,u64 count,handle heap,inout Providers providers) on cpu {
    sort_rows<u64>(order,count,address_of(input),c_function(external_before));
    u64 first=0u64;
    while (first<count) {
        u64 index=word(order,first);
        u64 identity=edge_at(input,index).index;
        u64 id=providers.count;
        if (!append_id(providers,heap,identity)) { return false; }
        put_edge(input,index,GraphEdge(id,1u64));
        first+=1u64;
        while (first<count) {
            index=word(order,first);
            if (edge_at(input,index).index!=identity) { break; }
            put_edge(input,index,GraphEdge(id,1u64));
            first+=1u64;
        }
    }
    return true;
}

bool append_provider(inout Providers providers,handle heap,address seen,u64 stamp,u64 id) on cpu {
    if (word(seen,id)==stamp) { return true; }
    if (!append_id(providers,heap,id)) { return false; }
    put_word(seen,id,stamp);
    return true;
}

bool expand_providers(GraphInput input,GraphStorage output,Scratch work,handle heap,
    inout Providers providers) on cpu {
    u64 ordered=0u64;
    while (ordered<input.count) {
        u64 index=word(work.order,ordered);
        u64 stamp=index+1u64;
        GraphUnit row=unit_at(input,index);

        GraphRange direct=row.dependencies;
        u64 start=providers.count;
        u64 at=0u64;
        while (at<direct.count) {
            GraphEdge edge=edge_at(input,direct.start+at);
            u64 external=u64(edge.external!=0u64);
            u64 id=edge.index+external*input.count;
            u64 delivered=u64(word(work.seen,id)==stamp);
            GraphRange inherited=GraphRange(0u64,0u64);
            if ((external|delivered)==0u64) {
                inherited=range_at(output.providers,id);
            }
            // A delivered provider needs neither its range nor another append.
            u64 child=delivered;
            while (child<=inherited.count) {
                u64 provider=child<inherited.count ? word(providers.ids,inherited.start+child) : id;
                if (!append_provider(providers,heap,work.seen,stamp,provider)) { return false; }
                child+=1u64;
            }
            at+=1u64;
        }
        put_range(output.providers,index,GraphRange(start,providers.count-start));
        ordered+=1u64;
    }
    return true;
}

void compact_direct_dependencies(GraphInput input,address seen) on cpu {
    u64 unit=0u64;
    while (unit<input.count) {
        address row=offset(input.units,unit*size_of<GraphUnit>());
        GraphRange direct=unsafe_position<GraphUnit>(row).dependencies;
        u64 count=0u64;
        u64 at=0u64;
        u64 stamp=input.count+unit+1u64;
        while (at<direct.count) {
            GraphEdge edge=edge_at(input,direct.start+at);
            if (edge.external==0u64 && word(seen,edge.index)!=stamp) {
                put_word(seen,edge.index,stamp);
                put_edge(input,direct.start+count,edge);
                count+=1u64;
            }
            at+=1u64;
        }
        unsafe_position<GraphUnit>(row).dependencies.count=count;
        unit+=1u64;
    }
}

void schedule_links(GraphInput input,GraphStorage output,Providers providers) on cpu {
    let queue=output.queue;
    u64 unit=0u64;
    while (unit<input.count) {
        let row=unit_at(input,unit);
        let contract=word(output.contracts,unit);
        if (entry_kind(row.kind)) {
            // Source preparation reads the selected contracts. Linking reads code.
            let ordered=range_at(output.providers,unit);
            u64 at=0u64;
            while (at<ordered.count) {
                let producer=word(providers.ids,ordered.start+at);
                if (producer<input.count) {
                    link_build_nodes(queue,word(output.contracts,producer),contract);
                    if (row.kind==GraphUnitKind::LinkedEntry) { link_build_nodes(queue,producer,unit); }
                }
                at+=1u64;
            }
        } else {
            let interface=word(output.interfaces,unit);
            u64 at=0u64;
            while (at<row.dependencies.count) {
                let producer=edge_at(input,row.dependencies.start+at).index;
                let slot=word(output.contracts,producer);
                link_build_nodes(queue,slot,contract);
                if (interface!=contract) { link_build_nodes(queue,word(output.interfaces,producer),interface); }
                at+=1u64;
            }
            if (interface!=contract) { link_build_nodes(queue,interface,contract); }
        }
        if (contract!=unit) { link_build_nodes(queue,contract,unit); }
        unit+=1u64;
    }
}

bool write_schedule(GraphInput input,GraphStorage output,Scratch work,Providers providers,u64 edges,u64 stages) on cpu {
    compact_direct_dependencies(input,work.seen);
    // An import may supply an interface and a contract. Entries can
    // use transitive providers for both compilation and linking.
    let capacity=2u64*(edges+providers.count)+stages;
    if (!reserve_build_edges(output.queue,capacity)) { return false; }
    schedule_links(input,output,providers);
    activate_build_queue(output.queue);
    return true;
}

void release_plan_buffers(address ids,GraphStorage storage) on cpu {
    handle heap=GetProcessHeap();
    release_allocation(heap,ids);
    if (storage.queue!=address()) { release_build_queue(storage.queue); }
    release_allocation(heap,storage.providers);
}

// Prepares all unit canonical paths, entry artifact paths, and destination registrations
// directly into the pure-B arena. Returns status==0 on success or an error handle.
GraphPlanHandle prepare_all_units(
    address raw_units, u64 count, handle heap,
    inout ByteArena arena, write address out_prepared
) on cpu {
    out_prepared = address();
    address spans = HeapAlloc(heap, 0, count * size_of<PreparedSpan>());
    if (spans == address()) { return fail_system(ERROR_NOT_ENOUGH_MEMORY); }
    OrderedTree destinations = OrderedTree(address(), 0u64, 0u64, 0u64);
    array<u8,44> nul_msg = "strings passed to WinAPI cannot contain NULs";
    array<u8,34> empty_msg = "cannot make an empty path absolute";
    array<u8,27> missing_msg = "产物路径缺少文件名";
    u16 h_unit = u16(104);
    u16 b_unit = u16(98);

    u64 u = 0u64;
    GraphPlanHandle err = GraphPlanHandle(address(), address(), 0u64, 0u64, 0u64, 0u64, 0u64, address(), 0u64);
    while (u < count) {
        GraphUnitInput raw = unsafe_position<GraphUnitInput>(offset(raw_units, u * size_of<GraphUnitInput>()));

        // 1. Canonicalize header path and restore original extension (default .b)
        DecodedUtf16 p16 = decode_wtf8_to_utf16(raw.path, heap);
        if (p16.status == DECODE_NUL) { err = fail_literal(PATH_NUL, address_of(nul_msg[0]), 44u64, heap); break; }
        if (p16.status != DECODE_OK) { err = fail_system(ERROR_NOT_ENOUGH_MEMORY); break; }
        NativePath h_path = extend_owned_path(UnitSpan(p16.data, p16.units), UnitSpan(address_of(h_unit), 1u64));
        if (h_path.status != 0) {
            HeapFree(heap, 0, p16.data);
            err = fail_system(u64(h_path.status));
            break;
        }
        NativePath canon_h = canonicalize_path(h_path.name, h_path.units, address(), 0);
        release_native_path(h_path);
        if (canon_h.status != 0) {
            HeapFree(heap, 0, p16.data);
            err = fail_system(u64(canon_h.status));
            break;
        }
        UnitSpan ext = file_extension(UnitSpan(p16.data, p16.units));
        if (ext.length == 0u64) { ext = UnitSpan(address_of(b_unit), 1u64); }
        NativePath canon_p = extend_owned_path(UnitSpan(canon_h.name, canon_h.units), ext);
        release_native_path(canon_h);
        HeapFree(heap, 0, p16.data);
        if (canon_p.status != 0) {
            err = fail_system(u64(canon_p.status));
            break;
        }
        ByteSpan path_span = ByteSpan(0u64, 0u64);
        bool ok_p = append_utf16_as_wtf8(arena, heap, canon_p.name, canon_p.units, false, path_span);
        release_native_path(canon_p);
        if (!ok_p) { err = fail_system(ERROR_NOT_ENOUGH_MEMORY); break; }

        // 2. Canonicalize root
        DecodedUtf16 r16 = decode_wtf8_to_utf16(raw.root, heap);
        if (r16.status == DECODE_NUL) { err = fail_literal(PATH_NUL, address_of(nul_msg[0]), 44u64, heap); break; }
        if (r16.status != DECODE_OK) { err = fail_system(ERROR_NOT_ENOUGH_MEMORY); break; }
        NativePath canon_r = canonicalize_path(r16.data, r16.units, address(), 0);
        HeapFree(heap, 0, r16.data);
        if (canon_r.status != 0) { err = fail_system(u64(canon_r.status)); break; }
        ByteSpan root_span = ByteSpan(0u64, 0u64);
        bool ok_r = append_utf16_as_wtf8(arena, heap, canon_r.name, canon_r.units, false, root_span);
        release_native_path(canon_r);
        if (!ok_r) { err = fail_system(ERROR_NOT_ENOUGH_MEMORY); break; }

        // 3. Resolve absolute output (and join <sha256>.blbi for entry units)
        if (raw.output.length == 0u64) { err = fail_literal(EMPTY_PATH, address_of(empty_msg[0]), 34u64, heap); break; }
        DecodedUtf16 o16 = decode_wtf8_to_utf16(raw.output, heap);
        if (o16.status == DECODE_NUL) { err = fail_literal(PATH_NUL, address_of(nul_msg[0]), 44u64, heap); break; }
        if (o16.status != DECODE_OK) { err = fail_system(ERROR_NOT_ENOUGH_MEMORY); break; }
        NativePath abs_o = absolute_path(o16.data, o16.units);
        if (abs_o.status != 0) {
            HeapFree(heap, 0, o16.data);
            err = fail_system(u64(abs_o.status));
            break;
        }
        NativePath art_np = abs_o;
        bool hold_o16 = true;
        if (entry_kind(raw.kind)) {
            array<u16,69> img_name = array<u16,69>(u16(0));
            NameBytes cp_view = NameBytes(offset(arena.data, path_span.off), path_span.len);
            NameBytes cr_view = NameBytes(offset(arena.data, root_span.off), root_span.len);
            write_entry_image_u16(cp_view, cr_view, raw.entry, raw.target, address_of(img_name[0]));
            art_np = join_owned_path(UnitSpan(abs_o.name, abs_o.units), UnitSpan(address_of(img_name[0]), 69u64));
            release_native_path(abs_o);
            HeapFree(heap, 0, o16.data);
            hold_o16 = false;
            if (art_np.status != 0) { err = fail_system(u64(art_np.status)); break; }
        }
        ByteSpan art_span = ByteSpan(0u64, 0u64);
        bool ok_a = append_utf16_as_wtf8(arena, heap, art_np.name, art_np.units, false, art_span);
        if (!ok_a) {
            release_native_path(art_np);
            if (hold_o16) { HeapFree(heap, 0, o16.data); }
            err = fail_system(ERROR_NOT_ENOUGH_MEMORY);
            break;
        }

        // 4. Register destination directly on live UTF-16 NativePath
        u32 replace = 1;
        if (count > 1u64) {
            DestinationRegistration reg = register_destination(address_of(destinations), art_np.name, art_np.units, u);
            if (reg.kind != DestinationKind::Available) {
                if (reg.kind == DestinationKind::MissingName) {
                    err = fail_literal(DESTINATION_NAME, address_of(missing_msg[0]), 27u64, heap);
                } else if (reg.kind == DestinationKind::Conflict) {
                    err = fail_conflict(reg.first, u, art_np.name, art_np.units, heap);
                } else {
                    err = fail_system(u64(reg.status));
                }
                release_native_path(art_np);
                if (hold_o16) { HeapFree(heap, 0, o16.data); }
                break;
            }
            replace = u32(reg.exists != 0);
        }
        release_native_path(art_np);
        if (hold_o16) { HeapFree(heap, 0, o16.data); }

        unsafe_position<PreparedSpan>(offset(spans, u * size_of<PreparedSpan>())) =
            PreparedSpan(path_span, root_span, art_span, replace, 0, raw.kind);
        u += 1u64;
    }
    release_destinations(address_of(destinations));
    if (err.status != 0u64) {
        HeapFree(heap, 0, spans);
        return err;
    }

    // Arena is now frozen; materialize PreparedUnit views.
    address units_mem = HeapAlloc(heap, 0, count * size_of<PreparedUnit>());
    if (units_mem == address()) {
        HeapFree(heap, 0, spans);
        return fail_system(ERROR_NOT_ENOUGH_MEMORY);
    }
    u = 0u64;
    while (u < count) {
        PreparedSpan sp = unsafe_position<PreparedSpan>(offset(spans, u * size_of<PreparedSpan>()));
        unsafe_position<PreparedUnit>(offset(units_mem, u * size_of<PreparedUnit>())) = PreparedUnit(
            NameBytes(offset(arena.data, sp.path.off), sp.path.len),
            NameBytes(offset(arena.data, sp.root.off), sp.root.len),
            NameBytes(offset(arena.data, sp.artifact.off), sp.artifact.len),
            sp.replace_existing, 0, sp.kind
        );
        u += 1u64;
    }
    HeapFree(heap, 0, spans);
    out_prepared = units_mem;
    return err;
}

extern "C" GraphPlanHandle plan_graph(address rows,u64 row_count,address edges,u64 edge_count,u32 device) on cpu {
    GraphSource source=GraphSource(rows,row_count,edges,edge_count);
    u64 modules=0u64;
    u64 unit=0u64;
    while (unit<source.row_count) {
        GraphUnitInput row=unsafe_position<GraphUnitInput>(offset(source.rows,unit*size_of<GraphUnitInput>()));
        modules+=u64(separate_preparation(row.kind))+u64(row.kind==GraphUnitKind::Module);
        unit+=1u64;
    }
    handle heap=GetProcessHeap();
    u64 jobs=source.row_count+modules;
    GraphStorage output=allocate_storage(source.row_count,jobs,heap,device);
    if (output.providers==address()) { return fail_system(ERROR_NOT_ENOUGH_MEMORY); }

    u64 stride=source.row_count*8u64;
    u64 unit_bytes=source.row_count*size_of<GraphUnit>();
    u64 edge_bytes=source.edge_count*size_of<GraphEdge>();
    u64 scratch=jobs*8u64+stride*3u64;
    address memory=HeapAlloc(heap,8,scratch+unit_bytes+edge_bytes+source.edge_count*8u64);
    if (memory==address()) {
        release_plan_buffers(address(),output);
        return fail_system(ERROR_NOT_ENOUGH_MEMORY);
    }
    address external_order=offset(memory,scratch+unit_bytes+edge_bytes);
    GraphInput input=GraphInput(offset(memory,scratch),offset(memory,scratch+unit_bytes),source.row_count);
    GraphShape shape=read_dependencies(source,input,output,external_order);
    Scratch work=Scratch(memory,offset(memory,jobs*8u64),offset(memory,jobs*8u64+stride),address());
    PlanStatus order=dependency_order(input,work);
    if (order.status!=0u64) {
        HeapFree(heap,0,memory);
        release_plan_buffers(address(),output);
        return fail_order(order,rows,heap);
    }

    Providers providers=Providers(address(),0u64,0u64);
    if (index_externals(input,external_order,shape.external_edges,heap,providers)) {
        u64 externals=providers.count;
        work.seen=HeapAlloc(heap,8,stride+externals*8u64);
        if (work.seen!=address() && expand_providers(input,output,work,heap,providers) &&
            write_schedule(input,output,work,providers,source.edge_count,modules)) {
            HeapFree(heap,0,work.seen);
            HeapFree(heap,0,memory);
            ByteArena arena=ByteArena(address(),0u64,0u64);
            address prepared_units=address();
            GraphPlanHandle prep=prepare_all_units(rows,source.row_count,heap,arena,prepared_units);
            if (prep.status!=0u64) {
                release_allocation(heap,arena.data);
                release_plan_buffers(providers.ids,output);
                return prep;
            }
            address boxed=HeapAlloc(heap,0,size_of<GraphPlan>());
            if (boxed!=address()) {
                unsafe_position<GraphPlan>(boxed)=GraphPlan(
                    providers.ids,providers.count,output,
                    arena.data,prepared_units,address(),address(),
                    source.row_count,jobs,shape.entries,externals
                );
                return GraphPlanHandle(boxed,providers.ids,source.row_count,jobs,externals,0u64,0u64,address(),0u64);
            }
            release_allocation(heap,prepared_units);
            release_allocation(heap,arena.data);
            release_plan_buffers(providers.ids,output);
            return fail_system(ERROR_NOT_ENOUGH_MEMORY);
        }
    }
    release_allocation(heap,work.seen);
    release_allocation(heap,providers.ids);
    HeapFree(heap,0,memory);
    release_plan_buffers(address(),output);
    return fail_system(ERROR_NOT_ENOUGH_MEMORY);
}

extern "C" GraphUnitInfo graph_unit_info(address plan,u64 unit) on cpu {
    GraphPlan graph=unsafe_position<GraphPlan>(plan);
    PreparedUnit pu=unsafe_position<PreparedUnit>(offset(graph.prepared_units,unit*size_of<PreparedUnit>()));
    GraphRange deps=range_at(graph.storage.providers,unit);
    address dep_ptr=deps.count==0u64 ? address() : offset(graph.ids,deps.start*8u64);
    return GraphUnitInfo(
        pu.path,pu.root,pu.artifact,
        dep_ptr,deps.count,
        word(graph.storage.contracts,unit),
        word(graph.storage.interfaces,unit),
        word(graph.storage.captures,unit),
        pu.replace_existing
    );
}

extern "C" void release_plan(address plan) on cpu {
    if (plan==address()) { return; }
    handle heap=GetProcessHeap();
    GraphPlan graph=unsafe_position<GraphPlan>(plan);
    release_allocation(heap,graph.capture_tasks);
    release_allocation(heap,graph.capture_providers);
    release_allocation(heap,graph.prepared_units);
    release_allocation(heap,graph.arena_data);
    release_plan_buffers(graph.ids,graph.storage);
    HeapFree(heap,0,plan);
}

extern "C" u32 run_graph(address plan,address context,u64 capacity,handle done,GraphOutput output,GraphJoin host) on cpu
    requires nonzero(host.join) requires nonzero(host.drop_output) {
    GraphPlan graph=unsafe_position<GraphPlan>(plan);
    WorkState state=WorkState(graph.storage.queue,graph.jobs,0u64,0u64,0xffffffffffffffffu64,0u64,
        output.slots,output.stride,output.error,done,graph.storage.contracts,0u64,0u64);
    // Declaration work can grow the graph after the worker scope starts.
    let workers=graph.jobs>graph.units || capacity<graph.jobs ? capacity : graph.jobs;
    host.join(context,address_of(state),workers);
    return finish_work(address_of(state),graph.units,graph.jobs,host.drop_output);
}
