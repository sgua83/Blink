module bootstrap.build_schedule;
import blink.windows.memory;
import blink.windows.native_rows;
import blink.windows.system;
import blink.windows.error;
import blink.windows.environment;

address schedule_realloc(address storage,u64 bytes) on cpu {
    let heap=GetProcessHeap();
    return storage==address() ? HeapAlloc(heap,0,bytes) : HeapReAlloc(heap,0,storage,bytes);
}

address offset(address data,u64 bytes) on cpu {
    return unsafe_address(address_bits(data)+bytes);
}
u64 word(address data,u64 index) on cpu {
    return unsafe_position<u64>(offset(data,index*8u64));
}
void put_word(address data,u64 index,u64 value) on cpu {
    unsafe_position<u64>(offset(data,index*8u64))=value;
}
u64 priority_pack(u64 depth,u64 downstream,u64 local) on cpu {
    let d=min(depth,16777215u64);
    let f=min(downstream,16777215u64);
    let l=min(local,65535u64);
    return (d<<40u64)|(f<<16u64)|l;
}

u32 ready_stage(BuildWork work) on cpu {
    if (work==BuildWork::ModuleObject || work==BuildWork::ModuleCode
        || work==BuildWork::ModuleContractRecord) { return 0; }
    return work==BuildWork::SourceDeclarations ? 2 : 1;
}

bool ready_before(address rows,u64 left,u64 right,u32 device) on cpu {
    let first=unsafe_position<BuildRow>(offset(rows,left*size_of<BuildRow>()));
    let second=unsafe_position<BuildRow>(offset(rows,right*size_of<BuildRow>()));
    if (first.priority!=second.priority) { return first.priority>second.priority; }
    if (device!=0) {
        let first_gpu=first.node.work==BuildWork::ModuleViewFunction;
        let second_gpu=second.node.work==BuildWork::ModuleViewFunction;
        if (first_gpu!=second_gpu) { return first_gpu; }
    }
    let first_stage=ready_stage(first.node.work);
    let second_stage=ready_stage(second.node.work);
    return first_stage==second_stage ? left<right : first_stage<second_stage;
}

u64 take_ready(address queue) on cpu {
    let rows=unsafe_position<WorkQueue>(queue).rows;
    let ready=unsafe_position<WorkQueue>(queue).ready;
    let device=unsafe_position<WorkQueue>(queue).device;
    let count=unsafe_position<WorkQueue>(queue).ready_count-1u64;
    unsafe_position<WorkQueue>(queue).ready_count=count;
    u64 unit=word(ready,0u64);
    u64 last=word(ready,count);
    u64 hole=0u64;
    u64 child=1u64;
    while (child<count) {
        u64 right=child+1u64;
        if (right<count && ready_before(rows,word(ready,right),word(ready,child),device)) { child=right; }
        u64 next=word(ready,child);
        if (!ready_before(rows,next,last,device)) { break; }
        put_word(ready,hole,next);
        hole=child;
        child=hole*2u64+1u64;
    }
    put_word(ready,hole,last);
    return unit;
}

void push_ready(address queue,inout u64 count,u64 unit) on cpu {
    let rows=unsafe_position<WorkQueue>(queue).rows;
    let ready=unsafe_position<WorkQueue>(queue).ready;
    let device=unsafe_position<WorkQueue>(queue).device;
    u64 hole=count;
    count+=1u64;
    while (hole>0u64) {
        u64 parent=(hole-1u64)/2u64;
        u64 next=word(ready,parent);
        if (!ready_before(rows,unit,next,device)) { break; }
        put_word(ready,hole,next);
        hole=parent;
    }
    put_word(ready,hole,unit);
}

const u64 NO_UNIT=0xffffffffffffffffu64;

// Once published, this waiting count is no longer needed.
const u64 PUBLISHED=0xffffffffffffffffu64;

struct BuildRow { BuildNode node; u64 waiting; u64 first; u64 priority; };
struct BuildEdge { u64 consumer; u64 next; };
struct WorkQueue {
    address rows;
    address edges;
    address ready;
    address priority_scratch;
    u64 priority_capacity;
    u64 jobs;
    u64 capacity;
    u64 edge_count;
    u64 edge_capacity;
    u64 ready_count;
    u64 unfinished;
    u32 device;
};

