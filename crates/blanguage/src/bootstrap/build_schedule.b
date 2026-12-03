module bootstrap.build_schedule;
import blink.windows.system;
import blink.windows.error;
import blink.windows.environment;

extern "C" void WakeAllConditionVariable(address condition) on cpu from "KERNEL32.dll";

extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address storage) on cpu from "ucrtbase.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

address offset(address data,u64 bytes) on cpu {
    return unsafe_address(address_bits(data)+bytes);
}
u64 word(address data,u64 index) on cpu {
    return unsafe_position<u64>(offset(data,index*8u64));
}
void put_word(address data,u64 index,u64 value) on cpu {
    unsafe_position<u64>(offset(data,index*8u64))=value;
}
u64 take_ready(address ready,inout u64 count) on cpu {
    u64 unit=word(ready,0u64);
    count-=1u64;
    u64 last=word(ready,count);
    u64 hole=0u64;
    u64 child=1u64;
    while (child<count) {
        u64 right=child+1u64;
        if (right<count && word(ready,right)<word(ready,child)) { child=right; }
        u64 next=word(ready,child);
        if (last<=next) { break; }
        put_word(ready,hole,next);
        hole=child;
        child=hole*2u64+1u64;
    }
    put_word(ready,hole,last);
    return unit;
}

void push_ready(address ready,inout u64 count,u64 unit) on cpu {
    u64 hole=count;
    count+=1u64;
    while (hole>0u64) {
        u64 parent=(hole-1u64)/2u64;
        u64 next=word(ready,parent);
        if (next<=unit) { break; }
        put_word(ready,hole,next);
        hole=parent;
    }
    put_word(ready,hole,unit);
}

void complete_unit(address ready,inout u64 count,address waiting,address followers,u64 length) on cpu {
    u64 index=0u64;
    while (index<length) {
        u64 follower=word(followers,index);
        u64 pending=word(waiting,follower)-1u64;
        put_word(waiting,follower,pending);
        if (pending==0u64) { push_ready(ready,count,follower); }
        index+=1u64;
    }
}

const u64 NO_UNIT=0xffffffffffffffffu64;

// The waiting count is no longer needed once this row owns a published output.
const u64 PUBLISHED = 0xffffffffffffffffu64;

void retain_failure(address owner,u64 rank,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error) {
    let previous=unsafe_position<WorkState>(owner).failure;
    if (rank<previous) {
        let destination=unsafe_position<WorkState>(owner).error;
        if (previous!=NO_UNIT) { host.drop_error(destination); }
        host.move_error(destination,error);
        unsafe_position<WorkState>(owner).failure=rank;
    } else {
        host.drop_error(error);
    }
}

bool work_pending(address owner) on cpu {
    let counts=unsafe_position<WorkState>(owner).queue.counts;
    return unsafe_position<WorkState>(owner).failure==NO_UNIT
        && unsafe_position<ScheduleCounts>(counts).unfinished!=0u64;
}

void notify_work(address owner) on cpu {
    WakeAllConditionVariable(address_of(unsafe_position<WorkState>(owner).changed));
    let done=unsafe_position<WorkState>(owner).done;
    if (done!=unsafe_handle(0u64) && !work_pending(owner)) { finish_jobserver_batch(done); }
}

