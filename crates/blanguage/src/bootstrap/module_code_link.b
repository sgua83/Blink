module bootstrap.module_code_link;
import codec.module_code_store;

extern "C" CombinedModuleCode module_code_combine(
    address product,
    address local,
    u64 local_count
) on cpu {
    u32 failed = 0;
    LinkProjection projection = project_selection_handle(product, failed);
    if (failed != 0) {
        return CombinedModuleCode(CombineIssue(7u64, CombineName(address(), 0u64)), address());
    }
    CombinedModule owned = module_image(projection.source, local, local_count);
    release(projection.storage);
    if (owned.issue.error != 0u64) {
        release_module_image(owned.storage, owned.pool);
        return CombinedModuleCode(owned.issue, address());
    }
    address code = module_code_from_combined(
        owned.sections,
        owned.section_count,
        owned.bytes,
        owned.symbols,
        owned.symbol_count,
        owned.relocations,
        owned.relocation_count
    );
    release_module_image(owned.storage, owned.pool);
    return CombinedModuleCode(owned.issue, code);
}