address reserve_priority_scratch(address queue,u64 bytes) on cpu {
    let capacity=unsafe_position<WorkQueue>(queue).priority_capacity;
    if (bytes<=capacity) { return unsafe_position<WorkQueue>(queue).priority_scratch; }
    let next=bytes>capacity*2u64 ? bytes : capacity*2u64;
    let scratch=schedule_realloc(unsafe_position<WorkQueue>(queue).priority_scratch,next);
    if (scratch==address()) { return address(); }
    unsafe_position<WorkQueue>(queue).priority_scratch=scratch;
    unsafe_position<WorkQueue>(queue).priority_capacity=next;
    return scratch;
}

address build_row(address queue,u64 index) on cpu {
    let rows=unsafe_position<WorkQueue>(queue).rows;
    return offset(rows,index*size_of<BuildRow>());
}

bool reserve_build_nodes(address queue,u64 required) on cpu {
    let capacity=unsafe_position<WorkQueue>(queue).capacity;
    if (required<=capacity) { return true; }
    let next=required>capacity*2u64 ? required : capacity*2u64;
    let rows=schedule_realloc(unsafe_position<WorkQueue>(queue).rows,next*size_of<BuildRow>());
    if (rows==address()) { return false; }
    unsafe_position<WorkQueue>(queue).rows=rows;
    let ready=schedule_realloc(unsafe_position<WorkQueue>(queue).ready,next*8u64);
    if (ready==address()) { return false; }
    unsafe_position<WorkQueue>(queue).ready=ready;
    unsafe_position<WorkQueue>(queue).capacity=next;
    return true;
}

extern "C" bool reserve_build_edges(address queue,u64 required) on cpu {
    let capacity=unsafe_position<WorkQueue>(queue).edge_capacity;
    if (required<=capacity) { return true; }
    let next=required>capacity*2u64 ? required : capacity*2u64;
    let edges=schedule_realloc(unsafe_position<WorkQueue>(queue).edges,next*size_of<BuildEdge>());
    if (edges==address()) { return false; }
    unsafe_position<WorkQueue>(queue).edges=edges;
    unsafe_position<WorkQueue>(queue).edge_capacity=next;
    return true;
}

extern "C" address create_build_queue(u64 jobs,u32 device) on cpu {
    let queue=HeapAlloc(GetProcessHeap(),0,size_of<WorkQueue>());
    if (queue==address()) { return queue; }
    unsafe_position<WorkQueue>(queue)=WorkQueue(address(),address(),address(),address(),0u64,jobs,0u64,0u64,0u64,0u64,jobs,device);
    if (!reserve_build_nodes(queue,jobs)) {
        release_build_queue(queue);
        return address();
    }
    return queue;
}

extern "C" void release_build_queue(address queue) on cpu {
    let data=unsafe_position<WorkQueue>(queue);
    free_bytes(data.rows);
    free_bytes(data.edges);
    free_bytes(data.ready);
    free_bytes(data.priority_scratch);
    free_bytes(queue);
}

extern "C" void set_build_node(address queue,u64 index,BuildNode node) on cpu {
    unsafe_position<BuildRow>(build_row(queue,index))=BuildRow(node,0u64,NO_UNIT,0u64);
}

extern "C" void link_build_nodes(address queue,u64 producer,u64 consumer) on cpu {
    let index=unsafe_position<WorkQueue>(queue).edge_count;
    let edges=unsafe_position<WorkQueue>(queue).edges;
    let row=build_row(queue,producer);
    let target=build_row(queue,consumer);
    unsafe_position<BuildEdge>(offset(edges,index*size_of<BuildEdge>()))=
        BuildEdge(consumer,unsafe_position<BuildRow>(row).first);
    unsafe_position<BuildRow>(row).first=index;
    unsafe_position<BuildRow>(target).waiting+=1u64;
    unsafe_position<WorkQueue>(queue).edge_count=index+1u64;
}

