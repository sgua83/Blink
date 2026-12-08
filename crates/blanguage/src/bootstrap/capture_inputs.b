module bootstrap.capture_inputs;
import bootstrap.names;
import bootstrap.declarations;
import bootstrap.ordered_tree;
import bootstrap.module_load;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize size) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

extern "C" void AcquireSRWLockExclusive(address lock) on cpu from "KERNEL32.dll";
extern "C" void ReleaseSRWLockExclusive(address lock) on cpu from "KERNEL32.dll";
extern "C" void AcquireSRWLockShared(address lock) on cpu from "KERNEL32.dll";
extern "C" void ReleaseSRWLockShared(address lock) on cpu from "KERNEL32.dll";
extern "C" u8 TryAcquireSRWLockShared(address lock) on cpu from "KERNEL32.dll";
extern "C" address memcpy(address target, address source, u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

const u32 CAPTURE_OUT_OF_MEMORY=8;
const u64 NO_CAPTURE_PROVIDER=18446744073709551615u64;

extern "C" void discard_capture_value(address value) on cpu {}

struct CaptureStep { NameRows imports; u32 status; };

bool capture_library_namespace(NameBytes name) on cpu {
    array<u8,6> prefix = "blink.";
    return name.length >= 6u64 && compare_name(NameBytes(name.bytes,6u64),
        NameBytes(address_of(prefix[0]),6u64)) == i32(0);
}

extern "C" address select_capture_source(address sources,NameBytes name,address path,
    cfn<u32,address,address> same,cfn<address,address> retain) on cpu
    requires nonzero(same) requires nonzero(retain) {
    let row=find(sources,name);
    if (row!=address()) {
        let prior=entry(row).value;
        return same(prior,path)==0 ? prior : address();
    }
    let stored=insert(sources,name,retain(path));
    if (stored.success==0) { abort(); }
    return address();
}

extern "C" CapturePath capture_import_path(address sources,address root,address library,NameBytes name) on cpu {
    let row=find(sources,name);
    if (row!=address()) { return CapturePath(entry(row).value,1); }
    let base=library!=address() && capture_library_namespace(name) ? library : root;
    return CapturePath(base,0);
}

CaptureOpened open_capture_provider(CaptureHost host,NameBytes name,u64 provider) on cpu
    requires nonzero(host.provider_input) requires nonzero(host.open_provider_source) requires nonzero(host.open_provider_text) {
    let input=host.provider_input(host.context,provider);
    if (input.kind==ProviderKind::Source) { return host.open_provider_source(host.context,name,input.input); }
    if (input.kind==ProviderKind::Compiled) { return host.open_provider_text(host.context,name,input.input); }
    return CaptureOpened(name,address(),CaptureStatus::Ignored);
}

CaptureStep open_capture(CaptureHost host, address visited, NameBytes name) on cpu
    requires nonzero(host.source) requires nonzero(host.provider_input)
    requires nonzero(host.open_provider_source) requires nonzero(host.open_provider_text) requires nonzero(host.provider)
    requires nonzero(host.module_imports) requires nonzero(host.bind_provider) {
    CaptureOpened opened;
    if (name.bytes==address()) {
        opened=host.source(host.context,name,CapturePath(host.entry,1));
    } else {
        u64 provider=host.provider(host.context,name);
        opened=provider==NO_CAPTURE_PROVIDER ?
            host.source(host.context,name,capture_import_path(host.sources,host.root,host.library,name)) :
            open_capture_provider(host,name,provider);
    }
    NameRows empty=NameRows(address(),0u64);
    if (opened.status == CaptureStatus::Failed) { return CaptureStep(empty,0); }
    if (opened.status == CaptureStatus::Ignored) { return CaptureStep(empty,1); }
    // The catalog owner is a nonzero marker for every present module name.
    Insertion added=insert(visited,opened.name,visited);
    if (added.success==0) { return CaptureStep(empty,CAPTURE_OUT_OF_MEMORY); }
    if (opened.status == CaptureStatus::Provider) { host.bind_provider(host.context, name, opened.value); }
    return CaptureStep(added.replaced == address() ? retain_name_rows(host.module_imports(opened.value)) : empty, 1);
}

struct CaptureFrame { NameRows imports; usize next; };
struct CaptureStack { address rows; usize count; usize capacity; };

address capture_frame(address rows,usize index) on cpu {
    return unsafe_address(address_bits(rows)+index*size_of<CaptureFrame>());
}

bool push_capture(inout CaptureStack stack,handle heap,NameRows imports) on cpu {
    if (stack.count==stack.capacity) {
        usize limit=18446744073709551615u64/size_of<CaptureFrame>();
        if (stack.capacity==limit) { return false; }
        usize capacity=stack.capacity==0u64 ? 4u64 : stack.capacity+min(stack.capacity,limit-stack.capacity);
        usize size=capacity*size_of<CaptureFrame>();
        address rows=stack.capacity==0u64 ? HeapAlloc(heap,0,size) : HeapReAlloc(heap,0,stack.rows,size);
        if (rows==address()) { return false; }
        stack.rows=rows;
        stack.capacity=capacity;
    }
    unsafe_position<CaptureFrame>(capture_frame(stack.rows,stack.count))=CaptureFrame(imports,0u64);
    stack.count+=1u64;
    return true;
}

void release_capture(inout CaptureStack stack,handle heap) on cpu {
    while(stack.count!=0u64) {
        stack.count-=1u64;
        CaptureFrame frame=unsafe_position<CaptureFrame>(capture_frame(stack.rows,stack.count));
        release_name_rows(frame.imports);
    }
    if(stack.rows!=address()){HeapFree(heap,0,stack.rows);}
}

u32 capture_branch(CaptureHost host, address visited, NameBytes name) on cpu
    requires nonzero(host.source) requires nonzero(host.provider_input)
    requires nonzero(host.open_provider_source) requires nonzero(host.open_provider_text) requires nonzero(host.provider)
    requires nonzero(host.module_imports) requires nonzero(host.bind_provider) {
    CaptureStep step=open_capture(host,visited,name);
    NameRows imports=step.imports;
    if (imports.count == 0u64) { return step.status; }
    handle heap=GetProcessHeap();
    CaptureStack active=CaptureStack(address(),0u64,0u64);
    if (!push_capture(active,heap,imports)) {
        release_name_rows(imports);
        return CAPTURE_OUT_OF_MEMORY;
    }
    u32 status=1;
    while (active.count!=0u64) {
        address slot=capture_frame(active.rows,active.count-1u64);
        CaptureFrame frame=unsafe_position<CaptureFrame>(slot);
        if (frame.next==frame.imports.count) {
            active.count-=1u64;
            release_name_rows(frame.imports);
            continue;
        }
        NameBytes next=name_at(frame.imports.data,frame.next);
        unsafe_position<CaptureFrame>(slot).next+=1u64;
        if (find(visited,next)!=address()) { continue; }
        CaptureStep child=open_capture(host,visited,next);
        status=child.status;
        if (status!=1) { break; }
        if (child.imports.count!=0u64 && !push_capture(active,heap,child.imports)) {
            release_name_rows(child.imports);
            status=CAPTURE_OUT_OF_MEMORY;
            break;
        }
    }
    release_capture(active,heap);
    return status;
}

u32 capture_export(CaptureHost host,address visited,usize index) on cpu
    requires nonzero(host.export) requires nonzero(host.export_owner)
    requires nonzero(host.source) requires nonzero(host.provider_input)
    requires nonzero(host.open_provider_source) requires nonzero(host.open_provider_text) requires nonzero(host.provider)
    requires nonzero(host.module_imports) requires nonzero(host.bind_provider) {
    let view=host.export(host.context,index);
    if (view.owners==address()) { return 0; }
    ExportWalk walk=export_walk(view.storage,view.arguments);
    NameBytes name=next_export_owner(walk);
    u32 status=1;
    while (name.bytes!=address()) {
        if (find(visited,name)==address() && host.provider(host.context,name)!=NO_CAPTURE_PROVIDER) {
            status=capture_branch(host,visited,name);
            if (status==CAPTURE_OUT_OF_MEMORY) { break; }
            host.export_owner(view.owners,name);
            if (status!=1) { break; }
        }
        name=next_export_owner(walk);
    }
    close_export_walk(walk);
    return status;
}

extern "C" CaptureResult capture_build_inputs(CaptureHost host, usize requests, bool providers) on cpu
    requires nonzero(host.source) requires nonzero(host.provider_input)
    requires nonzero(host.open_provider_source) requires nonzero(host.open_provider_text) requires nonzero(host.provider)
    requires nonzero(host.module_imports) requires nonzero(host.bind_provider)
    requires nonzero(host.export) requires nonzero(host.export_owner) {
    Catalog visited=Catalog(address(),0u64,0u64,address());
    // The export ABI borrows the catalog only for synchronous re-entry.
    address names=unsafe_address(address_bits(address_of(visited)));
    u32 complete=capture_branch(host,names,NameBytes(address(),0u64));
    bool exports=providers && requests!=0u64;
    usize index = 0u64;
    while (exports && index<requests && complete==1) {
        complete=capture_export(host,names,index);
        index += 1u64;
    }
    bootstrap.declarations::release(names,c_function(discard_capture_value));
    // Source failures are held in the original snapshot for ordered replay.
    return CaptureResult(complete==CAPTURE_OUT_OF_MEMORY ? i32(CAPTURE_OUT_OF_MEMORY) : i32(0),exports);
}

struct CaptureSlot { address record; u32 occupied; };

CaptureSlot reserve_capture_row(address owner, address key, u32 bytes, cfn<i32,address,address> compare) on cpu
    requires nonzero(compare) {
    let stride = size_of<OrderedNode>() + u64(bytes);
    let place = ordered_tree_seek(owner, stride, key, compare);
    if (place.entry != address()) { return CaptureSlot(place.entry, 1); }
    let record = ordered_tree_insert_slot(owner, stride, place.parent, place.order);
    return CaptureSlot(record, 0);
}

extern "C" address capture_row(address owner, address key, address data, u32 bytes,
    cfn<i32,address,address> compare, cfn<void,address,address> construct) on cpu
    requires nonzero(compare) requires nonzero(construct) {
    let slot = reserve_capture_row(owner, key, bytes, compare);
    if (slot.occupied == 0) { construct(slot.record, data); }
    return slot.record;
}

extern "C" void store_capture_row(address owner, address key, address data, u32 bytes,
    cfn<i32,address,address> compare, cfn<void,address,address,u32> store) on cpu
    requires nonzero(compare) requires nonzero(store) {
    let slot = reserve_capture_row(owner, key, bytes, compare);
    store(slot.record, data, slot.occupied);
}

extern "C" address find_capture_row(address owner, address key, u32 bytes,
    cfn<i32,address,address> compare) on cpu requires nonzero(compare) {
    return ordered_tree_seek(owner, size_of<OrderedNode>() + u64(bytes), key, compare).entry;
}

extern "C" void release_capture_rows(address owner, u32 bytes, cfn<void,address> destroy) on cpu
    requires nonzero(destroy) {
    let stride = size_of<OrderedNode>() + u64(bytes);
    FactCursor cursor = ordered_tree_cursor(owner, stride);
    address slot = ordered_tree_step(owner, stride, address_of(cursor), 0);
    while (slot != address()) {
        destroy(slot);
        slot = ordered_tree_step(owner, stride, address_of(cursor), 0);
    }
    fact_tree_clear(owner);
}

extern "C" address open_capture_member(inout u32 present,SourceMembers members,SourceMember member,address context,
    cfn<void,address,address> publish) on cpu requires nonzero(publish) {
    let destination=member==SourceMember::Body ? members.body : members.provider;
    let bit=u32(member);
    if ((present & bit)==0) {
        publish(context,destination);
        present=present | bit;
    }
    return destination;
}

extern "C" address captured_body(u32 present,address body) on cpu {
    return (present & u32(SourceMember::Body))!=0 ? body : address();
}

extern "C" void release_captured_members(u32 present,SourceMembers members,
    cfn<void,address> drop_body,cfn<void,address> drop_provider) on cpu
    requires nonzero(drop_body) requires nonzero(drop_provider) {
    if ((present & u32(SourceMember::Body))!=0) { drop_body(members.body); }
    if ((present & u32(SourceMember::Provider))!=0) { drop_provider(members.provider); }
}

// The ordered key table may move. A job's address and lock stay fixed while workers share it.
struct EntryCheckTable { u64 lock; OrderedTree rows; };
struct EntryCheckRow { EntryCheckKey key; address job; };

extern "C" i32 order_entry_check(address left, address right) on cpu {
    let a = unsafe_position<EntryCheckKey>(left);
    let b = unsafe_position<EntryCheckKey>(right);
    let name = compare_name(a.name, b.name);
    if (name != 0) { return name; }
    if (a.route < b.route) { return -1; }
    if (a.route > b.route) { return i32(1); }
    return i32(a.cpu_signature) - i32(b.cpu_signature);
}

address entry_check_address(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base) + offset);
}

