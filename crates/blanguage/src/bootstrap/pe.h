module bootstrap.pe;
import bootstrap.combine;
import bootstrap.host_file;

// Original combined sections and relocations live through the synchronous write.
struct PeLinkSource {
    address rows; u64 row_count; address groups; u64 group_count;
    address relocations; u64 relocation_count; u64 import_count; u64 absolute_count; u64 stack_reserve;
};
struct PeWriteResult { HostBytes bytes; u64 error; u32 status; u32 kind; };

struct PeCombination { CombineIssue issue; PeWriteResult written; };
extern "C" PeCombination link_objects(CombineSource source,u64 stack_reserve) on cpu;