void compute_build_priorities(address queue) on cpu {
    let data=unsafe_position<WorkQueue>(queue);
    let jobs=data.jobs;
    if (jobs==0u64) { return; }
    address scratch=reserve_priority_scratch(queue,jobs*32u64);
    if (scratch==address()) { return; }
    address indeg=scratch;
    address order=offset(scratch,jobs*8u64);
    address depth=offset(order,jobs*8u64);
    address fanout=offset(depth,jobs*8u64);
    u64 tail=0u64;
    u64 i=0u64;
    while (i<jobs) {
        let wait=unsafe_position<BuildRow>(build_row(queue,i)).waiting;
        put_word(indeg,i,wait);
        put_word(depth,i,0u64);
        put_word(fanout,i,0u64);
        if (wait==0u64) {
            put_word(order,tail,i);
            tail+=1u64;
        }
        i+=1u64;
    }
    u64 head=0u64;
    while (head<tail) {
        let u=word(order,head);
        head+=1u64;
        u64 edge=unsafe_position<BuildRow>(build_row(queue,u)).first;
        while (edge!=NO_UNIT) {
            let link=unsafe_position<BuildEdge>(offset(data.edges,edge*size_of<BuildEdge>()));
            let rem=word(indeg,link.consumer)-1u64;
            put_word(indeg,link.consumer,rem);
            if (rem==0u64) {
                put_word(order,tail,link.consumer);
                tail+=1u64;
            }
            edge=link.next;
        }
    }
    u64 k=tail;
    while (k>0u64) {
        k-=1u64;
        let u=word(order,k);
        let row=build_row(queue,u);
        let source=unsafe_position<BuildRow>(row).node.source;
        u64 max_depth=0u64;
        u64 down=0u64;
        u64 edge=unsafe_position<BuildRow>(row).first;
        while (edge!=NO_UNIT) {
            let link=unsafe_position<BuildEdge>(offset(data.edges,edge*size_of<BuildEdge>()));
            let v=link.consumer;
            let v_source=unsafe_position<BuildRow>(build_row(queue,v)).node.source;
            let cross=u64(source!=v_source);
            let cand=word(depth,v)+cross;
            if (cand>max_depth) { max_depth=cand; }
            let sub=word(fanout,v);
            if (cross!=0u64) {
                down+=1u64+min(sub,16777215u64);
            } else if (sub>down) {
                down=sub;
            }
            edge=link.next;
        }
        let clamped=min(down,16777215u64);
        put_word(depth,u,max_depth);
        put_word(fanout,u,clamped);
        unsafe_position<BuildRow>(row).priority=priority_pack(max_depth,clamped,0u64);
    }
}

void propagate_child_priorities(address queue,u64 first,u64 count) on cpu {
    if (count<=1u64) { return; }
    address scratch=reserve_priority_scratch(queue,count*24u64);
    if (scratch==address()) { return; }
    let edges=unsafe_position<WorkQueue>(queue).edges;
    let end=first+count;
    address indeg=scratch;
    address order=offset(scratch,count*8u64);
    address local=offset(order,count*8u64);
    u64 tail=0u64;
    u64 i=0u64;
    while (i<count) {
        let wait=unsafe_position<BuildRow>(build_row(queue,first+i)).waiting;
        put_word(indeg,i,wait);
        put_word(local,i,0u64);
        if (wait==0u64) {
            put_word(order,tail,i);
            tail+=1u64;
        }
        i+=1u64;
    }
    u64 head=0u64;
    while (head<tail) {
        let u=word(order,head);
        head+=1u64;
        u64 edge=unsafe_position<BuildRow>(build_row(queue,first+u)).first;
        while (edge!=NO_UNIT) {
            let link=unsafe_position<BuildEdge>(offset(edges,edge*size_of<BuildEdge>()));
            if (link.consumer>=first && link.consumer<end) {
                let c=link.consumer-first;
                let rem=word(indeg,c)-1u64;
                put_word(indeg,c,rem);
                if (rem==0u64) {
                    put_word(order,tail,c);
                    tail+=1u64;
                }
            }
            edge=link.next;
        }
    }
    u64 k=tail;
    while (k>0u64) {
        k-=1u64;
        let u=word(order,k);
        let row=build_row(queue,first+u);
        u64 max_local=0u64;
        u64 edge=unsafe_position<BuildRow>(row).first;
        while (edge!=NO_UNIT) {
            let link=unsafe_position<BuildEdge>(offset(edges,edge*size_of<BuildEdge>()));
            if (link.consumer>=first && link.consumer<end) {
                let cand=word(local,link.consumer-first)+1u64;
                if (cand>max_local) { max_local=cand; }
            }
            edge=link.next;
        }
        if (max_local!=0u64) {
            put_word(local,u,max_local);
            let base=(unsafe_position<BuildRow>(row).priority>>16u64)<<16u64;
            unsafe_position<BuildRow>(row).priority=base|min(max_local,65535u64);
        }
    }
}

extern "C" void activate_build_queue(address queue) on cpu {
    compute_build_priorities(queue);
    let data=unsafe_position<WorkQueue>(queue);
    u64 count=0u64;
    u64 index=0u64;
    while (index<data.jobs) {
        if (unsafe_position<BuildRow>(build_row(queue,index)).waiting==0u64) {
            push_ready(queue,count,index);
        }
        index+=1u64;
    }
    unsafe_position<WorkQueue>(queue).ready_count=count;
}

