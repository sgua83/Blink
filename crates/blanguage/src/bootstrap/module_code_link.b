module bootstrap.module_code_link;
import codec.module_code_store;

extern "C" CombinedModuleCode module_code_combine(
    CombineSource source,
    address local,
    u64 local_count
) on cpu {
    CombinedModule owned = module_image(source, local, local_count);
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
