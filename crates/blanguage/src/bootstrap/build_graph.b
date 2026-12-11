module bootstrap.build_graph;
import blink.windows.memory;
import bootstrap.build_schedule;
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

struct GraphRange { u64 start; u64 count; };
struct GraphSource { address rows; u64 row_count; address edges; u64 edge_count; };
struct GraphStorage { address providers; address captures; address contracts; address interfaces; address queue; };
struct GraphPlan {
    address ids; u64 count; GraphStorage storage;
    u64 units; u64 jobs; u64 entries; u64 externals; u64 status; u64 unit; u64 detail;
};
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

void capture_owners(GraphPlan graph,address entry_keys,address entries) on cpu {
    address indices=graph.storage.captures;
    u64 index=0u64;
    while (index<graph.units) { put_word(indices,index,graph.units); index+=1u64; }
    address order=offset(entries,graph.entries*size_of<EntryKey>());
    u64 unit=0u64;
    u64 at=0u64;
    while (unit<graph.units && at<graph.entries) {
        CapturePath loc=unsafe_position<CapturePath>(offset(entry_keys,unit*size_of<CapturePath>()));
        if (address_bits(loc.path.bytes)!=0u64) {
            address row=offset(entries,at*size_of<EntryKey>());
            unsafe_position<EntryKey>(row)=EntryKey(loc,range_at(graph.storage.providers,unit),unit);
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

extern "C" CapturePlan plan_captures(address plan,address entry_keys,address provider_names) on cpu {
    GraphPlan graph=unsafe_position<GraphPlan>(plan);
    address indices=graph.storage.captures;
    bool grouped=graph.entries>1u64;
    handle heap=GetProcessHeap();
    if (grouped) {
        address entries=HeapAlloc(heap,0,graph.entries*(size_of<EntryKey>()+8u64));
        if (address_bits(entries)==0u64) { return CapturePlan(address(),0u64,address(),0u64,i32(ERROR_NOT_ENOUGH_MEMORY)); }
        capture_owners(graph,entry_keys,entries);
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
        return CapturePlan(address(),0u64,address(),0u64,i32(ERROR_NOT_ENOUGH_MEMORY));
    }
    address rows=total_providers==0u64 ? address() : HeapAlloc(heap,0,total_providers*size_of<ProviderName>());
    if (total_providers!=0u64 && rows==address()) {
        if (tasks!=address()) { HeapFree(heap,0,tasks); }
        return CapturePlan(address(),0u64,address(),0u64,i32(ERROR_NOT_ENOUGH_MEMORY));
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
            if (providers.count!=0u64) {
                fill_unit_providers(graph,provider_names,providers,offset(rows,row_cursor*size_of<ProviderName>()));
            }
            unsafe_position<CaptureTask>(offset(tasks,task_cursor*size_of<CaptureTask>()))=
                CaptureTask(unit,row_cursor,providers.count,u32(source_unit==unit));
            put_word(indices,unit,task_cursor);
            row_cursor+=providers.count;
            task_cursor+=1u64;
        }
        unit+=1u64;
    }
    return CapturePlan(tasks,task_count,rows,total_providers,i32(0));
}

extern "C" void release_capture_plan(CapturePlan plan) on cpu {
    handle heap=GetProcessHeap();
    if (plan.tasks!=address()) { HeapFree(heap,0,plan.tasks); }
    if (plan.providers!=address()) { HeapFree(heap,0,plan.providers); }
}
Visit visit_at(address visits,u64 index) on cpu {
    return unsafe_position<Visit>(offset(visits,index*size_of<Visit>()));
}
void put_visit(address visits,u64 index,Visit visit) on cpu {
    unsafe_position<Visit>(offset(visits,index*size_of<Visit>()))=visit;
}

GraphPlanHandle failure(u64 status,u64 unit) on cpu {
    return GraphPlanHandle(address(),address(),0u64,0u64,0u64,status,unit,0u64);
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
        GraphRow row=unsafe_position<GraphRow>(offset(source.rows,unit*size_of<GraphRow>()));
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

extern "C" GraphPlanHandle plan_graph(address rows,u64 row_count,address edges,u64 edge_count,u32 device) on cpu {
    GraphSource source=GraphSource(rows,row_count,edges,edge_count);
    u64 modules=0u64;
    u64 unit=0u64;
    while (unit<source.row_count) {
        GraphRow row=unsafe_position<GraphRow>(offset(source.rows,unit*size_of<GraphRow>()));
        modules+=u64(separate_preparation(row.kind))+u64(row.kind==GraphUnitKind::Module);
        unit+=1u64;
    }
    handle heap=GetProcessHeap();
    u64 jobs=source.row_count+modules;
    GraphStorage output=allocate_storage(source.row_count,jobs,heap,device);
    if (output.providers==address()) { return failure(ERROR_NOT_ENOUGH_MEMORY,0u64); }

    u64 stride=source.row_count*8u64;
    u64 unit_bytes=source.row_count*size_of<GraphUnit>();
    u64 edge_bytes=source.edge_count*size_of<GraphEdge>();
    u64 scratch=jobs*8u64+stride*3u64;
    address memory=HeapAlloc(heap,8,scratch+unit_bytes+edge_bytes+source.edge_count*8u64);
    if (memory==address()) {
        release_plan_buffers(address(),output);
        return failure(ERROR_NOT_ENOUGH_MEMORY,0u64);
    }
    address external_order=offset(memory,scratch+unit_bytes+edge_bytes);
    GraphInput input=GraphInput(offset(memory,scratch),offset(memory,scratch+unit_bytes),source.row_count);
    GraphShape shape=read_dependencies(source,input,output,external_order);
    Scratch work=Scratch(memory,offset(memory,jobs*8u64),offset(memory,jobs*8u64+stride),address());
    PlanStatus order=dependency_order(input,work);
    if (order.status!=0u64) {
        HeapFree(heap,0,memory);
        release_plan_buffers(address(),output);
        return failure(order.status,order.unit);
    }

    Providers providers=Providers(address(),0u64,0u64);
    if (index_externals(input,external_order,shape.external_edges,heap,providers)) {
        u64 externals=providers.count;
        work.seen=HeapAlloc(heap,8,stride+externals*8u64);
        if (work.seen!=address() && expand_providers(input,output,work,heap,providers) &&
            write_schedule(input,output,work,providers,source.edge_count,modules)) {
            HeapFree(heap,0,work.seen);
            HeapFree(heap,0,memory);
            address boxed=HeapAlloc(heap,0,size_of<GraphPlan>());
            if (boxed!=address()) {
                unsafe_position<GraphPlan>(boxed)=GraphPlan(providers.ids,providers.count,output,source.row_count,jobs,shape.entries,externals,0u64,0u64,0u64);
                return GraphPlanHandle(boxed,providers.ids,source.row_count,jobs,externals,0u64,0u64,0u64);
            }
            release_plan_buffers(providers.ids,output);
            return failure(ERROR_NOT_ENOUGH_MEMORY,0u64);
        }
    }
    release_allocation(heap,work.seen);
    release_allocation(heap,providers.ids);
    HeapFree(heap,0,memory);
    release_plan_buffers(address(),output);
    return failure(ERROR_NOT_ENOUGH_MEMORY,0u64);
}

extern "C" GraphUnitSlots graph_unit_slots(address plan,u64 unit) on cpu {
    GraphPlan graph=unsafe_position<GraphPlan>(plan);
    GraphRange deps=range_at(graph.storage.providers,unit);
    address dep_ptr=deps.count==0u64 ? address() : offset(graph.ids,deps.start*8u64);
    return GraphUnitSlots(dep_ptr,deps.count,word(graph.storage.contracts,unit),
        word(graph.storage.interfaces,unit),word(graph.storage.captures,unit));
}

extern "C" void release_plan(address plan) on cpu {
    if (plan==address()) { return; }
    GraphPlan graph=unsafe_position<GraphPlan>(plan);
    release_plan_buffers(graph.ids,graph.storage);
    HeapFree(GetProcessHeap(),0,plan);
}

extern "C" PreparationStatus register_destinations(address paths,u64 count,address replace_out) on cpu {
    if (count<=1u64) {
        if (count==1u64) { unsafe_position<u8>(replace_out)=u8(1); }
        return PreparationStatus(0u64,0u64,0u64);
    }
    OrderedTree destinations=OrderedTree(address(),0u64,0u64,0u64);
    u64 unit=0u64;
    PreparationStatus status=PreparationStatus(0u64,0u64,0u64);
    while (unit<count) {
        DestinationPath path=unsafe_position<DestinationPath>(offset(paths,unit*size_of<DestinationPath>()));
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
        unsafe_position<u8>(offset(replace_out,unit))=u8(result.exists!=0);
        unit+=1u64;
    }
    release_destinations(address_of(destinations));
    return status;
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
