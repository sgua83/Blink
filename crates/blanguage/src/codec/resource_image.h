module codec.resource_image;
import codec.value_wire;

struct ResourceExternalNameFields {address library;address symbol;};

struct ResourceExternalNameWriter {cfn<void,address,address> library;cfn<void,address,address> symbol;};

struct ResourceExternalNameReader {cfn<ReadStatus,address,address> library;cfn<ReadStatus,address,address> symbol;};

struct ResourceModuleCodeFields {address sections;address symbols;};

struct ResourceModuleCodeWriter {cfn<void,address,address> sections;cfn<void,address,address> symbols;};

struct ResourceModuleCodeReader {cfn<ReadStatus,address,address> sections;cfn<ReadStatus,address,address> symbols;};

struct ResourceModuleSectionFields {address name;address bytes;address flags;address relocations;};

struct ResourceModuleSectionWriter {cfn<void,address,address> name;cfn<void,address,address> bytes;cfn<void,address,address> flags;cfn<void,address,address> relocations;};

struct ResourceModuleSectionReader {cfn<ReadStatus,address,address> name;cfn<ReadStatus,address,address> bytes;cfn<ReadStatus,address,address> flags;cfn<ReadStatus,address,address> relocations;};

struct ResourceModuleRelocationFields {address offset;address kind;address target;};

struct ResourceModuleRelocationWriter {cfn<void,address,address> offset;cfn<void,address,address> kind;cfn<void,address,address> target;};

struct ResourceModuleRelocationReader {cfn<ReadStatus,address,address> offset;cfn<ReadStatus,address,address> kind;cfn<ReadStatus,address,address> target;};

struct ResourceNativeRelocationFields {address offset;address target;};

struct ResourceNativeRelocationWriter {cfn<void,address,address> offset;cfn<void,address,address> target;};

struct ResourceNativeRelocationReader {cfn<ReadStatus,address,address> offset;cfn<ReadStatus,address,address> target;};

struct ResourceNativeCodeFields {address bytes;address relocations;address stack_bytes;address calls;address function_end;address unwind;};

struct ResourceNativeCodeWriter {cfn<void,address,address> bytes;cfn<void,address,address> relocations;cfn<void,address,address> stack_bytes;cfn<void,address,address> calls;cfn<void,address,address> function_end;cfn<void,address,address> unwind;};

struct ResourceNativeCodeReader {cfn<ReadStatus,address,address> bytes;cfn<ReadStatus,address,address> relocations;cfn<ReadStatus,address,address> stack_bytes;cfn<ReadStatus,address,address> calls;cfn<ReadStatus,address,address> function_end;cfn<ReadStatus,address,address> unwind;};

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

struct ResourceModuleTargetVariants {cfn<ReadStatus,address,address> section;cfn<ReadStatus,address,address> import;};

struct ResourceModuleTargetSectionFieldsFields {address section;address value;};

struct ResourceModuleTargetSectionFieldsWriter {cfn<void,address,address> section;cfn<void,address,address> value;};

struct ResourceModuleTargetSectionFieldsReader {cfn<ReadStatus,address,address> section;cfn<ReadStatus,address,address> value;};

struct ResourceNativeSymbolVariants {cfn<ReadStatus,address,address> print;cfn<ReadStatus,address,address> external;cfn<ReadStatus,address,address> function;};

struct ResourceRangeResultVariants {cfn<ReadStatus,address,address> none;cfn<ReadStatus,address,address> values;};

struct ResourceContinuationCodeVariants {cfn<ReadStatus,address,address> reduction_tail;cfn<ReadStatus,address,address> scan_add;cfn<ReadStatus,address,address> compact_scatter;cfn<ReadStatus,address,address> segmented_finish;cfn<ReadStatus,address,address> scan;};

struct ResourceContinuationCodeScanFieldsFields {address prefix;address apply;address source;address target;};

struct ResourceContinuationCodeScanFieldsWriter {cfn<void,address,address> prefix;cfn<void,address,address> apply;cfn<void,address,address> source;cfn<void,address,address> target;};

struct ResourceContinuationCodeScanFieldsReader {cfn<ReadStatus,address,address> prefix;cfn<ReadStatus,address,address> apply;cfn<ReadStatus,address,address> source;cfn<ReadStatus,address,address> target;};

