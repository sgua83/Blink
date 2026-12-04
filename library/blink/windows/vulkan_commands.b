module blink.windows.vulkan_commands;

struct VkCommandPoolCreateInfo { u32 kind; address next; u32 flags; u32 family; };
struct VkCommandBufferAllocateInfo { u32 kind; address next; u64 pool; u32 level; u32 count; };
struct VkCommandBufferBeginInfo { u32 kind; address next; u32 flags; address inheritance; };
struct VkDescriptorPoolSize { u32 kind; u32 count; };

struct VkMemoryBarrier { u32 kind; address next; u32 src_access; u32 dst_access; };
struct VkSubmitInfo {
    u32 kind;
    address next;
    u32 wait_count;
    address waits;
    address stages;
    u32 command_count;
    address commands;
    u32 signal_count;
    address signals;
};

Recording empty_recording() on cpu { return Recording(0u64, address(), 0u64); }

extern "C" i32 begin_recording(address command, cfn<i32,address,address> begin)
    on cpu requires nonzero(begin) {
    let info = VkCommandBufferBeginInfo(42, address(), 1, address());
    return begin(command, address_of(info));
}

extern "C" RecordingStart create_recording(address device, u32 family, u32 flags, RecordingDriver driver)
    on cpu requires nonzero(driver.create_pool) requires nonzero(driver.allocate)
    requires nonzero(driver.begin) requires nonzero(driver.destroy_pool) {
    u64 pool = 0u64;
    let config = VkCommandPoolCreateInfo(39, address(), flags, family);
    i32 status = driver.create_pool(device, address_of(config), address(), address_of(pool));
    if (status != 0) {
        return RecordingStart(empty_recording(), status, RecordingOperation::CreatePool);
    }

    address command = address();
    let allocation = VkCommandBufferAllocateInfo(40, address(), pool, 0, 1);
    status = driver.allocate(device, address_of(allocation), address_of(command));
    if (status != 0) {
        driver.destroy_pool(device, pool, address());
        return RecordingStart(empty_recording(), status, RecordingOperation::Allocate);
    }

    status = begin_recording(command, driver.begin);
    if (status != 0) {
        driver.destroy_pool(device, pool, address());
        return RecordingStart(empty_recording(), status, RecordingOperation::Begin);
    }
    return RecordingStart(Recording(pool, command, 0u64), i32(0), RecordingOperation::Begin);
}

extern "C" DescriptorStatus create_descriptor_pool(address owner, address device, DescriptorRequest request,
    cfn<i32,address,read<VkDescriptorPoolCreateInfo>,address,write<u64>> ensures initialized(argument3,returned==0) create) on cpu
    requires nonzero(request.sets) requires nonzero(request.textures.binding) requires nonzero(create) {
    u64 sampled = 0u64;
    u64 storage = 0u64;
    u64 index = 0u64;
    while (index < request.textures.count) {
        let descriptor = request.textures.binding(request.textures.entries, index);
        if (descriptor.descriptor == 3) { storage += u64(descriptor.count); }
        else { sampled += u64(descriptor.count); }
        index += 1u64;
    }
    let maximum = 4294967295u64 / u64(request.sets);
    if (request.buffers > maximum || request.accelerations > maximum || sampled > maximum || storage > maximum) {
        return DescriptorStatus(i32(0), 1);
    }
    let buffer = VkDescriptorPoolSize(7, u32(request.buffers) * request.sets);
    let acceleration = VkDescriptorPoolSize(1000150000, u32(request.accelerations) * request.sets);
    let entries = array<VkDescriptorPoolSize,4>(
        buffer, acceleration, VkDescriptorPoolSize(1, u32(sampled) * request.sets),
        VkDescriptorPoolSize(3, u32(storage) * request.sets));
    array<VkDescriptorPoolSize,4> sizes = entries;
    u32 count = 0;
    for (position in 0..4) {
        let entry = entries[position];
        if (entry.count != 0) {
            sizes = array<VkDescriptorPoolSize,4>(entry, sizes[0], sizes[1], sizes[2]);
            count += 1;
        }
    }
    let info = VkDescriptorPoolCreateInfo(33, address(), 0, request.sets, count,
        count == 0 ? address() : address_of(sizes));
    u64 pool = 0u64;
    i32 status = create(device, info, address(), pool);
    if (status == 0) {
        unsafe_position<Recording>(owner).descriptors = pool;
    }
    return DescriptorStatus(status, 0);
}