void finish_build_node(address queue,u64 index,u64 publication) on cpu {
    let data=unsafe_position<WorkQueue>(queue);
    u64 count=data.ready_count;
    u64 completed=index;
    while (completed!=NO_UNIT) {
        let row=build_row(queue,completed);
        u64 edge=unsafe_position<BuildRow>(row).first;
        unsafe_position<BuildRow>(row).waiting=PUBLISHED;
        unsafe_position<WorkQueue>(queue).unfinished-=1u64;
        completed=NO_UNIT;
        while (edge!=NO_UNIT) {
            let link=unsafe_position<BuildEdge>(offset(data.edges,edge*size_of<BuildEdge>()));
            let follower=build_row(queue,link.consumer);
            let waiting=unsafe_position<BuildRow>(follower).waiting-1u64;
            unsafe_position<BuildRow>(follower).waiting=waiting;
            if (waiting==0u64) {
                // Only the owning module's prepared contract is published by its last record.
                if (link.consumer==publication) { completed=publication; }
                else { push_ready(queue,count,link.consumer); }
            }
            edge=link.next;
        }
    }
    unsafe_position<WorkQueue>(queue).ready_count=count;
}

void retain_failure(address owner,u64 rank,u64 order,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error) {
    let previous=unsafe_position<WorkState>(owner).failure;
    if (rank<previous || (rank==previous && order<unsafe_position<WorkState>(owner).failure_order)) {
        let destination=unsafe_position<WorkState>(owner).error;
        if (previous!=NO_UNIT) { host.drop_error(destination); }
        host.move_error(destination,error);
        unsafe_position<WorkState>(owner).failure=rank;
        unsafe_position<WorkState>(owner).failure_order=order;
    } else {
        host.drop_error(error);
    }
}

bool work_pending(address owner) on cpu {
    let queue=unsafe_position<WorkState>(owner).queue;
    return unsafe_position<WorkState>(owner).failure==NO_UNIT
        && unsafe_position<WorkQueue>(queue).unfinished!=0u64;
}

void notify_work(address owner) on cpu {
    let finished=!work_pending(owner);
    let waiters=unsafe_position<WorkState>(owner).waiters;
    if (waiters!=0u64) {
        let queue=unsafe_position<WorkState>(owner).queue;
        let ready=unsafe_position<WorkQueue>(queue).ready_count;
        if (finished || ready>=waiters) {
            WakeAllConditionVariable(address_of(unsafe_position<WorkState>(owner).changed));
        } else if (ready!=0u64) {
            let changed=address_of(unsafe_position<WorkState>(owner).changed);
            u64 wake=0u64;
            while (wake<ready) {
                WakeConditionVariable(changed);
                wake+=1u64;
            }
        }
    }
    let done=unsafe_position<WorkState>(owner).done;
    if (finished && done!=unsafe_handle(0u64)) { finish_jobserver_batch(done); }
}

bool register_children(address queue,u64 contract,BuildNode parent,WorkResult result) on cpu {
    bool emission=result.completion==WorkCompletion::PrepareEmission;
    BuildWork primary=emission ? BuildWork::ModuleContractRecord : BuildWork::SourceCheck;
    BuildWork secondary=emission ? BuildWork::ModuleCode : BuildWork::ModuleBinding;
    if (result.completion==WorkCompletion::PublishInstanceInputs) { secondary=BuildWork::ModuleInstance; }
    if (result.completion==WorkCompletion::PrepareViews) { secondary=BuildWork::ModuleView; }
    if (result.completion==WorkCompletion::PrepareViewFunctions) { secondary=BuildWork::ModuleViewFunction; }
    let count=result.checks+result.children;
    let first=unsafe_position<WorkQueue>(queue).jobs;
    let end=first+count;
    let edges=unsafe_position<WorkQueue>(queue).edge_count+count+result.dependency_count;
    if (!reserve_build_nodes(queue,end) || !reserve_build_edges(queue,edges)) { return false; }
    let contract_priority=unsafe_position<BuildRow>(build_row(queue,contract)).priority;
    let object_priority=unsafe_position<BuildRow>(build_row(queue,parent.source)).priority;
    u64 ready_count=unsafe_position<WorkQueue>(queue).ready_count;
    u64 index=0u64;
    while (index<count) {
        let child=first+index;
        bool first_group=index<result.checks;
        let work=first_group ? BuildNode(parent.source,primary,index,0u64)
            : BuildNode(parent.source,secondary,index-result.checks,parent.detail);
        set_build_node(queue,child,work);
        let leaf_code=emission && !first_group;
        unsafe_position<BuildRow>(build_row(queue,child)).priority=
            leaf_code ? object_priority : contract_priority;
        link_build_nodes(queue,child,leaf_code ? parent.source : contract);
        index+=1u64;
    }
    index=0u64;
    while (index<result.dependency_count) {
        let edge=unsafe_position<WorkDependency>(offset(result.dependencies,index*size_of<WorkDependency>()));
        link_build_nodes(queue,first+edge.producer,first+edge.consumer);
        index+=1u64;
    }
    if (result.dependency_count!=0u64) {
        propagate_child_priorities(queue,first,count);
    }
    index=first;
    while (index<end) {
        if (unsafe_position<BuildRow>(build_row(queue,index)).waiting==0u64) {
            push_ready(queue,ready_count,index);
        }
        index+=1u64;
    }
    unsafe_position<WorkQueue>(queue).ready_count=ready_count;
    unsafe_position<WorkQueue>(queue).jobs=end;
    unsafe_position<WorkQueue>(queue).unfinished+=count;
    return true;
}