extern "C" address check_entry(address owner, EntryCheckKey key, u32 job_bytes, u32 value_offset, EntryCheckHost host) on cpu
    requires nonzero(host.produce) requires nonzero(host.wait) {
    let lock = address_of(unsafe_position<EntryCheckTable>(owner).lock);
    let rows = address_of(unsafe_position<EntryCheckTable>(owner).rows);
    AcquireSRWLockExclusive(lock);
    let slot = reserve_capture_row(rows, address_of(key), u32(size_of<EntryCheckRow>()), c_function(order_entry_check));
    if (slot.occupied != 0) {
        let job = unsafe_position<EntryCheckRow>(slot.record).job;
        ReleaseSRWLockExclusive(lock);
        if (TryAcquireSRWLockShared(job) != u8(0)) {
            ReleaseSRWLockShared(job);
        } else {
            host.wait(host.context,job);
        }
        return entry_check_address(job,u64(value_offset));
    }

    let job = HeapAlloc(GetProcessHeap(),0,u64(job_bytes)+key.name.length);
    if (job == address()) { abort(); }
    unsafe_position<u64>(job) = 0u64;
    AcquireSRWLockExclusive(job);
    let name = entry_check_address(job,u64(job_bytes));
    memcpy(name,key.name.bytes,key.name.length);
    unsafe_position<EntryCheckRow>(slot.record) = EntryCheckRow(EntryCheckKey(NameBytes(name,key.name.length),key.route,key.cpu_signature),job);
    ReleaseSRWLockExclusive(lock);
    let value = entry_check_address(job,u64(value_offset));
    host.produce(host.context,value);
    ReleaseSRWLockExclusive(job);
    return value;
}

extern "C" void wait_entry_check(address job) on cpu {
    AcquireSRWLockShared(job);
    ReleaseSRWLockShared(job);
}

extern "C" void release_entry_checks(address owner, u32 value_offset, cfn<void,address> destroy) on cpu
    requires nonzero(destroy) {
    let rows = address_of(unsafe_position<EntryCheckTable>(owner).rows);
    let stride = size_of<OrderedNode>() + size_of<EntryCheckRow>();
    let heap = GetProcessHeap();
    FactCursor cursor = ordered_tree_cursor(rows, stride);
    address slot = ordered_tree_step(rows, stride, address_of(cursor), 0);
    while (slot != address()) {
        let job = unsafe_position<EntryCheckRow>(slot).job;
        destroy(entry_check_address(job, u64(value_offset)));
        HeapFree(heap, 0, job);
        slot = ordered_tree_step(rows, stride, address_of(cursor), 0);
    }
    fact_tree_clear(rows);
}