extern "C" void record_memory_barrier(address command, u32 src_stage, u32 dst_stage, u32 src_access, u32 dst_access,
    cfn<void,address,u32,u32,u32,u32,address,u32,address,u32,address> barrier) on cpu requires nonzero(barrier) {
    let info = VkMemoryBarrier(46, address(), src_access, dst_access);
    barrier(command, src_stage, dst_stage, 0, 1, address_of(info), 0, address(), 0, address());
}

extern "C" i32 submit_command_batch(address queue, u64 fence, address batch, cfn<i32,address,u32,address,u64> submit)
    on cpu requires nonzero(submit) {
    if (batch == address()) { return submit(queue, 0, address(), fence); }
    let source = unsafe_position<CommandBatch>(batch);
    let info = VkSubmitInfo(4, address(), source.wait_count, source.waits, source.stages,
        u32(source.command != address()),
        source.command, source.signal_count, source.signals);
    return submit(queue, 1, address_of(info), fence);
}

extern "C" void release_recording(address owner, address device, cfn<void,address,u64,address> destroy_descriptors,
    cfn<void,address,u64,address> destroy_pool) on cpu requires nonzero(destroy_descriptors) requires nonzero(destroy_pool) {
    let recording = unsafe_position<Recording>(owner);
    unsafe_position<Recording>(owner) = empty_recording();
    if (recording.descriptors != 0u64) {
        destroy_descriptors(device, recording.descriptors, address());
    }
    if (recording.pool != 0u64) {
        destroy_pool(device, recording.pool, address());
    }
}

u32 dispatch_word(address words,usize index) on cpu {
    return unsafe_position<u32>(unsafe_address(address_bits(words)+index*size_of<u32>()));
}

extern "C" bool uses_packed_dispatch(address words,usize count) on cpu {
    usize index=5u64;
    while(index<count){
        let header=dispatch_word(words,index);
        let length=usize(header>>16);
        if(length==0u64||length>count-index){break;}
        let opcode=header&65535;
        if(opcode==54){break;}
        if(opcode==15&&length>=5u64&&dispatch_word(words,index+1u64)==5
            &&dispatch_word(words,index+3u64)==0x70657270&&dispatch_word(words,index+4u64)==0x00657261){
            return true;
        }
        index+=length;
    }
    return false;
}

u32 rounded_groups(u32 count,u32 width) on cpu requires nonzero(width) {
    return count/width+u32(count%width!=0);
}

extern "C" u32 scan_group_count(u32 count,u32 width) on cpu requires nonzero(width) {
    return max(1,rounded_groups(count,width));
}

extern "C" usize scan_level_count(u32 count,u32 width) on cpu requires nonzero(width) {
    usize levels=1u64;
    u32 length=count;
    while(length>width){
        length=rounded_groups(length,width);
        levels+=1u64;
    }
    return levels;
}

extern "C" usize prefix_continuation(ScanGeometry geometry,bool packed) on cpu {
    return packed ? 1u64 : usize(geometry.prefix_levels);
}

extern "C" usize prefix_argument_records(ScanGeometry geometry,ScanDispatchKind kind,u32 count,u32 histogram,bool packed)
    on cpu requires nonzero(geometry.width) {
    if(kind==ScanDispatchKind::Selection){
        return packed ? max(2u64,scan_level_count(count,geometry.width)) : usize(geometry.prefix_levels)+1u64;
    }
    if(kind==ScanDispatchKind::Map){return 1u64;}
    if(kind==ScanDispatchKind::Sort){
        return packed ? 1u64+scan_level_count(histogram,geometry.width) : usize(geometry.prefix_levels)*2u64;
    }
    return packed ? scan_level_count(count,geometry.width) : usize(geometry.prefix_levels);
}

extern "C" u32 allocate_scan_rows(u32 count,u32 width,u32 words,bool legacy,address context,
    cfn<u32,address,u32,u32> allocate) on cpu requires nonzero(width) requires nonzero(allocate) {
    let levels=scan_level_count(count,width);
    usize level=0u64;
    u32 length=count;
    while(level<levels){
        length=scan_group_count(length,width);
        let continuing=level+1u64<levels;
        if((continuing||legacy)&&allocate(context,length,words)==0){return 0;}
        if(continuing&&allocate(context,length,words)==0){return 0;}
        level+=1u64;
    }
    return 1;
}