void finish_work_step(address owner,address queue,u64 index,BuildNode node,WorkResult result,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error) requires nonzero(host.system_error) {
    if (result.completion==WorkCompletion::Failed) {
        let order=node.work==BuildWork::SourceCheck ? node.detail+1u64 : 0u64;
        retain_failure(owner,node.source+1u64,order,error,host);
        unsafe_position<WorkQueue>(queue).unfinished-=1u64;
    } else {
        let contracts=unsafe_position<WorkState>(owner).contracts;
        let join=result.completion==WorkCompletion::PrepareViewFunctions ? index : word(contracts,node.source);
        if (result.checks+result.children!=0u64 && !register_children(queue,join,node,result)) {
            host.system_error(error,8);
            retain_failure(owner,node.source+1u64,0u64,error,host);
        }
        if (result.completion==WorkCompletion::BindModule || result.completion==WorkCompletion::PrepareViews
            || result.completion==WorkCompletion::PrepareViewFunctions
            || (result.completion==WorkCompletion::PrepareEmission && result.checks!=0u64)) { return; }
        let publication=node.work==BuildWork::ModuleContractRecord ? word(contracts,node.source) : NO_UNIT;
        finish_build_node(queue,index,publication);
    }
}

extern "C" void fail_worker_start(address owner,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error) {
    let lock=address_of(unsafe_position<WorkState>(owner).lock);
    AcquireSRWLockExclusive(lock);
    retain_failure(owner,0u64,0u64,error,host);
    notify_work(owner);
    ReleaseSRWLockExclusive(lock);
}

extern "C" void publish_work(address owner,u64 index,WorkResult result,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error) requires nonzero(host.system_error) {
    let lock=address_of(unsafe_position<WorkState>(owner).lock);
    let queue=unsafe_position<WorkState>(owner).queue;
    AcquireSRWLockExclusive(lock);
    if (result.completion==WorkCompletion::Resume) {
        // The producer finished the wait. The original row still owes its result.
        if (work_pending(owner)) {
            push_ready(queue,unsafe_position<WorkQueue>(queue).ready_count,index);
        }
    } else {
        let node=unsafe_position<BuildRow>(build_row(queue,index)).node;
        finish_work_step(owner,queue,index,node,result,error,host);
    }
    unsafe_position<WorkState>(owner).in_flight-=1u64;
    notify_work(owner);
    ReleaseSRWLockExclusive(lock);
}

