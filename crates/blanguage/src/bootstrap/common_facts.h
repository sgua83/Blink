module bootstrap.common_facts;
import bootstrap.scalar_fold;

import bootstrap.output_bindings;

struct CommonSide { address facts; u32 writable; };
struct DisjunctionInput {
    address environment;
    address roots;
    EqualityMembers members;
    CommonSide left;
    CommonSide right;
    address cached;
    address new_cache;
};
enum CommonResultKind:u32 { Owned=0; Left=1; Right=2; Shared=3; };
struct CommonResult { CommonResultKind kind; u32 cache_created; };

extern "C" CommonResult fold_disjunction(DisjunctionInput input,address output) on cpu;
extern "C" KnownProjection known_fact_values(address sets,u64 count,address identity,address scalar) on cpu;
