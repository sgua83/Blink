module bootstrap.build_graph;
import bootstrap.build_schedule;
import bootstrap.names;
import bootstrap.proof_facts;
import blink.windows.path_core;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address to,address from,usize bytes) on cpu from "KERNEL32.dll";

extern "C" BuiltArtifact build_artifact(address context,bool replace,ArtifactProduction host) on cpu
    requires nonzero(host.cached) requires nonzero(host.generate) requires nonzero(host.publish) {
    if (replace) {
        let cached = host.cached(context);
        if (cached == ArtifactReuse::Failed) { return BuiltArtifact::Failed; }
        if (cached == ArtifactReuse::Retain) { return BuiltArtifact::Reused; }
        if (cached == ArtifactReuse::Refresh) {
            if (!host.publish(context,false)) { return BuiltArtifact::Failed; }
            return BuiltArtifact::Reused;
        }
    }
    let generated=host.generate(context);
    if (generated==ArtifactGeneration::Failed ||
        (generated==ArtifactGeneration::Ready && !host.publish(context,true))) { return BuiltArtifact::Failed; }
    return BuiltArtifact::Fresh;
}

const u64 OUT_OF_RANGE = 1u64;
const u64 DEPENDENCY_CYCLE = 2u64;
const u64 ENTRY_PROVIDER = 3u64;
const u64 ERROR_NOT_ENOUGH_MEMORY = 8u64;
const u64 DESTINATION_NAME = 4u64;
const u64 DESTINATION_CONFLICT = 5u64;
const u64 SYSTEM_ERROR = 6u64;
const u64 HOST_ERROR = 7u64;

struct DestinationEntry { UnitSpan directory; UnitSpan name; u32 case_sensitive; u64 unit; };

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

struct GraphUnit { GraphRange dependencies; GraphUnitKind kind; };
struct GraphInput { address units; address edges; u64 count; };
struct GraphShape { u64 external_edges; u64 entries; };
struct Visit { u64 unit; u64 next; };
struct Scratch { address states; address order; address visits; address seen; };
struct Providers { address ids; u64 count; u64 capacity; };
struct PlanStatus { u64 status; u64 unit; };

