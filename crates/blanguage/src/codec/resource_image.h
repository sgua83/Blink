module codec.resource_image;
import codec.value_wire;

struct ResourceExternalNameFields {address library;address symbol;};

struct ResourceExternalNameWriter {cfn<void,address,address> library;cfn<void,address,address> symbol;};

struct ResourceExternalNameReader {cfn<ReadStatus,address,address> library;cfn<ReadStatus,address,address> symbol;};

struct ResourceSortCodeFields {address source;address target;address initialize;address histogram;address scatter;address gather;};

struct ResourceSortCodeWriter {cfn<void,address,address> source;cfn<void,address,address> target;cfn<void,address,address> initialize;cfn<void,address,address> histogram;cfn<void,address,address> scatter;cfn<void,address,address> gather;};

struct ResourceSortCodeReader {cfn<ReadStatus,address,address> source;cfn<ReadStatus,address,address> target;cfn<ReadStatus,address,address> initialize;cfn<ReadStatus,address,address> histogram;cfn<ReadStatus,address,address> scatter;cfn<ReadStatus,address,address> gather;};

struct ResourceShaderCodeFields {address words;address ranks;};

struct ResourceShaderCodeWriter {cfn<void,address,address> words;cfn<void,address,address> ranks;};

struct ResourceShaderCodeReader {cfn<ReadStatus,address,address> words;cfn<ReadStatus,address,address> ranks;};

struct ResourceGpuStageCodeFields {address main;address tail;address scan_add;address finish;address dispatch;address selector;address additional;};

struct ResourceGpuStageCodeWriter {cfn<void,address,address> main;cfn<void,address,address> tail;cfn<void,address,address> scan_add;cfn<void,address,address> finish;cfn<void,address,address> dispatch;cfn<void,address,address> selector;cfn<void,address,address> additional;};

struct ResourceGpuStageCodeReader {cfn<ReadStatus,address,address> main;cfn<ReadStatus,address,address> tail;cfn<ReadStatus,address,address> scan_add;cfn<ReadStatus,address,address> finish;cfn<ReadStatus,address,address> dispatch;cfn<ReadStatus,address,address> selector;cfn<ReadStatus,address,address> additional;};

struct ResourceModuleFields {address types;address images;};

struct ResourceModuleWriter {cfn<void,address,address> types;cfn<void,address,address> images;};

struct ResourceModuleReader {cfn<ReadStatus,address,address> types;cfn<ReadStatus,address,address> images;};

struct ResourceImageVariants {cfn<ReadStatus,address,address> cpu;cfn<ReadStatus,address,address> gpu;};

struct ContinuationLayout {
    usize payload;
    usize code_bytes;
    usize scan_source;
};

struct StageCodeLayout {
    usize payload;
    usize element_continuation;
    usize element_result;
};

struct StageCodeWriter {
    cfn<void,address,address> main;
    cfn<void,address,address> continuation;
    cfn<void,address,address> sort;
};

struct StageCodeReader {
    cfn<ReadStatus,address,address> main;
    cfn<ReadStatus,address,address> continuation;
    cfn<ReadStatus,address,address> sort;
    cfn<void,address> release_main;
    cfn<void,address> release_continuation;
};

struct ResourceNativeImageFields {address plan;address stages;address functions;address resources;address module_code;};

struct ResourceNativeImageWriter {cfn<void,address,address> plan;cfn<void,address,address> stages;cfn<void,address,address> functions;cfn<void,address,address> resources;cfn<void,address,address> module_code;};

struct ResourceNativeImageReader {cfn<ReadStatus,address,address> plan;cfn<ReadStatus,address,address> stages;cfn<ReadStatus,address,address> functions;cfn<ReadStatus,address,address> resources;cfn<ReadStatus,address,address> module_code;};

struct ResourceGpuImageFields {address plan;address stages;};

struct ResourceGpuImageWriter {
    cfn<void,address,address> plan;
    cfn<void,address,address> stages;
    usize texture_stages;
    cfn<void,address,usize,address> texture_slots;
};

struct ResourceGpuImageReader {
    cfn<ReadStatus,address,address> plan;
    cfn<ReadStatus,address,address> stages;
    cfn<usize,address> texture_stages;
    cfn<ReadStatus,address,address,usize> texture_slots;
};

extern "C" void resource_write_external_name(address output,ResourceExternalNameFields fields,ResourceExternalNameWriter host) on cpu requires nonzero(host.library) requires nonzero(host.symbol);

extern "C" ReadStatus resource_read_external_name(address context,ResourceExternalNameFields fields,ResourceExternalNameReader host) on cpu requires nonzero(host.library) requires nonzero(host.symbol);

extern "C" void resource_write_sort_code(address output,ResourceSortCodeFields fields,ResourceSortCodeWriter host) on cpu requires nonzero(host.source) requires nonzero(host.target) requires nonzero(host.initialize) requires nonzero(host.histogram) requires nonzero(host.scatter) requires nonzero(host.gather);

extern "C" ReadStatus resource_read_sort_code(address context,ResourceSortCodeFields fields,ResourceSortCodeReader host) on cpu requires nonzero(host.source) requires nonzero(host.target) requires nonzero(host.initialize) requires nonzero(host.histogram) requires nonzero(host.scatter) requires nonzero(host.gather);