void scan_barrier(ScanRecording recording,u32 source_stage,u32 target_stage,u32 source_access,u32 target_access) on cpu
    requires nonzero(recording.emit) {
    recording.emit(recording.context,ScanCommand(ScanCommandKind::Barrier,source_stage,target_stage,source_access,target_access,0,0u64,0u64));
}

void scan_bind(ScanRecording recording,ScanCommandKind kind,u64 handle) on cpu requires nonzero(recording.emit) {
    recording.emit(recording.context,ScanCommand(kind,0,0,0,0,0,handle,0u64));
}

void scan_uniforms(address uniforms,u32 first,u32 second) on cpu {
    unsafe_position<u32>(uniforms)=first;
    unsafe_position<u32>(unsafe_address(address_bits(uniforms)+size_of<u32>()))=second;
}

extern "C" void record_prefix_prepare(ScanRecording recording,bool reused) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.stage_width) {
    if(reused){scan_barrier(recording,0x802,0x800,0x61,0x40);}
    scan_bind(recording,ScanCommandKind::BindPipeline,recording.preparation);
    scan_uniforms(recording.uniforms,min(recording.limit_x,rounded_groups(recording.partition,recording.stage_width)),recording.limit_y);
    recording.emit(recording.context,ScanCommand(ScanCommandKind::Direct,0,0,0,0,1,0u64,0u64));
    scan_barrier(recording,0x800,0x802,0x40,0x21);
}

extern "C" void record_prefix_dispatch(ScanRecording recording,u64 pipeline,usize level) on cpu
    requires nonzero(recording.emit) {
    scan_bind(recording,ScanCommandKind::BindPipeline,pipeline);
    let offset=level*usize(recording.geometry.record_bytes);
    scan_uniforms(recording.uniforms,0,u32(offset/size_of<u32>()));
    recording.emit(recording.context,ScanCommand(ScanCommandKind::Indirect,0,0,0,0,0,recording.arguments.value.buffer,offset));
}

extern "C" void record_scan_dispatch(ScanRecording recording,u64 pipeline,u32 count,usize level) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x)
    requires nonzero(recording.partition) {
    if(recording.arguments.present!=0){
        record_prefix_dispatch(recording,pipeline,level);
        return;
    }
    scan_bind(recording,ScanCommandKind::BindPipeline,pipeline);
    let width=recording.geometry.width;
    let group_count=scan_group_count(count,width);
    let batch=min(recording.limit_x,rounded_groups(recording.partition,width));
    u32 begin=0;
    while(begin<group_count){
        let groups=min(group_count-begin,batch);
        scan_uniforms(recording.uniforms,count,begin*width);
        recording.emit(recording.context,ScanCommand(ScanCommandKind::Direct,0,0,0,0,groups,0u64,0u64));
        begin+=groups;
    }
}

ScanOptionalBuffer missing_scan_buffer() on cpu {
    return ScanOptionalBuffer(ScanBuffer(0u64,0u64,0u64),0);
}

ScanOptionalBuffer scan_buffer(ScanBuffer value) on cpu {
    return ScanOptionalBuffer(value,1);
}

ScanOptionalBuffer scan_summary(ScanDescriptors owner,usize index) on cpu requires nonzero(owner.buffer) {
    return index<owner.temporary ? scan_buffer(owner.buffer(owner.context,index)) : missing_scan_buffer();
}

address scan_set_slot(address sets,usize index) on cpu {
    return unsafe_address(address_bits(sets)+index*size_of<u64>());
}

ScanSet scan_descriptor_request(ScanInputs input,ScanBuffer source,ScanBuffer target,ScanOptionalBuffer auxiliary,bool source_override) on cpu {
    let missing=missing_scan_buffer();
    let incoming=scan_buffer(source);
    let outgoing=scan_buffer(target);
    let distinct=input.source!=input.target;
    let bindings=array<ScanBinding,2>(ScanBinding(distinct ? incoming : missing,input.source),ScanBinding(outgoing,input.target));
    return ScanSet(bindings,auxiliary,input.arguments,input.target==input.selection ? outgoing : missing,
        !distinct&&source_override ? incoming : missing);
}

