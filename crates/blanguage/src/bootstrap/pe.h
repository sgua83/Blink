module bootstrap.pe;
import bootstrap.combine;

// Original combined sections and relocations live through the synchronous write.
struct PeLinkSource {
    address rows; u64 row_count; address groups; u64 group_count;
    address relocations; u64 relocation_count; u64 import_count; u64 absolute_count; u64 stack_reserve;
};
struct PeOutput {
    address context;
    cfn<address,address,usize> reserve;
};
struct PeWriteResult { u64 error; u32 status; u32 kind; usize length; };

struct PeCombination { CombineIssue issue; PeWriteResult written; };
extern "C" PeCombination link_objects(CombineSource source,u64 stack_reserve,PeOutput output) on cpu
    requires nonzero(source.object) requires nonzero(source.relocation_count)
    requires nonzero(source.section) requires nonzero(source.symbol)
    requires nonzero(source.relocation) requires nonzero(source.frame) requires nonzero(output.reserve);