extern "C" void resource_write_shader_code(address output,ResourceShaderCodeFields fields,ResourceShaderCodeWriter host) on cpu requires nonzero(host.words) requires nonzero(host.ranks);

extern "C" ReadStatus resource_read_shader_code(address context,ResourceShaderCodeFields fields,ResourceShaderCodeReader host) on cpu requires nonzero(host.words) requires nonzero(host.ranks);

extern "C" void resource_write_gpu_stage_code(address output,ResourceGpuStageCodeFields fields,ResourceGpuStageCodeWriter host) on cpu requires nonzero(host.main) requires nonzero(host.tail) requires nonzero(host.scan_add) requires nonzero(host.finish) requires nonzero(host.dispatch) requires nonzero(host.selector) requires nonzero(host.additional);

extern "C" ReadStatus resource_read_gpu_stage_code(address context,ResourceGpuStageCodeFields fields,ResourceGpuStageCodeReader host) on cpu requires nonzero(host.main) requires nonzero(host.tail) requires nonzero(host.scan_add) requires nonzero(host.finish) requires nonzero(host.dispatch) requires nonzero(host.selector) requires nonzero(host.additional);

extern "C" void resource_write_module(address output,ResourceModuleFields fields,ResourceModuleWriter host) on cpu requires nonzero(host.types) requires nonzero(host.images);

extern "C" ReadStatus resource_read_module(address context,ResourceModuleFields fields,ResourceModuleReader host) on cpu requires nonzero(host.types) requires nonzero(host.images);

extern "C" void resource_write_tagged(u32 tag,address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" ReadStatus resource_read_image(Bytes input,inout u64 position,u32 linked,address context,address output,ResourceImageVariants host) on cpu requires nonzero(host.cpu) requires nonzero(host.gpu);

extern "C" void resource_write_continuation_code(address value,address output,ContinuationLayout layout,cfn<void,address,address> write_code,cfn<void,address,address,u64> append) on cpu requires nonzero(write_code) requires nonzero(append);

extern "C" ReadStatus resource_read_continuation_code(Bytes input,inout u64 position,address context,address output,ContinuationLayout layout,cfn<ReadStatus,address,address> read_code,cfn<void,address> release_code) on cpu requires nonzero(read_code) requires nonzero(release_code);

extern "C" void resource_write_cpu_stage_code(address value,address output,StageCodeLayout layout,StageCodeWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.main) requires nonzero(host.continuation) requires nonzero(host.sort) requires nonzero(append);

extern "C" ReadStatus resource_read_cpu_stage_code(Bytes input,inout u64 position,address context,address output,StageCodeLayout layout,StageCodeReader host) on cpu requires nonzero(host.main) requires nonzero(host.continuation) requires nonzero(host.sort) requires nonzero(host.release_main) requires nonzero(host.release_continuation);

extern "C" void resource_write_native_image(address output,ResourceNativeImageFields fields,ResourceNativeImageWriter host) on cpu requires nonzero(host.plan) requires nonzero(host.stages) requires nonzero(host.functions) requires nonzero(host.resources) requires nonzero(host.module_code);

extern "C" ReadStatus resource_read_native_image(address context,ResourceNativeImageFields fields,ResourceNativeImageReader host) on cpu requires nonzero(host.plan) requires nonzero(host.stages) requires nonzero(host.functions) requires nonzero(host.resources) requires nonzero(host.module_code);

extern "C" void resource_write_gpu_image(address output,ResourceGpuImageFields fields,ResourceGpuImageWriter host) on cpu requires nonzero(host.plan) requires nonzero(host.stages) requires nonzero(host.texture_slots);

extern "C" ReadStatus resource_read_gpu_image(address context,ResourceGpuImageFields fields,ResourceGpuImageReader host) on cpu requires nonzero(host.plan) requires nonzero(host.stages) requires nonzero(host.texture_stages) requires nonzero(host.texture_slots);

// The public SDK types supply their parameterized C payload offsets.
enum CpuStageKind:u32 {
    Element=0; ReductionTail=1; ScanAdd=2; CompactScatter=3; SegmentedFinish=4; Scan=5; Sort=6;
};
struct CpuStageLayout {
    usize payload; usize element_continuation; usize element_result;
    usize sort_initialize; usize sort_entries; usize continuation_payload; usize scan_source;
    usize code_bytes;
};
struct CpuCodeSlots { address first; address second; address third; };
struct CpuCodeParts { CpuCodeSlots entries; address initialize; };
struct CpuStageFields { CpuStageKind kind; u32 result; usize words; usize source; usize target; CpuCodeParts code; };
struct CpuStageWrite {
    address output; address continuation; CpuStageLayout layout;
    cfn<void,address,address> move_code;
    cfn<void,address,address> move_initializers;
    cfn<void,address,address> put_continuation;
};
extern "C" void write_cpu_stage(CpuStageFields fields,CpuStageWrite out) on cpu
    requires nonzero(out.move_code) requires nonzero(out.move_initializers) requires nonzero(out.put_continuation);
extern "C" CpuStageFields cpu_stage_code(address stage,CpuStageLayout layout,cfn<address,address> view_continuation) on cpu
    requires nonzero(view_continuation);
