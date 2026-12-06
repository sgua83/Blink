module bootstrap.compiler_slots;
import blink.windows.error;
import blink.windows.system;
import blink.windows.thread;
import bootstrap.names;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";

struct CompilerSlots { SRWLock lock; ConditionVariable ready; usize count; address processors; };
const usize NO_COMPILER_SLOT = 0xffffffffffffffffu64;

address compiler_slot_at(address pool,usize index) on cpu {
    return unsafe_address(address_bits(pool)+size_of<CompilerSlots>()+index*size_of<usize>());
}

address reserve_compiler_slots(usize workers,usize stride) on cpu requires nonzero(stride) {
    if(workers>(NO_COMPILER_SLOT-size_of<CompilerSlots>())/stride){return address();}
    address pool=HeapAlloc(GetProcessHeap(),0,size_of<CompilerSlots>()+workers*stride);
    if(pool==address()){return pool;}
    InitializeSRWLock(unsafe_position<CompilerSlots>(pool).lock);
    InitializeConditionVariable(unsafe_position<CompilerSlots>(pool).ready);
    unsafe_position<CompilerSlots>(pool).count=workers;
    unsafe_position<CompilerSlots>(pool).processors=address();
    usize count=workers;
    while(count!=0u64){
        count-=1u64;
        unsafe_position<usize>(compiler_slot_at(pool,count))=workers-1u64-count;
    }
    return pool;
}

extern "C" address create_compiler_slots(usize workers) on cpu {
    return reserve_compiler_slots(workers,size_of<usize>());
}

CompilerProcessor requested_processor(address processors,usize index) on cpu {
    return unsafe_position<CompilerProcessor>(unsafe_address(address_bits(processors)+index*size_of<CompilerProcessor>()));
}

address processor_at(address processors,usize slot) on cpu {
    return unsafe_address(address_bits(processors)+slot*size_of<AssignedProcessor>());
}

address processor_key_at(address processors,usize slot) on cpu {
    return unsafe_address(address_bits(processors)+slot*size_of<u32>());
}

extern "C" bool processor_key_before(address left,address right,address context) on cpu {
    return unsafe_position<u32>(left)<unsafe_position<u32>(right);
}

ProcessorSelectionError assign_compiler_processors(address output,address input,usize workers) on cpu {
    // Use the unpublished destination for sort keys. The assigned rows keep request order.
    usize index=0u64;
    while(index<workers){
        CompilerProcessor processor=requested_processor(input,index);
        unsafe_position<u32>(processor_key_at(output,index))=(u32(processor.group)<<8)|u32(processor.number);
        index+=1u64;
    }
    sort_rows<u32>(output,workers,address(),c_function(processor_key_before));
    index=1u64;
    while(index<workers){
        if(unsafe_position<u32>(processor_key_at(output,index-1u64))==
            unsafe_position<u32>(processor_key_at(output,index))){
            return ProcessorSelectionError::Duplicate;
        }
        index+=1u64;
    }
    index=0u64;
    while(index<workers){
        CompilerProcessor processor=requested_processor(input,index);
        if(processor.number>=u8(64)){return ProcessorSelectionError::OutsideMask;}
        unsafe_position<AssignedProcessor>(processor_at(output,index))=
            AssignedProcessor(1u64<<u64(processor.number),processor.group);
        index+=1u64;
    }
    return ProcessorSelectionError::None;
}

extern "C" CompilerSlotSelection create_bound_compiler_slots(usize workers,address processors) on cpu {
    if(workers==0u64){return CompilerSlotSelection(address(),ProcessorSelectionError::Empty);}
    address pool=reserve_compiler_slots(workers,size_of<usize>()+size_of<AssignedProcessor>());
    if(pool==address()){return CompilerSlotSelection(pool,ProcessorSelectionError::None);}
    address selected=compiler_slot_at(pool,workers);
    ProcessorSelectionError error=assign_compiler_processors(selected,processors,workers);
    if(error!=ProcessorSelectionError::None){
        drop_compiler_slots(pool);
        return CompilerSlotSelection(address(),error);
    }
    unsafe_position<CompilerSlots>(pool).processors=selected;
    return CompilerSlotSelection(pool,error);
}