extern "C" u32 select_scan_sets(ScanDescriptors owner,ScanGeometry geometry,ScanInputs input,address output) on cpu
    requires nonzero(geometry.width) requires nonzero(owner.buffer) requires nonzero(owner.set) {
    return select_scan_sets_from(owner,geometry,input,output,0u64);
}

u32 select_scan_sets_from(ScanDescriptors owner,ScanGeometry geometry,ScanInputs input,address output,usize start) on cpu
    requires nonzero(geometry.width) requires nonzero(owner.buffer) requires nonzero(owner.set) {
    let levels=scan_level_count(input.count,geometry.width);
    usize level=0u64;
    while(level<levels){
        let slot=scan_set_slot(output,level);
        if(level==0u64&&input.first_set!=0u64){
            unsafe_position<u64>(slot)=input.first_set;
        }else{
            let source=level==0u64 ? input.input : owner.buffer(owner.context,start+(level-1u64)*2u64);
            let target=level==0u64 ? input.output : owner.buffer(owner.context,start+(level-1u64)*2u64+1u64);
            let config=scan_descriptor_request(input,source,target,scan_summary(owner,start+level*2u64),level>0u64);
            if(owner.set(owner.context,config,slot)==0){return 0;}
        }
        level+=1u64;
    }
    level=levels-1u64;
    while(level>0u64){
        level-=1u64;
        let source=owner.buffer(owner.context,start+level*2u64+1u64);
        let target=level==0u64 ? input.output : owner.buffer(owner.context,start+(level-1u64)*2u64+1u64);
        let auxiliary=level==0u64&&input.segmented!=0 ? scan_summary(owner,start) : missing_scan_buffer();
        let config=scan_descriptor_request(input,source,target,auxiliary,true);
        if(owner.set(owner.context,config,scan_set_slot(output,levels+level))==0){return 0;}
    }
    return 1;
}

u32 scan_length(u32 count,u32 width,usize level) on cpu requires nonzero(width) {
    u32 length=count;
    usize remaining=level;
    while(remaining>0u64){
        length=rounded_groups(length,width);
        remaining-=1u64;
    }
    return length;
}

u64 scan_level_pipeline(ScanPlan plan,usize level,usize levels) on cpu {
    if(level+1u64==levels&&plan.alternate!=0u64){return plan.alternate;}
    return level==0u64 ? plan.kernels[0] : plan.kernels[1];
}

extern "C" void record_scan_levels(ScanRecording recording,ScanPlan plan,address sets) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x)
    requires nonzero(recording.partition) {
    let width=recording.geometry.width;
    let levels=scan_level_count(plan.count,width);
    usize level=0u64;
    while(level<levels){
        if(level>0u64){
            scan_barrier(recording,0x800,0x800,0x40,0x60);
            scan_bind(recording,ScanCommandKind::BindSet,unsafe_position<u64>(scan_set_slot(sets,level)));
        }
        record_scan_dispatch(recording,scan_level_pipeline(plan,level,levels),scan_length(plan.count,width,level),plan.argument_base+level);
        level+=1u64;
    }
    level=levels-1u64;
    while(level>0u64){
        level-=1u64;
        scan_barrier(recording,0x800,0x800,0x40,0x60);
        scan_bind(recording,ScanCommandKind::BindSet,unsafe_position<u64>(scan_set_slot(sets,levels+level)));
        let pipeline=level==0u64 ? plan.kernels[3] : plan.kernels[2];
        record_scan_dispatch(recording,pipeline,scan_length(plan.count,width,level),plan.argument_base+level);
    }
}

extern "C" u32 record_scan(ScanRecording recording,ScanPlan plan,ScanDescriptors owner,ScanInputs input,address sets,bool reused) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x) requires nonzero(recording.partition)
    requires nonzero(recording.stage_width) requires nonzero(owner.buffer) requires nonzero(owner.set) {
    if(select_scan_sets(owner,recording.geometry,input,sets)==0){return 0;}
    scan_bind(recording,ScanCommandKind::BindSet,unsafe_position<u64>(sets));
    if(recording.arguments.present!=0){record_prefix_prepare(recording,reused);}
    record_scan_levels(recording,plan,sets);
    return 1;
}

ScanSet segmented_descriptor(usize source,usize target,ScanOptionalBuffer incoming,ScanOptionalBuffer outgoing,
    ScanOptionalBuffer auxiliary,ScanOptionalBuffer arguments) on cpu {
    let missing=missing_scan_buffer();
    let distinct=source!=target;
    let bindings=array<ScanBinding,2>(ScanBinding(distinct ? incoming : missing,source),ScanBinding(outgoing,target));
    return ScanSet(bindings,auxiliary,arguments,missing,distinct ? missing : incoming);
}