struct ResourceCpuStageCodeVariants {cfn<ReadStatus,address,address> element;cfn<ReadStatus,address,address> sort;};

struct ResourceCpuStageCodeElementFieldsFields {address main;address continuation;address result;};

struct ResourceCpuStageCodeElementFieldsWriter {cfn<void,address,address> main;cfn<void,address,address> continuation;cfn<void,address,address> result;};

struct ResourceCpuStageCodeElementFieldsReader {cfn<ReadStatus,address,address> main;cfn<ReadStatus,address,address> continuation;cfn<ReadStatus,address,address> result;};

struct ResourceNativeImageFields {address plan;address stages;address functions;address resources;address module_code;};

struct ResourceNativeImageWriter {cfn<void,address,address> plan;cfn<void,address,address> stages;cfn<void,address,address> functions;cfn<void,address,address> resources;cfn<void,address,address> module_code;};

struct ResourceNativeImageReader {cfn<ReadStatus,address,address> plan;cfn<ReadStatus,address,address> stages;cfn<ReadStatus,address,address> functions;cfn<ReadStatus,address,address> resources;cfn<ReadStatus,address,address> module_code;};

struct ResourceGpuImageFields {address plan;address stages;};

struct ResourceGpuImageWriter {
 cfn<void,address,address> plan;
 cfn<void,address,address> stages;
 cfn<u32,address> writable_textures;
    cfn<usize,address> stage_count;
 cfn<void,address,usize,address> texture_slots;
};

struct ResourceGpuImageReader {
 cfn<ReadStatus,address,address> plan;
 cfn<ReadStatus,address,address> stages;
 cfn<u32,address> writable_textures;
    cfn<usize,address> stage_count;
 cfn<ReadStatus,address,address,usize> texture_slots;
};

extern "C" void resource_write_external_name(address output,ResourceExternalNameFields fields,ResourceExternalNameWriter host) on cpu requires nonzero(host.library) requires nonzero(host.symbol);

extern "C" ReadStatus resource_read_external_name(address context,ResourceExternalNameFields fields,ResourceExternalNameReader host) on cpu requires nonzero(host.library) requires nonzero(host.symbol);

extern "C" void resource_write_module_code(address output,ResourceModuleCodeFields fields,ResourceModuleCodeWriter host) on cpu requires nonzero(host.sections) requires nonzero(host.symbols);

extern "C" ReadStatus resource_read_module_code(address context,ResourceModuleCodeFields fields,ResourceModuleCodeReader host) on cpu requires nonzero(host.sections) requires nonzero(host.symbols);

extern "C" void resource_write_module_section(address output,ResourceModuleSectionFields fields,ResourceModuleSectionWriter host) on cpu requires nonzero(host.name) requires nonzero(host.bytes) requires nonzero(host.flags) requires nonzero(host.relocations);

extern "C" ReadStatus resource_read_module_section(address context,ResourceModuleSectionFields fields,ResourceModuleSectionReader host) on cpu requires nonzero(host.name) requires nonzero(host.bytes) requires nonzero(host.flags) requires nonzero(host.relocations);

extern "C" void resource_write_module_relocation(address output,ResourceModuleRelocationFields fields,ResourceModuleRelocationWriter host) on cpu requires nonzero(host.offset) requires nonzero(host.kind) requires nonzero(host.target);

extern "C" ReadStatus resource_read_module_relocation(address context,ResourceModuleRelocationFields fields,ResourceModuleRelocationReader host) on cpu requires nonzero(host.offset) requires nonzero(host.kind) requires nonzero(host.target);

extern "C" void resource_write_native_relocation(address output,ResourceNativeRelocationFields fields,ResourceNativeRelocationWriter host) on cpu requires nonzero(host.offset) requires nonzero(host.target);

extern "C" ReadStatus resource_read_native_relocation(address context,ResourceNativeRelocationFields fields,ResourceNativeRelocationReader host) on cpu requires nonzero(host.offset) requires nonzero(host.target);

extern "C" void resource_write_native_code(address output,ResourceNativeCodeFields fields,ResourceNativeCodeWriter host) on cpu requires nonzero(host.bytes) requires nonzero(host.relocations) requires nonzero(host.stack_bytes) requires nonzero(host.calls) requires nonzero(host.function_end) requires nonzero(host.unwind);

