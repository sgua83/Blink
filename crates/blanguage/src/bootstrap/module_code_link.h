module bootstrap.module_code_link;
import bootstrap.combine;

struct CombinedModuleCode {
    CombineIssue issue;
    address module_code;
};

extern "C" CombinedModuleCode module_code_combine(
    CombineSource source,
    address local,
    u64 local_count
) on cpu;