extern "C" CompilerSlot take_compiler_slot(address pool,u32 wait) on cpu {
    address lock=address_of(unsafe_position<CompilerSlots>(pool).lock);
    address ready=address_of(unsafe_position<CompilerSlots>(pool).ready);
    AcquireSRWLockExclusive(lock);
    while(wait!=0&&unsafe_position<CompilerSlots>(pool).count==0u64){
        if(SleepConditionVariableSRW(ready,lock,INFINITE,0)==0){
            u32 status=GetLastError();
            ReleaseSRWLockExclusive(lock);
            return CompilerSlot(NO_COMPILER_SLOT,status);
        }
    }
    usize count=unsafe_position<CompilerSlots>(pool).count;
    usize slot=NO_COMPILER_SLOT;
    if(count!=0u64){
        count-=1u64;
        slot=unsafe_position<usize>(compiler_slot_at(pool,count));
        unsafe_position<CompilerSlots>(pool).count=count;
    }
    ReleaseSRWLockExclusive(lock);
    return CompilerSlot(slot,0);
}

extern "C" void release_compiler_slot(address pool,usize slot) on cpu {
    address lock=address_of(unsafe_position<CompilerSlots>(pool).lock);
    AcquireSRWLockExclusive(lock);
    usize count=unsafe_position<CompilerSlots>(pool).count;
    unsafe_position<usize>(compiler_slot_at(pool,count))=slot;
    unsafe_position<CompilerSlots>(pool).count=count+1u64;
    ReleaseSRWLockExclusive(lock);
    WakeConditionVariable(address_of(unsafe_position<CompilerSlots>(pool).ready));
}

extern "C" void drop_compiler_slots(address pool) on cpu {
    HeapFree(GetProcessHeap(),0,pool);
}

extern "C" AssignedProcessor compiler_slot_processor(address pool,usize slot) on cpu {
    address processors=unsafe_position<CompilerSlots>(pool).processors;
    if(processors==address()){return AssignedProcessor(0u64,u16(0));}
    return unsafe_position<AssignedProcessor>(processor_at(processors,slot));
}

extern "C" CompilerLease start_compiler_lease(address pool,handle semaphore,usize slot) on cpu {
    return CompilerLease(0u64,pool,semaphore,slot,1);
}

extern "C" AssignedProcessor compiler_lease_processor(address lease) on cpu {
    address lock=address_of(unsafe_position<CompilerLease>(lease).lock);
    AcquireSRWLockExclusive(lock);
    AssignedProcessor processor=AssignedProcessor(0u64,u16(0));
    if(unsafe_position<CompilerLease>(lease).active!=0 && unsafe_position<CompilerLease>(lease).semaphore==handle()) {
        processor=compiler_slot_processor(unsafe_position<CompilerLease>(lease).pool,
            unsafe_position<CompilerLease>(lease).slot);
    }
    ReleaseSRWLockExclusive(lock);
    return processor;
}

extern "C" u32 return_compiler_lease(address lease,cfn<void,handle> release_shared) on cpu
    requires nonzero(release_shared)
{
    address lock=address_of(unsafe_position<CompilerLease>(lease).lock);
    AcquireSRWLockExclusive(lock);
    let active=unsafe_position<CompilerLease>(lease).active;
    let slot=unsafe_position<CompilerLease>(lease).slot;
    unsafe_position<CompilerLease>(lease).active=0;
    ReleaseSRWLockExclusive(lock);
    if(active!=0) {
        let semaphore=unsafe_position<CompilerLease>(lease).semaphore;
        if(semaphore==handle()){release_compiler_slot(unsafe_position<CompilerLease>(lease).pool,slot);}
        else{release_shared(semaphore);}
    }
    return active;
}

extern "C" u32 resume_compiler_lease(address lease,cfn<u32,handle> acquire_shared) on cpu
    requires nonzero(acquire_shared)
{
    let semaphore=unsafe_position<CompilerLease>(lease).semaphore;
    usize slot=NO_COMPILER_SLOT;
    if(semaphore==handle()) {
        let acquired=take_compiler_slot(unsafe_position<CompilerLease>(lease).pool,1);
        if(acquired.status!=0){return acquired.status;}
        slot=acquired.index;
    } else {
        let status=acquire_shared(semaphore);
        if(status!=0){return status;}
    }
    address lock=address_of(unsafe_position<CompilerLease>(lease).lock);
    AcquireSRWLockExclusive(lock);
    unsafe_position<CompilerLease>(lease).slot=slot;
    unsafe_position<CompilerLease>(lease).active=1;
    ReleaseSRWLockExclusive(lock);
    return 0;
}

extern "C" u32 bind_compiler_thread(u16 group,usize mask) on cpu {
    GroupAffinity affinity=GroupAffinity(mask,group,array<u16,3>(u16(0),u16(0),u16(0)));
    return SetThreadGroupAffinity(GetCurrentThread(),affinity,address())==0 ? GetLastError() : 0;
}