extern "C" void run_worker(address owner,address context,address error,handle semaphore,WorkHost host) on cpu
 requires nonzero(host.execute) requires nonzero(host.move_error)
 requires nonzero(host.drop_error) requires nonzero(host.system_error) {
    let lock=address_of(unsafe_position<WorkState>(owner).lock);
    let changed=address_of(unsafe_position<WorkState>(owner).changed);
    let queue=unsafe_position<WorkState>(owner).queue;
    let outputs=unsafe_position<WorkState>(owner).outputs;
    let stride=unsafe_position<WorkState>(owner).stride;
    let done=unsafe_position<WorkState>(owner).done;

    AcquireSRWLockExclusive(lock);
    while (work_pending(owner) || unsafe_position<WorkState>(owner).in_flight!=0u64) {
        if (!work_pending(owner) || unsafe_position<WorkQueue>(queue).ready_count==0u64) {
            unsafe_position<WorkState>(owner).waiters+=1u64;
            let slept=SleepConditionVariableSRW(changed,lock,INFINITE,0);
            unsafe_position<WorkState>(owner).waiters-=1u64;
            if (slept==0) {
                host.system_error(error,GetLastError());
                retain_failure(owner,0u64,0u64,error,host);
                notify_work(owner);
            }
            continue;
        }
        if (semaphore!=unsafe_handle(0u64)) {
            ReleaseSRWLockExclusive(lock);
            let permit=wait_jobserver_batch(done,semaphore);
            AcquireSRWLockExclusive(lock);
            if (permit.status!=0) {
                host.system_error(error,permit.status);
                retain_failure(owner,0u64,0u64,error,host);
                notify_work(owner);
                break;
            }
            if (permit.acquired==0) { break; }
            if (!work_pending(owner) || unsafe_position<WorkQueue>(queue).ready_count==0u64) {
                release_jobserver_permit(semaphore);
                continue;
            }
        }
        let index=take_ready(queue);
        let node=unsafe_position<BuildRow>(build_row(queue,index)).node;
        let output=index<unsafe_position<WorkState>(owner).initial_jobs ? offset(outputs,index*stride) : address();
        unsafe_position<WorkState>(owner).in_flight+=1u64;
        ReleaseSRWLockExclusive(lock);
        // The executor publishes after producing the result, even after this call returns.
        host.execute(owner,context,index,node,outputs,output,error,semaphore);
        AcquireSRWLockExclusive(lock);
    }
    ReleaseSRWLockExclusive(lock);
}

extern "C" u32 finish_work(address owner,u64 units,u64 jobs,cfn<void,address> drop_output) on cpu
 requires nonzero(drop_output) {
    let state=unsafe_position<WorkState>(owner);
    bool failed=state.failure!=NO_UNIT;
    u64 index=failed ? 0u64 : units;
    while (index<jobs) {
        if (unsafe_position<BuildRow>(build_row(state.queue,index)).waiting==PUBLISHED) {
            drop_output(offset(state.outputs,index*state.stride));
        }
        index+=1u64;
    }
    return u32(failed);
}