extern "C" ReadStatus resource_read_native_code(address context,ResourceNativeCodeFields fields,ResourceNativeCodeReader host) on cpu requires nonzero(host.bytes) requires nonzero(host.relocations) requires nonzero(host.stack_bytes) requires nonzero(host.calls) requires nonzero(host.function_end) requires nonzero(host.unwind);

extern "C" void resource_write_sort_code(address output,ResourceSortCodeFields fields,ResourceSortCodeWriter host) on cpu requires nonzero(host.source) requires nonzero(host.target) requires nonzero(host.initialize) requires nonzero(host.histogram) requires nonzero(host.scatter) requires nonzero(host.gather);

extern "C" ReadStatus resource_read_sort_code(address context,ResourceSortCodeFields fields,ResourceSortCodeReader host) on cpu requires nonzero(host.source) requires nonzero(host.target) requires nonzero(host.initialize) requires nonzero(host.histogram) requires nonzero(host.scatter) requires nonzero(host.gather);

extern "C" void resource_write_shader_code(address output,ResourceShaderCodeFields fields,ResourceShaderCodeWriter host) on cpu requires nonzero(host.words) requires nonzero(host.ranks);

extern "C" ReadStatus resource_read_shader_code(address context,ResourceShaderCodeFields fields,ResourceShaderCodeReader host) on cpu requires nonzero(host.words) requires nonzero(host.ranks);

extern "C" void resource_write_gpu_stage_code(address output,ResourceGpuStageCodeFields fields,ResourceGpuStageCodeWriter host) on cpu requires nonzero(host.main) requires nonzero(host.tail) requires nonzero(host.scan_add) requires nonzero(host.finish) requires nonzero(host.dispatch) requires nonzero(host.selector) requires nonzero(host.additional);

extern "C" ReadStatus resource_read_gpu_stage_code(address context,ResourceGpuStageCodeFields fields,ResourceGpuStageCodeReader host) on cpu requires nonzero(host.main) requires nonzero(host.tail) requires nonzero(host.scan_add) requires nonzero(host.finish) requires nonzero(host.dispatch) requires nonzero(host.selector) requires nonzero(host.additional);

extern "C" void resource_write_module(address output,ResourceModuleFields fields,ResourceModuleWriter host) on cpu requires nonzero(host.types) requires nonzero(host.images);

extern "C" ReadStatus resource_read_module(address context,ResourceModuleFields fields,ResourceModuleReader host) on cpu requires nonzero(host.types) requires nonzero(host.images);

extern "C" ReadStatus resource_read_image(Bytes input,inout u64 position,address context,address output,ResourceImageVariants host) on cpu requires nonzero(host.cpu) requires nonzero(host.gpu);