extern "C" u32 record_segmented_reduce(ScanRecording recording,ScanPlan plan,ScanDescriptors owner,usize source,usize target,
    ScanOptionalBuffer arguments,bool reused) on cpu requires nonzero(recording.emit) requires nonzero(recording.geometry.width)
    requires nonzero(recording.limit_x) requires nonzero(recording.partition) requires nonzero(recording.stage_width)
    requires nonzero(owner.buffer) requires nonzero(owner.set) {
    let width=recording.geometry.width;
    let levels=scan_level_count(plan.count,width);
    let missing=missing_scan_buffer();
    usize level=0u64;
    while(level<levels){
        if(level>0u64){scan_barrier(recording,0x800,0x800,0x40,0x60);}
        let incoming=level==0u64 ? missing : scan_buffer(owner.buffer(owner.context,(level-1u64)*2u64));
        let outgoing=level==0u64 ? missing : scan_buffer(owner.buffer(owner.context,(level-1u64)*2u64+1u64));
        let config=segmented_descriptor(source,target,incoming,outgoing,scan_summary(owner,level*2u64),arguments);
        u64 set=0u64;
        if(owner.set(owner.context,config,address_of(set))==0){return 0;}
        scan_bind(recording,ScanCommandKind::BindSet,set);
        if(level==0u64&&recording.arguments.present!=0){record_prefix_prepare(recording,reused);}
        record_scan_dispatch(recording,scan_level_pipeline(plan,level,levels),scan_length(plan.count,width,level),level);
        level+=1u64;
    }
    // Only summary layers propagate backward. The final dispatch reads the original input.
    level=levels-1u64;
    while(level>1u64){
        level-=1u64;
        scan_barrier(recording,0x800,0x800,0x40,0x60);
        let incoming=scan_buffer(owner.buffer(owner.context,level*2u64+1u64));
        let outgoing=scan_buffer(owner.buffer(owner.context,(level-1u64)*2u64+1u64));
        let config=segmented_descriptor(source,target,incoming,outgoing,missing,arguments);
        u64 set=0u64;
        if(owner.set(owner.context,config,address_of(set))==0){return 0;}
        scan_bind(recording,ScanCommandKind::BindSet,set);
        record_scan_dispatch(recording,plan.kernels[2],scan_length(plan.count,width,level),level);
    }
    scan_barrier(recording,0x800,0x800,0x40,0x60);
    if(levels>1u64){
        let auxiliary=scan_buffer(owner.buffer(owner.context,1u64));
        let config=segmented_descriptor(source,target,missing,missing,auxiliary,arguments);
        u64 set=0u64;
        if(owner.set(owner.context,config,address_of(set))==0){return 0;}
        scan_bind(recording,ScanCommandKind::BindSet,set);
    }
    record_scan_dispatch(recording,plan.kernels[3],plan.count,0u64);
    return 1;
}

// Collection storage and descriptor bindings follow the same scan geometry as recording.
extern "C" u32 allocate_collection_rows(u32 count,u32 width,u32 rows,bool legacy,address context,
    cfn<u32,address,u32,u32> allocate) on cpu requires nonzero(width) requires nonzero(allocate) {
    if(allocate_scan_rows(count,width,1,legacy,context,allocate)==0){return 0;}
    u32 row=0;
    while(row<rows){
        if(allocate(context,count,1)==0){return 0;}
        row+=1;
    }
    return 1;
}

extern "C" u32 allocate_sort_rows(u32 count,u32 histogram,u32 width,bool legacy,address context,
    cfn<u32,address,u32,u32> allocate) on cpu requires nonzero(width) requires nonzero(allocate) {
    if(allocate(context,count,2)==0||allocate(context,count,2)==0){return 0;}
    if(allocate(context,histogram,1)==0||allocate(context,histogram,1)==0){return 0;}
    return allocate_scan_rows(histogram,width,1,legacy,context,allocate);
}

extern "C" u64 sort_descriptor_count(u32 histogram,u32 width) on cpu requires nonzero(width) {
    return 5u64+2u64*scan_level_count(histogram,width);
}

