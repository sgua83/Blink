module bootstrap.build_schedule;
import blink.windows.system;
import blink.windows.error;

extern "C" void WakeAllConditionVariable(address condition) on cpu from "KERNEL32.dll";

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
    if (count==0u64) { return 0xffffffffffffffffu64; }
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

extern "C" void fail_worker_start(address owner,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error) {
    let lock=address_of(unsafe_position<WorkState>(owner).lock);
    let changed=address_of(unsafe_position<WorkState>(owner).changed);
    AcquireSRWLockExclusive(lock);
    retain_failure(owner,0u64,error,host);
    WakeAllConditionVariable(changed);
    ReleaseSRWLockExclusive(lock);
}

extern "C" void run_worker(address owner,address context,address error,WorkHost host) on cpu
 requires nonzero(host.execute) requires nonzero(host.move_error)
 requires nonzero(host.drop_error) requires nonzero(host.system_error) {
    let lock=address_of(unsafe_position<WorkState>(owner).lock);
    let changed=address_of(unsafe_position<WorkState>(owner).changed);
    let queue=unsafe_position<WorkState>(owner).queue;
    let outputs=unsafe_position<WorkState>(owner).outputs;
    let stride=unsafe_position<WorkState>(owner).stride;

    AcquireSRWLockExclusive(lock);
    while (unsafe_position<WorkState>(owner).failure==NO_UNIT &&
           unsafe_position<ScheduleCounts>(queue.counts).unfinished!=0u64) {
        let index=take_ready(queue.ready,unsafe_position<ScheduleCounts>(queue.counts).ready);
        if (index==NO_UNIT) {
            if (SleepConditionVariableSRW(changed,lock,INFINITE,0)==0) {
                host.system_error(error,GetLastError());
                retain_failure(owner,0u64,error,host);
                WakeAllConditionVariable(changed);
            }
        } else {
            ReleaseSRWLockExclusive(lock);
            let success=host.execute(context,index,outputs,offset(outputs,index*stride),error);
            AcquireSRWLockExclusive(lock);
            unsafe_position<ScheduleCounts>(queue.counts).unfinished-=1u64;
            if (success!=0) {
                put_word(queue.waiting,index,PUBLISHED);
                let following=unsafe_position<UnitRange>(offset(queue.following,index*size_of<UnitRange>()));
                complete_unit(queue.ready,unsafe_position<ScheduleCounts>(queue.counts).ready,queue.waiting,
                    offset(queue.followers,following.start*8u64),following.count);
            } else {
                retain_failure(owner,index+1u64,error,host);
            }
            WakeAllConditionVariable(changed);
        }
    }
    ReleaseSRWLockExclusive(lock);
}

extern "C" u32 finish_work(address owner,u64 units,cfn<void,address> drop_output) on cpu
 requires nonzero(drop_output) {
    let state=unsafe_position<WorkState>(owner);
    if (state.failure==NO_UNIT) { return 0; }
    u64 index=0u64;
    while (index<units) {
        if (word(state.queue.waiting,index)==PUBLISHED) {
            drop_output(offset(state.outputs,index*state.stride));
        }
        index+=1u64;
    }
    return 1;
}

extern "C" ResourceJob resource_job(address rows,u64 count,u64 stride,u64 ordinal) on cpu {
    u64 low=0u64;
    u64 high=count;
    // Empty programs can repeat an end. A claimed ordinal belongs to the first greater end.
    while(low<high) {
        u64 middle=low+(high-low)/2u64;
        u64 end=unsafe_position<u64>(offset(rows,middle*stride));
        if(end<=ordinal) { low=middle+1u64; } else { high=middle; }
    }
    u64 start=low==0u64 ? 0u64 : unsafe_position<u64>(offset(rows,(low-1u64)*stride));
    return ResourceJob(low,ordinal-start);
}

extern "C" void compile_resource_images(u64 count,address context,ResourceHost host) on cpu
 requires nonzero(host.describe) requires nonzero(host.cpu_range) requires nonzero(host.compile_cpu)
 requires nonzero(host.prepare_gpu) requires nonzero(host.compile_gpu)
 requires nonzero(host.emit_cpu) requires nonzero(host.emit_gpu) {
    u64 end=0u64;
    u64 index=0u64;
    while (index<count) {
        ResourceProgram current=host.describe(context,index);
        if (current.cpu!=0 && current.stages!=0u64) {
            end+=current.stages;
            host.cpu_range(context,index,end);
        }
        index+=1u64;
    }
    if (host.compile_cpu(context,end)==0) { return; }
    end=0u64;
    index=0u64;
    while (index<count) {
        ResourceProgram current=host.describe(context,index);
        if (current.cpu==0) {
            PreparedGpu prepared=host.prepare_gpu(context,index);
            // A page error occupies the original program's first work position.
            end+=prepared.ready!=0 ? current.stages : 1u64;
            unsafe_position<u64>(prepared.end)=end;
        }
        index+=1u64;
    }
    if (host.compile_gpu(context,end)==0) { return; }
    u64 gpu=0u64;
    index=0u64;
    while (index<count) {
        ResourceProgram current=host.describe(context,index);
        if (current.cpu!=0) { host.emit_cpu(context,index,current.stages); }
        else {
            host.emit_gpu(context,gpu,current.stages);
            gpu+=1u64;
        }
        index+=1u64;
    }
}

extern "C" BatchClaim claim_batch(address order) on cpu {
    let ordinal=unsafe_position<BatchOrder>(order).claimed;
    let claimed=ordinal+1u64;
    unsafe_position<BatchOrder>(order).claimed=claimed;
    return BatchClaim(ordinal,u32(claimed==unsafe_position<BatchOrder>(order).limit));
}

extern "C" u32 stop_batch(address order) on cpu {
    let claimed=unsafe_position<BatchOrder>(order).claimed;
    let pending=claimed!=unsafe_position<BatchOrder>(order).limit;
    unsafe_position<BatchOrder>(order).limit=claimed;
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