extern "C" void compile_native_emission(EmissionInputs inputs,address context,ResourceHost host) on cpu
 requires nonzero(host.prepare_gpu) requires nonzero(host.compile)
 requires nonzero(host.emit_cpu) requires nonzero(host.emit_gpu) {
    u64 count=inputs.program_count;
    if(count==0u64 && inputs.root==0 && inputs.functions==0u64){return;}
    u64 program_size=size_of<ResourceProgram>();
    u64 prepared_size=size_of<PreparedGpu>();
    u64 job_size=size_of<ResourceJob>();

    u64 cpu_stages=0u64;
    u64 gpu_count=0u64;
    u64 index=0u64;
    while(index<count){
        ResourceProgram current=unsafe_position<ResourceProgram>(offset(inputs.programs,index*program_size));
        if(current.work==ResourceWork::Cpu){cpu_stages+=current.stages;}
        else{gpu_count+=1u64;}
        index+=1u64;
    }

    address prepared_buf=gpu_count==0u64 ? address() : alloc_bytes(gpu_count*prepared_size);
    u64 gpu_stages=0u64;
    u64 gpu_idx=0u64;
    index=0u64;
    while(index<count){
        ResourceProgram current=unsafe_position<ResourceProgram>(offset(inputs.programs,index*program_size));
        if(current.work==ResourceWork::Gpu){
            PreparedGpu prepared=host.prepare_gpu(context,index);
            unsafe_position<PreparedGpu>(offset(prepared_buf,gpu_idx*prepared_size))=prepared;
            // A page error occupies the program's first work position.
            gpu_stages+=prepared.work==ResourceWork::Gpu ? current.stages : 1u64;
            gpu_idx+=1u64;
        }
        index+=1u64;
    }

    u64 total_jobs=u64(inputs.root!=0)+inputs.functions+cpu_stages+gpu_stages;
    address jobs_buf=total_jobs==0u64 ? address() : alloc_bytes(total_jobs*job_size);
    u64 used=0u64;
    // The ordinal chooses the original first error, independently of completion order.
    if(inputs.root!=0){
        unsafe_position<ResourceJob>(offset(jobs_buf,used*job_size))=ResourceJob(0u64,0u64,ResourceWork::Root);
        used+=1u64;
    }
    u64 stage=0u64;
    while(stage<inputs.functions){
        unsafe_position<ResourceJob>(offset(jobs_buf,used*job_size))=ResourceJob(0u64,stage,ResourceWork::Function);
        used+=1u64;
        stage+=1u64;
    }
    index=0u64;
    while(index<count){
        ResourceProgram current=unsafe_position<ResourceProgram>(offset(inputs.programs,index*program_size));
        if(current.work==ResourceWork::Cpu){
            stage=0u64;
            while(stage<current.stages){
                unsafe_position<ResourceJob>(offset(jobs_buf,used*job_size))=ResourceJob(index,stage,ResourceWork::Cpu);
                used+=1u64;
                stage+=1u64;
            }
        }
        index+=1u64;
    }
    gpu_idx=0u64;
    index=0u64;
    while(index<count){
        ResourceProgram current=unsafe_position<ResourceProgram>(offset(inputs.programs,index*program_size));
        if(current.work==ResourceWork::Gpu){
            PreparedGpu prepared=unsafe_position<PreparedGpu>(offset(prepared_buf,gpu_idx*prepared_size));
            u64 work=prepared.work==ResourceWork::Gpu ? current.stages : 1u64;
            stage=0u64;
            while(stage<work){
                unsafe_position<ResourceJob>(offset(jobs_buf,used*job_size))=ResourceJob(prepared.slot,stage,prepared.work);
                used+=1u64;
                stage+=1u64;
            }
            gpu_idx+=1u64;
        }
        index+=1u64;
    }

    if(host.compile(context,ResourceBatch(jobs_buf,total_jobs,cpu_stages,gpu_stages))!=0){
        u64 gpu=0u64;
        index=0u64;
        while(index<count){
            ResourceProgram current=unsafe_position<ResourceProgram>(offset(inputs.programs,index*program_size));
            if(current.work==ResourceWork::Cpu){host.emit_cpu(context,index,current.stages);}
            else{
                host.emit_gpu(context,gpu,current.stages);
                gpu+=1u64;
            }
            index+=1u64;
        }
    }
    if(jobs_buf!=address()){free_bytes(jobs_buf);}
    if(prepared_buf!=address()){free_bytes(prepared_buf);}
}

void finish_batch_order(address order) on cpu {
    let done=unsafe_handle(unsafe_position<BatchOrder>(order).done);
    if(done!=unsafe_handle(0u64)){finish_jobserver_batch(done);}
}

extern "C" BatchClaim claim_batch(address order) on cpu {
    let ordinal=unsafe_position<BatchOrder>(order).claimed;
    let claimed=ordinal+1u64;
    unsafe_position<BatchOrder>(order).claimed=claimed;
    bool last=claimed==unsafe_position<BatchOrder>(order).limit;
    if(last){finish_batch_order(order);}
    return BatchClaim(ordinal,u32(last));
}

extern "C" u32 stop_batch(address order) on cpu {
    let claimed=unsafe_position<BatchOrder>(order).claimed;
    let pending=claimed!=unsafe_position<BatchOrder>(order).limit;
    unsafe_position<BatchOrder>(order).limit=claimed;
    if(pending){finish_batch_order(order);}
    return u32(pending);
}

extern "C" BatchFailure fail_batch(address order,u64 ordinal) on cpu {
    let stopped=stop_batch(order);
    if (ordinal>=unsafe_position<BatchOrder>(order).failure) { return BatchFailure(stopped,0); }
    unsafe_position<BatchOrder>(order).failure=ordinal;
    return BatchFailure(stopped,1);
}

extern "C" address batch_output_slot(BatchValues values,u64 ordinal) on cpu {
    unsafe_position<u8>(offset(values.initialized,ordinal))=u8(1);
    return offset(values.output,ordinal*values.stride);
}

extern "C" void release_batch_outputs(BatchValues values,u64 count,cfn<void,address> destroy) on cpu
 requires nonzero(destroy) {
    u64 ordinal=0u64;
    while (ordinal<count) {
        if (unsafe_position<u8>(offset(values.initialized,ordinal))!=u8(0)) {
            destroy(offset(values.output,ordinal*values.stride));
        }
        ordinal+=1u64;
    }
}

const u32 JOBSERVER_ACCESS=0x00100002;

u16 jobserver_unit(address value,u64 index) on cpu {
    return unsafe_position<u16>(offset(value,index*2u64));
}