ScanSet collection_set(ScanOptionalBuffer auxiliary,ScanOptionalBuffer arguments,ScanOptionalBuffer selection) on cpu {
    let missing=missing_scan_buffer();
    let none=ScanBinding(missing,0u64);
    return ScanSet(array<ScanBinding,2>(none,none),auxiliary,arguments,selection,missing);
}

extern "C" u32 select_where_sets(ScanDescriptors owner,ScanGeometry geometry,u32 count,usize selection,
    ScanOptionalBuffer arguments,WhereLayers layers,address root,address finish) on cpu
    requires nonzero(owner.buffer) requires nonzero(owner.set) requires nonzero(layers.next)
    requires nonzero(geometry.width) {
    let prefix_index=owner.temporary-2u64;
    let summary=ScanDescriptors(owner.context,prefix_index,owner.buffer,owner.set);
    let prefix=owner.buffer(owner.context,prefix_index);
    let indices=scan_buffer(owner.buffer(owner.context,prefix_index+1u64));
    let selected=scan_buffer(prefix);
    if(owner.set(owner.context,collection_set(scan_summary(summary,0u64),arguments,selected),root)==0){return 0;}
    if(owner.set(owner.context,collection_set(indices,arguments,selected),finish)==0){return 0;}
    let first=unsafe_position<u64>(root);
    let empty=ScanBuffer(0u64,0u64,0u64);
    usize layer=0u64;
    while(layer<layers.count){
        usize source=0u64;
        let sets=layers.next(layers.context,address_of(source));
        let input=ScanInputs(source,selection,selection,empty,prefix,arguments,first,count,0);
        if(select_scan_sets_from(summary,geometry,input,sets,0u64)==0){return 0;}
        layer+=1u64;
    }
    return 1;
}

extern "C" void record_where(ScanRecording recording,ScanPlan plan,address sets,u64 finish,u64 scatter,u64 main,
    bool packed,bool reused) on cpu requires nonzero(recording.emit) requires nonzero(recording.geometry.width)
    requires nonzero(recording.limit_x) requires nonzero(recording.partition) requires nonzero(recording.stage_width) {
    scan_bind(recording,ScanCommandKind::BindSet,unsafe_position<u64>(sets));
    record_prefix_prepare(recording,reused);
    record_scan_levels(recording,plan,sets);
    let continuation=prefix_continuation(recording.geometry,packed);
    if(continuation<scan_level_count(plan.count,recording.geometry.width)){
        // Scatter replaces a scan record after its last command and shader reads.
        scan_barrier(recording,0x802,0x800,0x61,0x60);
    }else{
        scan_barrier(recording,0x800,0x800,0x40,0x60);
    }
    scan_bind(recording,ScanCommandKind::BindSet,finish);
    record_prefix_dispatch(recording,scatter,0u64);
    scan_barrier(recording,0x800,0x802,0x40,0x21);
    record_prefix_dispatch(recording,main,continuation);
}

extern "C" u32 record_compact(ScanRecording recording,ScanPlan plan,ScanDescriptors owner,ScanInputs input,
    address sets,u64 finish,u32 count,bool reused) on cpu requires nonzero(recording.emit)
    requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x) requires nonzero(recording.partition)
    requires nonzero(recording.stage_width) requires nonzero(owner.buffer) requires nonzero(owner.set) {
    let summaries=owner.temporary-1u64;
    let prefix=owner.buffer(owner.context,summaries);
    let summary=ScanDescriptors(owner.context,summaries,owner.buffer,owner.set);
    let scan=ScanInputs(input.source,input.target,input.selection,input.input,prefix,input.arguments,0u64,input.count,0);
    if(record_scan(recording,plan,summary,scan,sets,reused)==0){return 0;}
    scan_barrier(recording,0x800,0x800,0x40,0x60);
    u64 set=0u64;
    if(owner.set(owner.context,collection_set(scan_buffer(prefix),input.arguments,missing_scan_buffer()),address_of(set))==0){
        return 0;
    }
    scan_bind(recording,ScanCommandKind::BindSet,set);
    record_scan_dispatch(recording,finish,count,0u64);
    return 1;
}