extern "C" void fail_worker_start(address owner,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error) {
    let lock=address_of(unsafe_position<WorkState>(owner).lock);
    AcquireSRWLockExclusive(lock);
    retain_failure(owner,0u64,error,host);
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
    while (work_pending(owner)) {
        if (unsafe_position<ScheduleCounts>(queue.counts).ready==0u64) {
            if (SleepConditionVariableSRW(changed,lock,INFINITE,0)==0) {
                host.system_error(error,GetLastError());
                retain_failure(owner,0u64,error,host);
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
                retain_failure(owner,0u64,error,host);
                notify_work(owner);
                break;
            }
            if (permit.acquired==0) { break; }
            if (!work_pending(owner) || unsafe_position<ScheduleCounts>(queue.counts).ready==0u64) {
                release_jobserver_permit(semaphore);
                continue;
            }
        }
        let index=take_ready(queue.ready,unsafe_position<ScheduleCounts>(queue.counts).ready);
        ReleaseSRWLockExclusive(lock);
        // The host Worker takes this acquired permit and returns it when its work ends.
        let success=host.execute(context,index,outputs,offset(outputs,index*stride),error,semaphore);
        AcquireSRWLockExclusive(lock);
        unsafe_position<ScheduleCounts>(queue.counts).unfinished-=1u64;
        if (success!=0) {
            put_word(queue.waiting,index,PUBLISHED);
            let following=unsafe_position<UnitRange>(offset(queue.following,index*size_of<UnitRange>()));
            complete_unit(queue.ready,unsafe_position<ScheduleCounts>(queue.counts).ready,queue.waiting,
                offset(queue.followers,following.start*8u64),following.count);
        } else {
            u64 unit=index<queue.units ? index : word(queue.stages,index-queue.units);
            retain_failure(owner,unit+1u64,error,host);
        }
        notify_work(owner);
    }
    ReleaseSRWLockExclusive(lock);
}

extern "C" u32 finish_work(address owner,u64 units,u64 jobs,cfn<void,address> drop_output) on cpu
 requires nonzero(drop_output) {
    let state=unsafe_position<WorkState>(owner);
    bool failed=state.failure!=NO_UNIT;
    u64 index=failed ? 0u64 : units;
    while (index<jobs) {
        if (word(state.queue.waiting,index)==PUBLISHED) {
            drop_output(offset(state.outputs,index*state.stride));
        }
        index+=1u64;
    }
    return u32(failed);
}