u64 last_jobserver_argument(address value,u64 length,address argument,u64 width) on cpu {
    if (length<width) { return NO_UNIT; }
    u64 cursor=length-width;
    while (true) {
        u64 matched=0u64;
        while (matched<width && jobserver_unit(value,cursor+matched)==jobserver_unit(argument,matched)) {
            matched+=1u64;
        }
        if (matched==width) { return cursor+width; }
        if (cursor==0u64) { return NO_UNIT; }
        cursor-=1u64;
    }
}

extern "C" handle open_inherited_jobserver() on cpu {
    let cargo=array<u16,16>(u16(67),u16(65),u16(82),u16(71),u16(79),u16(95),u16(77),u16(65),u16(75),u16(69),u16(70),u16(76),u16(65),u16(71),u16(83),u16(0));
    let name=address_of(cargo[0]);
    let capacity=GetEnvironmentVariableW(name,address(),0);
    if (capacity==0) { return unsafe_handle(0u64); }

    let heap=GetProcessHeap();
    let flags=HeapAlloc(heap,0,u64(capacity)*2u64);
    if (flags==address()) { return unsafe_handle(0u64); }
    let written=GetEnvironmentVariableW(name,flags,capacity);
    handle semaphore=unsafe_handle(0u64);
    if (written<capacity) {
        let auth=array<u16,17>(u16(45),u16(45),u16(106),u16(111),u16(98),u16(115),u16(101),u16(114),u16(118),u16(101),u16(114),u16(45),u16(97),u16(117),u16(116),u16(104),u16(61));
        let start=last_jobserver_argument(flags,u64(written),address_of(auth[0]),17u64);
        if (start!=NO_UNIT) {
            u64 end=start;
            while (end<u64(written) && jobserver_unit(flags,end)!=u16(32)) { end+=1u64; }
            unsafe_position<u16>(offset(flags,end*2u64))=u16(0);
            semaphore=OpenSemaphoreW(JOBSERVER_ACCESS,i32(0),offset(flags,start*2u64));
        }
    }
    HeapFree(heap,0,flags);
    return semaphore;
}

extern "C" void close_jobserver_handle(handle object) on cpu {
    CloseHandle(object);
}

extern "C" JobserverEvent create_jobserver_event() on cpu {
    let event=CreateEventW(address(),i32(1),i32(0),address());
    return JobserverEvent(event,event==unsafe_handle(0u64) ? GetLastError() : 0);
}

extern "C" void finish_jobserver_batch(handle event) on cpu {
    SetEvent(event);
}

extern "C" JobserverWait wait_jobserver_batch(handle event,handle semaphore) on cpu {
    // The terminal batch wins when both objects are signaled.
    let objects=array<handle,2>(event,semaphore);
    let status=WaitForMultipleObjects(2,address_of(objects[0]),i32(0),INFINITE);
    if (status==0) { return JobserverWait(0,0); }
    if (status==1) { return JobserverWait(1,0); }
    return JobserverWait(0,GetLastError());
}

extern "C" u32 acquire_jobserver_permit(handle semaphore) on cpu {
    if (WaitForSingleObject(semaphore,INFINITE)==0) { return 0; }
    return GetLastError();
}

extern "C" void release_jobserver_permit(handle semaphore) on cpu {
    ReleaseSemaphore(semaphore,i32(1),address());
}


bool batch_has_work(address context,cfn<BatchBounds,address> bounds) on cpu requires nonzero(bounds) {
    let remaining=bounds(context);
    return remaining.claimed<remaining.limit;
}

extern "C" u32 launch_batch(BatchScope scope,address context,
 cfn<BatchBounds,address> bounds,cfn<u32,address,handle> spawn) on cpu
 requires nonzero(bounds) requires nonzero(spawn) {
    bool inherited=scope.done!=unsafe_handle(0u64);
    u64 started=0u64;
    while(inherited||started<scope.local){
        if(!batch_has_work(context,bounds)){break;}
        if(inherited){
            let permit=wait_jobserver_batch(scope.done,scope.semaphore);
            if(permit.status!=0){return permit.status;}
            if(permit.acquired==0){break;}
            if(!batch_has_work(context,bounds)){
                release_jobserver_permit(scope.semaphore);
                break;
            }
        }
        // A successful wait gives the original Worker ownership of this permit.
        // The spawn receiver consumes the permit even when thread creation fails.
        if(spawn(context,scope.semaphore)==0){break;}
        started+=1u64;
    }
    return 0;
}