extern "C" u32 select_sort_sets(ScanDescriptors owner,ScanGeometry geometry,SortInputs input,address scan_sets,
    address result) on cpu requires nonzero(owner.buffer) requires nonzero(owner.set) requires nonzero(geometry.width) {
    let missing=missing_scan_buffer();
    let left=scan_buffer(owner.buffer(owner.context,0u64));
    let right=scan_buffer(owner.buffer(owner.context,1u64));
    let histogram=owner.buffer(owner.context,2u64);
    let prefixes=owner.buffer(owner.context,3u64);
    let initialize=ScanSet(array<ScanBinding,2>(ScanBinding(left,input.target),ScanBinding(missing,0u64)),
        missing,input.arguments,missing,missing);
    u64 first=0u64;
    if(owner.set(owner.context,initialize,address_of(first))==0){return 0;}
    array<u64,2> histogram_sets=array<u64,2>(0u64,0u64);
    array<u64,2> scatter_sets=array<u64,2>(0u64,0u64);
    for(parity in 0..2){
        let bindings=array<ScanBinding,2>(ScanBinding(parity==0 ? left : right,input.source),
            ScanBinding(parity==0 ? right : left,input.target));
        let build=ScanSet(bindings,scan_buffer(histogram),input.arguments,missing,missing);
        let scatter=ScanSet(bindings,scan_buffer(prefixes),input.arguments,missing,missing);
        u64 step=0u64;
        if(owner.set(owner.context,build,address_of(step))==0){return 0;}
        histogram_sets[parity]=step;
        if(owner.set(owner.context,scatter,address_of(step))==0){return 0;}
        scatter_sets[parity]=step;
    }
    let scan=ScanInputs(input.source,input.target,input.selection,histogram,prefixes,input.arguments,0u64,input.histogram,0);
    if(select_scan_sets_from(owner,geometry,scan,scan_sets,4u64)==0){return 0;}
    u64 finish=0u64;
    if(owner.set(owner.context,collection_set(left,input.arguments,missing),address_of(finish))==0){return 0;}
    unsafe_position<SortSets>(result)=SortSets(first,histogram_sets,scatter_sets,finish);
    return 1;
}

u64 sort_kernel(SortDispatch dispatch,usize index) on cpu {
    return unsafe_position<u64>(scan_set_slot(dispatch.kernels,index));
}

extern "C" void record_sort(ScanRecording recording,SortDispatch dispatch,SortSets sets,address scan_sets,bool reused) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x)
    requires nonzero(recording.partition) requires nonzero(recording.stage_width) {
    let first_scan=unsafe_position<u64>(scan_sets);
    let argument_base=recording.arguments.present!=0 ? prefix_continuation(recording.geometry,dispatch.packed) : 0u64;
    let add=sort_kernel(dispatch,18u64);
    let kernels=array<u64,4>(sort_kernel(dispatch,16u64),sort_kernel(dispatch,17u64),add,add);
    let plan=ScanPlan(kernels,dispatch.alternate,dispatch.histogram,argument_base);
    let count=dispatch.count;
    usize key=dispatch.keys;
    while(key>0u64){
        key-=1u64;
        scan_bind(recording,ScanCommandKind::BindSet,sets.initialize);
        let first=key+1u64==dispatch.keys;
        if(first&&recording.arguments.present!=0){record_prefix_prepare(recording,reused);}
        let initialize=first ? dispatch.main : sort_kernel(dispatch,20u64+key);
        record_scan_dispatch(recording,initialize,count,0u64);
        for(pass in 0..8){
            scan_barrier(recording,0x800,0x800,0x40,0x60);
            scan_bind(recording,ScanCommandKind::BindSet,pass%2==0 ? sets.histogram[0] : sets.histogram[1]);
            record_scan_dispatch(recording,sort_kernel(dispatch,usize(pass)),count,0u64);
            scan_barrier(recording,0x800,0x800,0x40,0x60);
            scan_bind(recording,ScanCommandKind::BindSet,first_scan);
            record_scan_levels(recording,plan,scan_sets);
            scan_barrier(recording,0x800,0x800,0x40,0x60);
            scan_bind(recording,ScanCommandKind::BindSet,pass%2==0 ? sets.scatter[0] : sets.scatter[1]);
            record_scan_dispatch(recording,sort_kernel(dispatch,8u64+usize(pass)),count,0u64);
        }
        scan_barrier(recording,0x800,0x800,0x40,0x60);
    }
    scan_bind(recording,ScanCommandKind::BindSet,sets.finish);
    record_scan_dispatch(recording,sort_kernel(dispatch,19u64),count,0u64);
}