extern "C" void compile_native_emission(EmissionInputs inputs,address context,ResourceHost host) on cpu
 requires nonzero(host.describe) requires nonzero(host.prepare_gpu) requires nonzero(host.compile)
 requires nonzero(host.emit_cpu) requires nonzero(host.emit_gpu) {
    u64 count=inputs.programs;
    u64 capacity=count+u64(inputs.root)+u64(inputs.functions!=0u64);
    if(capacity==0u64){return;}
    u64 program_size=size_of<ResourceProgram>();
    u64 range_size=size_of<ResourceRange>();
    address programs=malloc(count*program_size+capacity*range_size);
    if(programs==address()){abort();}
    address ranges=offset(programs,count*program_size);

    u64 used=0u64;
    u64 jobs=0u64;
    // The ordinal chooses the original first error, independently of completion order.
    if(inputs.root!=0){
        unsafe_position<ResourceRange>(ranges)=ResourceRange(0u64,1u64,ResourceWork::Root);
        used+=1u64;
        jobs+=1u64;
    }
    if(inputs.functions!=0u64){
        unsafe_position<ResourceRange>(offset(ranges,used*range_size))=
            ResourceRange(0u64,inputs.functions,ResourceWork::Function);
        used+=1u64;
        jobs+=inputs.functions;
    }
    u64 ordinary=jobs;
    u64 index=0u64;
    while(index<count) {
        ResourceProgram current=host.describe(context,index);
        unsafe_position<ResourceProgram>(offset(programs,index*program_size))=current;
        if(current.work==ResourceWork::Cpu && current.stages!=0u64){
            unsafe_position<ResourceRange>(offset(ranges,used*range_size))=
                ResourceRange(index,current.stages,ResourceWork::Cpu);
            jobs+=current.stages;
            used+=1u64;
        }
        index+=1u64;
    }

    u64 cpu_jobs=jobs;
    index=0u64;
    while(index<count) {
        ResourceProgram current=unsafe_position<ResourceProgram>(offset(programs,index*program_size));
        if(current.work==ResourceWork::Gpu){
            PreparedGpu prepared=host.prepare_gpu(context,index);
            // A page error occupies the program's first work position.
            u64 work=prepared.work==ResourceWork::Gpu ? current.stages : 1u64;
            if(work!=0u64){
                unsafe_position<ResourceRange>(offset(ranges,used*range_size))=
                    ResourceRange(prepared.slot,work,prepared.work);
                jobs+=work;
                used+=1u64;
            }
        }
        index+=1u64;
    }

    if(host.compile(context,ResourceBatch(ranges,used,jobs,cpu_jobs-ordinary,jobs-cpu_jobs))!=0){
        u64 gpu=0u64;
        index=0u64;
        while(index<count){
            ResourceProgram current=unsafe_position<ResourceProgram>(offset(programs,index*program_size));
            if(current.work==ResourceWork::Cpu){host.emit_cpu(context,index,current.stages);}
            else{
                host.emit_gpu(context,gpu,current.stages);
                gpu+=1u64;
            }
            index+=1u64;
        }
    }
    free(programs);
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

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" handle OpenSemaphoreW(u32 access,i32 inherit,address name) on cpu from "KERNEL32.dll";
extern "C" i32 ReleaseSemaphore(handle semaphore,i32 amount,address previous) on cpu from "KERNEL32.dll";
extern "C" handle CreateEventW(address attributes,i32 manual_reset,i32 initial,address name) on cpu from "KERNEL32.dll";
extern "C" i32 SetEvent(handle event) on cpu from "KERNEL32.dll";
extern "C" u32 WaitForMultipleObjects(u32 count,address objects,i32 wait_all,u32 milliseconds) on cpu from "KERNEL32.dll";

const u32 ENVVAR_NOT_FOUND=203;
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
    let make=array<u16,10>(u16(77),u16(65),u16(75),u16(69),u16(70),u16(76),u16(65),u16(71),u16(83),u16(0));
    let legacy=array<u16,7>(u16(77),u16(70),u16(76),u16(65),u16(71),u16(83),u16(0));
    address name=address_of(cargo[0]);
    u32 capacity=GetEnvironmentVariableW(name,address(),0);
    if (capacity==0 && GetLastError()==ENVVAR_NOT_FOUND) {
        name=address_of(make[0]);
        capacity=GetEnvironmentVariableW(name,address(),0);
    }
    if (capacity==0 && GetLastError()==ENVVAR_NOT_FOUND) {
        name=address_of(legacy[0]);
        capacity=GetEnvironmentVariableW(name,address(),0);
    }
    if (capacity==0) { return unsafe_handle(0u64); }

    let heap=GetProcessHeap();
    let flags=HeapAlloc(heap,0,u64(capacity)*2u64);
    if (flags==address()) { return unsafe_handle(0u64); }
    let written=GetEnvironmentVariableW(name,flags,capacity);
    handle semaphore=unsafe_handle(0u64);
    if (written<capacity) {
        let auth=array<u16,17>(u16(45),u16(45),u16(106),u16(111),u16(98),u16(115),u16(101),u16(114),u16(118),u16(101),u16(114),u16(45),u16(97),u16(117),u16(116),u16(104),u16(61));
        let fds=array<u16,16>(u16(45),u16(45),u16(106),u16(111),u16(98),u16(115),u16(101),u16(114),u16(118),u16(101),u16(114),u16(45),u16(102),u16(100),u16(115),u16(61));
        u64 start=last_jobserver_argument(flags,u64(written),address_of(auth[0]),17u64);
        if (start==NO_UNIT) {
            start=last_jobserver_argument(flags,u64(written),address_of(fds[0]),16u64);
        }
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

extern "C" u32 launch_batch(BatchScope scope,address context,BatchLaunchHost host) on cpu
 requires nonzero(host.bounds) requires nonzero(host.spawn) {
    bool inherited=scope.done!=unsafe_handle(0u64);
    u64 started=0u64;
    while(inherited||started<scope.local){
        if(!batch_has_work(context,host.bounds)){break;}
        if(inherited){
            let permit=wait_jobserver_batch(scope.done,scope.semaphore);
            if(permit.status!=0){return permit.status;}
            if(permit.acquired==0){break;}
            if(!batch_has_work(context,host.bounds)){
                release_jobserver_permit(scope.semaphore);
                break;
            }
        }
        // A successful wait gives the original Worker ownership of this permit.
        // The spawn receiver consumes the permit even when thread creation fails.
        if(host.spawn(context,scope.semaphore)==0){break;}
        started+=1u64;
    }
    return 0;
}
