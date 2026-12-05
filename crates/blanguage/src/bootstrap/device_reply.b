module bootstrap.device_reply;
import blink.windows.system;

extern "C" address memcpy(address destination,address source,u64 bytes) on cpu from "ucrtbase.dll";

extern "C" bool finish_device_reply(address owner,DeviceReplySlots slots,address result,address wake) on cpu {
 let mutex=address_of(unsafe_position<DeviceReplyState>(owner).mutex);
 AcquireSRWLockExclusive(mutex);
 bool waiting=unsafe_position<DeviceReplyState>(owner).wake!=0;
 memcpy(slots.result,result,slots.result_size);
 unsafe_position<DeviceReplyState>(owner).result=1;
 if(waiting){
  memcpy(wake,slots.wake,slots.wake_size);
  unsafe_position<DeviceReplyState>(owner).wake=0;
 }
 ReleaseSRWLockExclusive(mutex);
 return waiting;
}

extern "C" u32 take_device_reply(address owner,DeviceReplySlots slots,address result,address wake,address prior) on cpu {
 let mutex=address_of(unsafe_position<DeviceReplyState>(owner).mutex);
 AcquireSRWLockExclusive(mutex);
 u32 outcome=0;
 if(unsafe_position<DeviceReplyState>(owner).result!=0){
  memcpy(result,slots.result,slots.result_size);
  unsafe_position<DeviceReplyState>(owner).result=0;
  outcome=1;
 }else{
  if(unsafe_position<DeviceReplyState>(owner).wake!=0){
   memcpy(prior,slots.wake,slots.wake_size);
   outcome=2;
  }
  memcpy(slots.wake,wake,slots.wake_size);
  unsafe_position<DeviceReplyState>(owner).wake=1;
 }
 ReleaseSRWLockExclusive(mutex);
 return outcome;
}
