module blink.windows.vulkan_commands;
import blink.windows.vulkan_descriptors;

struct Recording { u64 pool; address command; u64 descriptors; };
enum RecordingOperation : u32 { CreatePool = 0; Allocate = 1; Begin = 2; };
struct RecordingStart { Recording recording; i32 status; RecordingOperation operation; };
struct RecordingDriver {
    cfn<i32,address,address,address,address> create_pool;
    cfn<i32,address,address,address> allocate;
    cfn<i32,address,address> begin;
    cfn<void,address,u64,address> destroy_pool;
};
struct DescriptorRequest { u64 buffers; u64 accelerations; TextureBindings textures; u32 sets; };
struct VkDescriptorPoolCreateInfo { u32 kind; address next; u32 flags; u32 sets; u32 count; address sizes; };
struct DescriptorStatus { i32 driver; u32 overflow; };
struct CommandBatch { address command; address waits; address stages; address signals; u32 wait_count; u32 signal_count; };

extern "C" RecordingStart create_recording(address device, u32 family, u32 flags, RecordingDriver driver)
    on cpu requires nonzero(driver.create_pool) requires nonzero(driver.allocate)
    requires nonzero(driver.begin) requires nonzero(driver.destroy_pool);
extern "C" i32 begin_recording(address command, cfn<i32,address,address> begin)
    on cpu requires nonzero(begin);
extern "C" DescriptorStatus create_descriptor_pool(address owner, address device, DescriptorRequest request,
    cfn<i32,address,read<VkDescriptorPoolCreateInfo>,address,write<u64>> ensures initialized(argument3,returned==0) create) on cpu requires nonzero(request.sets) requires nonzero(request.textures.binding) requires nonzero(create);
extern "C" void record_memory_barrier(address command, u32 src_stage, u32 dst_stage, u32 src_access, u32 dst_access,
    cfn<void,address,u32,u32,u32,u32,address,u32,address,u32,address> barrier) on cpu requires nonzero(barrier);
extern "C" i32 submit_command_batch(address queue, u64 fence, address batch, cfn<i32,address,u32,address,u64> submit)
    on cpu requires nonzero(submit);
extern "C" void release_recording(address owner, address device, cfn<void,address,u64,address> destroy_descriptors,
    cfn<void,address,u64,address> destroy_pool) on cpu requires nonzero(destroy_descriptors) requires nonzero(destroy_pool);

enum ScanDispatchKind:u32 { Map=0; Sort=1; Selection=2; Other=3; };
struct ScanGeometry { u32 width; u32 prefix_levels; u32 record_bytes; };
struct ScanBuffer { u64 buffer; u64 offset; u64 range; };
struct ScanOptionalBuffer { ScanBuffer value; u32 present; };
struct ScanBinding { ScanOptionalBuffer buffer; usize index; };
struct ScanSet {
    array<ScanBinding,2> bindings;
    ScanOptionalBuffer auxiliary;
    ScanOptionalBuffer arguments;
    ScanOptionalBuffer selection;
    ScanOptionalBuffer source;
};
struct ScanDescriptors {
    address context;
    usize temporary;
    cfn<ScanBuffer,address,usize> buffer;
    cfn<u32,address,ScanSet,address> set;
};
enum ScanCommandKind:u32 { Barrier=0; BindPipeline=1; BindSet=2; Direct=3; Indirect=4; };
struct ScanCommand {
    ScanCommandKind kind;
    u32 source_stage;
    u32 target_stage;
    u32 source_access;
    u32 target_access;
    u32 groups;
    u64 handle;
    u64 offset;
};
struct ScanRecording {
    address context;
    address uniforms;
    cfn<void,address,ScanCommand> emit;
    u64 preparation;
    ScanOptionalBuffer arguments;
    ScanGeometry geometry;
    u32 stage_width;
    u32 partition;
    u32 limit_x;
    u32 limit_y;
};
struct ScanPlan {
    array<u64,4> kernels;
    u64 alternate;
    u32 count;
    usize argument_base;
};
struct ScanInputs {
    usize source;
    usize target;
    usize selection;
    ScanBuffer input;
    ScanBuffer output;
    ScanOptionalBuffer arguments;
    u64 first_set;
    u32 count;
    u32 segmented;
};

extern "C" bool uses_packed_dispatch(address words,usize count) on cpu;
extern "C" u32 scan_group_count(u32 count,u32 width) on cpu requires nonzero(width);
extern "C" usize scan_level_count(u32 count,u32 width) on cpu requires nonzero(width);
extern "C" usize prefix_continuation(ScanGeometry geometry,bool packed) on cpu;
extern "C" usize prefix_argument_records(ScanGeometry geometry,ScanDispatchKind kind,u32 count,u32 histogram,bool packed) on cpu
    requires nonzero(geometry.width);