address offset(address data,u64 bytes) on cpu {
    return unsafe_address(address_bits(data)+bytes);
}
u64 word(address data,u64 index) on cpu {
    return unsafe_position<u64>(offset(data,index*8u64));
}
void put_word(address data,u64 index,u64 value) on cpu {
    unsafe_position<u64>(offset(data,index*8u64))=value;
}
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
struct EntryKey { CapturePath location; GraphRange providers; u64 unit; };
EntryKey entry_key(address entries,u64 index) on cpu {
    return unsafe_position<EntryKey>(offset(entries,index*size_of<EntryKey>()));
}
i32 compare_entries(EntryKey first,EntryKey second,address ids) on cpu {
    i32 path=compare_name(first.location.path,second.location.path);
    if (path!=i32(0)) { return path; }
    i32 root=compare_name(first.location.root,second.location.root);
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

void capture_owners(GraphPlan graph,CaptureSource source,address entries) on cpu
    requires nonzero(source.key) {
    address indices=graph.storage.captures;
    u64 index=0u64;
    while (index<graph.units) { put_word(indices,index,graph.units); index+=1u64; }
    address order=offset(entries,graph.entries*size_of<EntryKey>());
    u64 unit=0u64;
    u64 at=0u64;
    while (at<graph.entries) {
        address row=offset(entries,at*size_of<EntryKey>());
        if (source.key(source.context,unit,address_of(unsafe_position<EntryKey>(row).location))) {
            unsafe_position<EntryKey>(row).providers=range_at(graph.storage.providers,unit);
            unsafe_position<EntryKey>(row).unit=unit;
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

ProviderName provider_name_at(address rows,u64 index) on cpu {
    return unsafe_position<ProviderName>(offset(rows,index*size_of<ProviderName>()));
}

extern "C" bool capture_provider_before(address left,address right,address context) on cpu {
    ProviderName first=unsafe_position<ProviderName>(left);
    ProviderName second=unsafe_position<ProviderName>(right);
    i32 order=compare_name(first.name,second.name);
    return order==i32(0) ? first.input<second.input : order<i32(0);
}

extern "C" u64 lookup_capture_provider(ProviderNames providers,NameBytes name) on cpu {
    u64 first=0u64;
    u64 end=providers.count;
    while (first<end) {
        u64 middle=first+(end-first)/2u64;
        if (compare_name(provider_name_at(providers.rows,middle).name,name)<i32(0)) {
            first=middle+1u64;
        } else {
            end=middle;
        }
    }
    if (first<providers.count) {
        ProviderName selected=provider_name_at(providers.rows,first);
        if (compare_name(selected.name,name)==i32(0)) { return word(providers.ids,selected.input); }
    }
    return 18446744073709551615u64;
}

i32 capture_with_providers(address owner,GraphPlan graph,CaptureSource source,u64 unit,bool shared) on cpu
    requires nonzero(source.provider) requires nonzero(source.capture) {
    GraphRange providers=range_at(graph.storage.providers,unit);
    if (providers.count==0u64) {
        return source.capture(source.context,owner,unit,shared,ProviderNames(address(),0u64,graph.ids));
    }
    handle heap=GetProcessHeap();
    address rows=HeapAlloc(heap,0,providers.count*size_of<ProviderName>());
    if (rows==address()) { return i32(ERROR_NOT_ENOUGH_MEMORY); }
    u64 at=0u64;
    while (at<providers.count) {
        u64 input=providers.start+at;
        NameBytes name=source.provider(source.context,owner,word(graph.ids,input));
        unsafe_position<ProviderName>(offset(rows,at*size_of<ProviderName>()))=ProviderName(name,input);
        at+=1u64;
    }
    sort_rows<array<u64,3>>(rows,providers.count,address(),c_function(capture_provider_before));
    i32 status=source.capture(source.context,owner,unit,shared,ProviderNames(rows,providers.count,graph.ids));
    HeapFree(heap,0,rows);
    return status;
}

i32 capture_sources(address owner,u64 sources,CaptureSource source) on cpu
    requires nonzero(source.key) requires nonzero(source.provider) requires nonzero(source.capture) {
    GraphPlan graph=unsafe_position<GraphPlan>(owner);
    address indices=graph.storage.captures;
    bool grouped=graph.entries>1u64;
    if (grouped) {
        handle heap=GetProcessHeap();
        address entries=HeapAlloc(heap,0,graph.entries*(size_of<EntryKey>()+8u64));
        if (address_bits(entries)==0u64) { return i32(ERROR_NOT_ENOUGH_MEMORY); }
        capture_owners(graph,source,entries);
        HeapFree(heap,0,entries);
    }
    // The earliest original unit has filled its snapshot index before its
    // borrowers. Only owners and independent units read sources.
    u64 count=0u64;
    u64 unit=0u64;
    while (unit<sources) {
        u64 source_unit=grouped ? word(indices,unit) : graph.units;
        if (source_unit<unit) {
            put_word(indices,unit,word(indices,source_unit));
        } else {
            i32 status=capture_with_providers(owner,graph,source,unit,source_unit==unit);
            if (status!=i32(0)) { return status; }
            put_word(indices,unit,count);
            count+=1u64;
        }
        unit+=1u64;
    }
    return i32(0);
}
Visit visit_at(address visits,u64 index) on cpu {
    return unsafe_position<Visit>(offset(visits,index*size_of<Visit>()));
}
void put_visit(address visits,u64 index,Visit visit) on cpu {
    unsafe_position<Visit>(offset(visits,index*size_of<Visit>()))=visit;
}

GraphPlan failure(u64 status,u64 unit) on cpu {
    GraphStorage empty=GraphStorage(address(),address(),address(),address(),address(),address(),address(),address(),address(),address());
    return GraphPlan(address(),0u64,empty,0u64,0u64,0u64,status,unit,0u64);
}

void release_allocation(handle heap,address data) on cpu {
    if (data!=address()) { HeapFree(heap,0,data); }
}

GraphStorage allocate_storage(u64 units,u64 modules,handle heap) on cpu {
    u64 jobs=units+modules;
    u64 following=units*size_of<GraphRange>();
    u64 waiting=following+jobs*size_of<GraphRange>();
    u64 ready=waiting+jobs*8u64;
    u64 captures=ready+jobs*8u64;
    u64 contracts=captures+units*8u64;
    u64 interfaces=contracts+units*8u64;
    u64 stages=interfaces+units*8u64;
    u64 counts=stages+modules*8u64;
    address memory=HeapAlloc(heap,0,counts+size_of<ScheduleCounts>());
    if (memory==address()) {
        return GraphStorage(memory,memory,memory,memory,memory,memory,memory,memory,memory,memory);
    }
    return GraphStorage(memory,offset(memory,following),offset(memory,waiting),address(),
        offset(memory,ready),offset(memory,counts),offset(memory,captures),offset(memory,contracts),offset(memory,interfaces),offset(memory,stages));
}

GraphShape read_dependencies(GraphSource source,GraphInput input,GraphStorage output,address external_order) on cpu
    requires nonzero(source.row) requires nonzero(source.edge) {
    u64 unit=0u64;
    u64 at=0u64;
    u64 external_count=0u64;
    u64 entries=0u64;
    u64 modules=0u64;
    while (unit<source.count) {
        GraphRow row=source.row(source.units,unit);
        entries+=u64(entry_kind(row.kind));
        u64 contract=unit;
        if (separate_preparation(row.kind)) {
            contract=source.count+modules;
            put_word(output.stages,modules,unit);
            modules+=1u64;
        }
        put_word(output.contracts,unit,contract);
        u64 interface=contract;
        if (row.kind==GraphUnitKind::Module) {
            interface=source.count+modules;
            put_word(output.stages,modules,unit);
            modules+=1u64;
        }
        put_word(output.interfaces,unit,interface);
        unsafe_position<GraphUnit>(offset(input.units,unit*size_of<GraphUnit>()))=
            GraphUnit(GraphRange(at,row.count),row.kind);
        u64 index=0u64;
        while (index<row.count) {
            GraphEdge edge=row.kind==GraphUnitKind::Archive
                ? GraphEdge(word(row.dependencies,index),0u64)
                : source.edge(row.dependencies,index);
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
                        if (entry_kind(kind) || kind==GraphUnitKind::Archive) {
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
        if (row.kind==GraphUnitKind::Archive) {
            put_range(output.providers,index,GraphRange(providers.count,0u64));
            ordered+=1u64;
            continue;
        }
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

void record_link(address cursor,address followers,u64 producer,u64 consumer) on cpu {
    u64 index=word(cursor,producer);
    if (followers!=address()) { put_word(followers,index,consumer); }
    put_word(cursor,producer,index+1u64);
}

void schedule_links(GraphInput input,GraphStorage output,Providers providers,address cursor,address followers) on cpu {
    u64 unit=0u64;
    while (unit<input.count) {
        GraphUnit row=unit_at(input,unit);
        u64 contract=word(output.contracts,unit);
        u64 preparation_count=0u64;
        u64 publication_count=0u64;
        if (entry_kind(row.kind)) {
            // Source preparation reads the selected contracts, not their code.
            GraphRange ordered=range_at(output.providers,unit);
            u64 at=0u64;
            while (at<ordered.count) {
                u64 producer=word(providers.ids,ordered.start+at);
                if (producer<input.count) {
                    record_link(cursor,followers,word(output.contracts,producer),contract);
                    preparation_count+=1u64;
                    if (row.kind==GraphUnitKind::LinkedEntry) {
                        record_link(cursor,followers,producer,unit);
                        publication_count+=1u64;
                    }
                }
                at+=1u64;
            }
        } else {
            u64 interface=word(output.interfaces,unit);
            preparation_count=row.dependencies.count;
            u64 at=0u64;
            while (at<preparation_count) {
                u64 producer=edge_at(input,row.dependencies.start+at).index;
                u64 output_slot=row.kind==GraphUnitKind::Archive ? producer : word(output.contracts,producer);
                record_link(cursor,followers,output_slot,contract);
                if (interface!=contract) {
                    record_link(cursor,followers,word(output.interfaces,producer),interface);
                }
                at+=1u64;
            }
            if (interface!=contract) {
                put_word(output.waiting,interface,preparation_count);
                record_link(cursor,followers,interface,contract);
                preparation_count+=1u64;
            }
        }
        put_word(output.waiting,contract,preparation_count);
        if (contract!=unit) {
            record_link(cursor,followers,contract,unit);
            put_word(output.waiting,unit,publication_count+1u64);
        }
        unit+=1u64;
    }
}

bool write_schedule(GraphInput input,inout GraphStorage output,Scratch work,Providers providers,u64 jobs,handle heap) on cpu {
    compact_direct_dependencies(input,work.seen);
    u64 index=0u64;
    while (index<jobs) { put_word(work.states,index,0u64); index+=1u64; }
    schedule_links(input,output,providers,work.states,address());
    u64 start=0u64;
    u64 ready=0u64;
    index=0u64;
    while (index<jobs) {
        u64 count=word(work.states,index);
        put_range(output.following,index,GraphRange(start,count));
        put_word(work.states,index,start);
        start+=count;
        if (word(output.waiting,index)==0u64) {
            put_word(output.ready,ready,index);
            ready+=1u64;
        }
        index+=1u64;
    }
    if (start!=0u64) {
        output.followers=HeapAlloc(heap,0,start*8u64);
        if (output.followers==address()) { return false; }
        schedule_links(input,output,providers,work.states,output.followers);
    }
    unsafe_position<ScheduleCounts>(output.counts)=ScheduleCounts(ready,jobs);
    return true;
}

GraphPlan plan(GraphSource source) on cpu
    requires nonzero(source.row) requires nonzero(source.edge) {
    u64 edge_count=0u64;
    u64 modules=0u64;
    u64 unit=0u64;
    while (unit<source.count) {
        GraphRow row=source.row(source.units,unit);
        edge_count+=row.count;
        modules+=u64(separate_preparation(row.kind))+u64(row.kind==GraphUnitKind::Module);
        unit+=1u64;
    }
    handle heap=GetProcessHeap();
    u64 jobs=source.count+modules;
    GraphStorage output=allocate_storage(source.count,modules,heap);
    if (output.providers==address()) { return failure(ERROR_NOT_ENOUGH_MEMORY,0u64); }

    u64 stride=source.count*8u64;
    u64 unit_bytes=source.count*size_of<GraphUnit>();
    u64 edge_bytes=edge_count*size_of<GraphEdge>();
    u64 scratch=jobs*8u64+stride*3u64;
    address memory=HeapAlloc(heap,8,scratch+unit_bytes+edge_bytes+edge_count*8u64);
    if (memory==address()) {
        HeapFree(heap,0,output.providers);
        return failure(ERROR_NOT_ENOUGH_MEMORY,0u64);
    }
    address external_order=offset(memory,scratch+unit_bytes+edge_bytes);
    GraphInput input=GraphInput(offset(memory,scratch),offset(memory,scratch+unit_bytes),source.count);
    GraphShape shape=read_dependencies(source,input,output,external_order);
    Scratch work=Scratch(memory,offset(memory,jobs*8u64),offset(memory,jobs*8u64+stride),address());
    PlanStatus order=dependency_order(input,work);
    if (order.status!=0u64) {
        HeapFree(heap,0,memory);
        HeapFree(heap,0,output.providers);
        return failure(order.status,order.unit);
    }

    Providers providers=Providers(address(),0u64,0u64);
    if (index_externals(input,external_order,shape.external_edges,heap,providers)) {
        work.seen=HeapAlloc(heap,8,stride+providers.count*8u64);
        if (work.seen!=address() && expand_providers(input,output,work,heap,providers) &&
            write_schedule(input,output,work,providers,jobs,heap)) {
            HeapFree(heap,0,work.seen);
            HeapFree(heap,0,memory);
            return GraphPlan(providers.ids,providers.count,output,source.count,jobs,shape.entries,0u64,0u64,0u64);
        }
    }
    release_allocation(heap,work.seen);
    release_allocation(heap,providers.ids);
    HeapFree(heap,0,memory);
    HeapFree(heap,0,output.providers);
    return failure(ERROR_NOT_ENOUGH_MEMORY,0u64);
}

extern "C" void release_plan(address ids,GraphStorage storage) on cpu {
    handle heap=GetProcessHeap();
    release_allocation(heap,ids);
    release_allocation(heap,storage.followers);
    release_allocation(heap,storage.providers);
}

struct PreparationStatus { u64 kind; u64 unit; u64 detail; };

PreparationStatus prepare_units(u64 count,GraphPreparation host) on cpu
    requires nonzero(host.prepare) {
    OrderedTree destinations=OrderedTree(address(),0u64,0u64,0u64);
    bool multiple=count>1u64;
    u64 unit=0u64;
    PreparationStatus status=PreparationStatus(0u64,0u64,0u64);
    while (unit<count) {
        PreparedPath path=host.prepare(host.capture.context,unit,multiple);
        if (path.replace==address()) {
            status=PreparationStatus(HOST_ERROR,unit,0u64);
            break;
        }
        bool replace=true;
        if (multiple) {
            DestinationRegistration result=register_destination(address_of(destinations),path.data,path.units,unit);
            if (result.kind!=DestinationKind::Available) {
                if (result.kind==DestinationKind::MissingName) {
                    status=PreparationStatus(DESTINATION_NAME,unit,0u64);
                } else if (result.kind==DestinationKind::Conflict) {
                    status=PreparationStatus(DESTINATION_CONFLICT,unit,result.first);
                } else {
                    status=PreparationStatus(SYSTEM_ERROR,unit,u64(result.status));
                }
                break;
            }
            replace=result.exists!=0;
        }
        unsafe_position<bool>(path.replace)=replace;
        unit+=1u64;
    }
    release_destinations(address_of(destinations));
    return status;
}

extern "C" GraphPlan prepare_graph(GraphSource source,GraphPreparation host) on cpu
    requires nonzero(source.row) requires nonzero(source.edge)
    requires nonzero(host.capture.key) requires nonzero(host.capture.provider) requires nonzero(host.capture.capture)
    requires nonzero(host.prepare) requires nonzero(host.header) {
    GraphPlan graph=plan(source);
    if (graph.status!=0u64) { return graph; }
    PreparationStatus problem=prepare_units(source.count,host);
    if (problem.kind==0u64) {
        u64 index=0u64;
        while (index<source.sources && host.header(host.capture.context,index)) { index+=1u64; }
        if (index==source.sources) {
            i32 status=capture_sources(address_of(graph),source.sources,host.capture);
            if (status==i32(0)) { return graph; }
            problem=PreparationStatus(SYSTEM_ERROR,0u64,u64(u32(status)));
        } else {
            problem=PreparationStatus(HOST_ERROR,index,0u64);
        }
    }
    release_plan(graph.ids,graph.storage);
    graph=failure(problem.kind,problem.unit);
    graph.detail=problem.detail;
    return graph;
}

extern "C" u32 run_graph(address owner,address context,u64 capacity,handle done,GraphOutput output,GraphJoin host) on cpu
    requires nonzero(host.join) requires nonzero(host.drop_output) {
    GraphPlan graph=unsafe_position<GraphPlan>(owner);
    let storage=graph.storage;
    WorkQueue queue=WorkQueue(storage.ready,storage.waiting,storage.following,storage.followers,storage.counts,
        storage.stages,graph.units);
    WorkState state=WorkState(queue,0u64,0u64,0xffffffffffffffffu64,output.slots,output.stride,output.error,done);
    // The host's scoped worker operation returns after every borrower ends.
    host.join(context,address_of(state),graph.jobs<capacity ? graph.jobs : capacity);
    return finish_work(address_of(state),graph.units,graph.jobs,host.drop_output);
}