extern "C" void resource_write_image_cpu(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" void resource_write_image_gpu(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" ReadStatus resource_read_linked_image(Bytes input,inout u64 position,address context,address output,ResourceImageVariants host) on cpu requires nonzero(host.cpu) requires nonzero(host.gpu);

extern "C" void resource_write_linked_image_cpu(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" ReadStatus resource_read_module_target(Bytes input,inout u64 position,address context,address output,ResourceModuleTargetVariants host) on cpu requires nonzero(host.section) requires nonzero(host.import);

extern "C" void resource_write_module_target_section_fields(address output,ResourceModuleTargetSectionFieldsFields fields,ResourceModuleTargetSectionFieldsWriter host) on cpu requires nonzero(host.section) requires nonzero(host.value);

extern "C" ReadStatus resource_read_module_target_section_fields(address context,ResourceModuleTargetSectionFieldsFields fields,ResourceModuleTargetSectionFieldsReader host) on cpu requires nonzero(host.section) requires nonzero(host.value);

extern "C" void resource_write_module_target_section(address output,ResourceModuleTargetSectionFieldsFields fields,ResourceModuleTargetSectionFieldsWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(append) requires nonzero(host.section) requires nonzero(host.value);

extern "C" void resource_write_module_target_import(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" ReadStatus resource_read_native_symbol(Bytes input,inout u64 position,address context,address output,ResourceNativeSymbolVariants host) on cpu requires nonzero(host.print) requires nonzero(host.external) requires nonzero(host.function);

extern "C" void resource_write_native_symbol_print(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" void resource_write_native_symbol_external(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" void resource_write_native_symbol_function(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" ReadStatus resource_read_range_result(Bytes input,inout u64 position,address context,address output,ResourceRangeResultVariants host) on cpu requires nonzero(host.none) requires nonzero(host.values);

extern "C" void resource_write_range_result_none(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void resource_write_range_result_values(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" ReadStatus resource_read_continuation_code(Bytes input,inout u64 position,address context,address output,ResourceContinuationCodeVariants host) on cpu requires nonzero(host.reduction_tail) requires nonzero(host.scan_add) requires nonzero(host.compact_scatter) requires nonzero(host.segmented_finish) requires nonzero(host.scan);

extern "C" void resource_write_continuation_code_reduction_tail(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" void resource_write_continuation_code_scan_add(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" void resource_write_continuation_code_compact_scatter(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" void resource_write_continuation_code_segmented_finish(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" void resource_write_continuation_code_scan_fields(address output,ResourceContinuationCodeScanFieldsFields fields,ResourceContinuationCodeScanFieldsWriter host) on cpu requires nonzero(host.prefix) requires nonzero(host.apply) requires nonzero(host.source) requires nonzero(host.target);

extern "C" ReadStatus resource_read_continuation_code_scan_fields(address context,ResourceContinuationCodeScanFieldsFields fields,ResourceContinuationCodeScanFieldsReader host) on cpu requires nonzero(host.prefix) requires nonzero(host.apply) requires nonzero(host.source) requires nonzero(host.target);

extern "C" void resource_write_continuation_code_scan(address output,ResourceContinuationCodeScanFieldsFields fields,ResourceContinuationCodeScanFieldsWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(append) requires nonzero(host.prefix) requires nonzero(host.apply) requires nonzero(host.source) requires nonzero(host.target);

extern "C" ReadStatus resource_read_cpu_stage_code(Bytes input,inout u64 position,address context,address output,ResourceCpuStageCodeVariants host) on cpu requires nonzero(host.element) requires nonzero(host.sort);

extern "C" void resource_write_cpu_stage_code_element_fields(address output,ResourceCpuStageCodeElementFieldsFields fields,ResourceCpuStageCodeElementFieldsWriter host) on cpu requires nonzero(host.main) requires nonzero(host.continuation) requires nonzero(host.result);

extern "C" ReadStatus resource_read_cpu_stage_code_element_fields(address context,ResourceCpuStageCodeElementFieldsFields fields,ResourceCpuStageCodeElementFieldsReader host) on cpu requires nonzero(host.main) requires nonzero(host.continuation) requires nonzero(host.result);

extern "C" void resource_write_cpu_stage_code_element(address output,ResourceCpuStageCodeElementFieldsFields fields,ResourceCpuStageCodeElementFieldsWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(append) requires nonzero(host.main) requires nonzero(host.continuation) requires nonzero(host.result);

extern "C" void resource_write_cpu_stage_code_sort(address value,address output,cfn<void,address,address> payload,cfn<void,address,address,u64> append) on cpu requires nonzero(payload) requires nonzero(append);

extern "C" void resource_write_native_image(address output,ResourceNativeImageFields fields,ResourceNativeImageWriter host) on cpu requires nonzero(host.plan) requires nonzero(host.stages) requires nonzero(host.functions) requires nonzero(host.resources) requires nonzero(host.module_code);

extern "C" ReadStatus resource_read_native_image(address context,ResourceNativeImageFields fields,ResourceNativeImageReader host) on cpu requires nonzero(host.plan) requires nonzero(host.stages) requires nonzero(host.functions) requires nonzero(host.resources) requires nonzero(host.module_code);

extern "C" void resource_write_gpu_image(address output,ResourceGpuImageFields fields,ResourceGpuImageWriter host) on cpu requires nonzero(host.plan) requires nonzero(host.stages)
 requires nonzero(host.writable_textures) requires nonzero(host.stage_count) requires nonzero(host.texture_slots);

extern "C" ReadStatus resource_read_gpu_image(address context,ResourceGpuImageFields fields,ResourceGpuImageReader host) on cpu requires nonzero(host.plan) requires nonzero(host.stages)
 requires nonzero(host.writable_textures) requires nonzero(host.stage_count) requires nonzero(host.texture_slots);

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