extern "C" u32 allocate_scan_rows(u32 count,u32 width,u32 words,bool legacy,address context,
    cfn<u32,address,u32,u32> allocate) on cpu requires nonzero(width) requires nonzero(allocate);
extern "C" void record_prefix_prepare(ScanRecording recording,bool reused) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.stage_width);
extern "C" void record_prefix_dispatch(ScanRecording recording,u64 pipeline,usize level) on cpu
    requires nonzero(recording.emit);
extern "C" void record_scan_dispatch(ScanRecording recording,u64 pipeline,u32 count,usize level) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x) requires nonzero(recording.partition);
extern "C" u32 select_scan_sets(ScanDescriptors owner,ScanGeometry geometry,ScanInputs input,address output) on cpu
    requires nonzero(geometry.width) requires nonzero(owner.buffer) requires nonzero(owner.set);
extern "C" void record_scan_levels(ScanRecording recording,ScanPlan plan,address sets) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x) requires nonzero(recording.partition);
extern "C" u32 record_scan(ScanRecording recording,ScanPlan plan,ScanDescriptors owner,ScanInputs input,address sets,bool reused) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x) requires nonzero(recording.partition)
    requires nonzero(recording.stage_width) requires nonzero(owner.buffer) requires nonzero(owner.set);
extern "C" u32 record_segmented_reduce(ScanRecording recording,ScanPlan plan,ScanDescriptors owner,usize source,usize target,
    ScanOptionalBuffer arguments,bool reused) on cpu requires nonzero(recording.emit) requires nonzero(recording.geometry.width)
    requires nonzero(recording.limit_x) requires nonzero(recording.partition) requires nonzero(recording.stage_width)
    requires nonzero(owner.buffer) requires nonzero(owner.set);

struct WhereLayers {
    address context;
    usize count;
    cfn<address,address,address> next;
};
struct SortInputs { usize source; usize target; usize selection; u32 histogram; ScanOptionalBuffer arguments; };
struct SortSets { u64 initialize; array<u64,2> histogram; array<u64,2> scatter; u64 finish; };
struct SortDispatch { address kernels; usize keys; u32 count; u32 histogram; u64 alternate; u64 main; bool packed; };

extern "C" u32 allocate_collection_rows(u32 count,u32 width,u32 rows,bool legacy,address context,
    cfn<u32,address,u32,u32> allocate) on cpu requires nonzero(width) requires nonzero(allocate);
extern "C" u32 allocate_sort_rows(u32 count,u32 histogram,u32 width,bool legacy,address context,
    cfn<u32,address,u32,u32> allocate) on cpu requires nonzero(width) requires nonzero(allocate);
extern "C" u64 sort_descriptor_count(u32 histogram,u32 width) on cpu requires nonzero(width);
extern "C" u32 select_where_sets(ScanDescriptors owner,ScanGeometry geometry,u32 count,usize selection,
    ScanOptionalBuffer arguments,WhereLayers layers,address root,address finish) on cpu
    requires nonzero(owner.buffer) requires nonzero(owner.set) requires nonzero(layers.next) requires nonzero(geometry.width);
extern "C" void record_where(ScanRecording recording,ScanPlan plan,address sets,u64 finish,u64 scatter,u64 main,bool packed,bool reused) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x)
    requires nonzero(recording.partition) requires nonzero(recording.stage_width);
extern "C" u32 record_compact(ScanRecording recording,ScanPlan plan,ScanDescriptors owner,ScanInputs input,
    address sets,u64 finish,u32 count,bool reused) on cpu requires nonzero(recording.emit) requires nonzero(recording.geometry.width)
    requires nonzero(recording.limit_x) requires nonzero(recording.partition) requires nonzero(recording.stage_width)
    requires nonzero(owner.buffer) requires nonzero(owner.set);
extern "C" u32 select_sort_sets(ScanDescriptors owner,ScanGeometry geometry,SortInputs input,address scan_sets,
    address result) on cpu requires nonzero(owner.buffer) requires nonzero(owner.set) requires nonzero(geometry.width);
extern "C" void record_sort(ScanRecording recording,SortDispatch dispatch,SortSets sets,address scan_sets,bool reused) on cpu
    requires nonzero(recording.emit) requires nonzero(recording.geometry.width) requires nonzero(recording.limit_x)
    requires nonzero(recording.partition) requires nonzero(recording.stage_width);
