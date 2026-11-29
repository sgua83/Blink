module bootstrap.clause_storage;
import bootstrap.proof_facts;
import bootstrap.output_bindings;

enum StoredClauseKind : u32 {
    Impossible=0;
    Facts=1;
    Both=2;
    Either=3;
    Branch=4;
    Condition=5;
};

struct StoredClause { StoredClauseKind kind; u32 truth; };

struct SourceNode { u32 kind; address left; address right; address no; u32 truth; u32 empty; address condition; };
SourceNode clause_source(address clause) on cpu;

extern "C" address clause_impossible() on cpu;
extern "C" address clause_facts(address facts) on cpu;
extern "C" address clause_pair(StoredClauseKind kind, u32 truth, address first, address second) on cpu;
extern "C" void clause_retain(address payload) on cpu;
extern "C" void clause_retain_identity(address payload) on cpu;
extern "C" void clause_release_identity(address payload) on cpu;
extern "C" void clause_release(address payload) on cpu;

struct MutableQueryFacts { address owner; address facts; };
extern "C" address query_facts_read(address owner) on cpu;
extern "C" address query_facts_unique(address owner) on cpu;
extern "C" MutableQueryFacts query_facts_make_unique(address owner) on cpu;
extern "C" void query_facts_take(address owner,address output) on cpu;

extern "C" address checked_clause_facts(address facts,cfn<u32,address> conflict) on cpu
 requires nonzero(conflict);
extern "C" address combine_clause_both(address left,address right,cfn<u32,address> conflict) on cpu
 requires nonzero(conflict);
extern "C" address combine_clause_either(address left,address right,cfn<u32,address> conflict) on cpu
 requires nonzero(conflict);
enum PathTruth:u32 { Unknown=0; False=1; True=2; };

extern "C" u32 clause_possible(address value,cfn<u32,address> query) on cpu
    requires nonzero(query);
extern "C" PathTruth condition_truth_in(address value,address path,cfn<u32,address> conflict,cfn<u32,address> query) on cpu
    requires nonzero(conflict)
    requires nonzero(query);

struct RequiredClosureHost {
    cfn<address,address,address,address,EqualityMembers> evaluate;
    cfn<address,address,address> adopt;
    cfn<void,address> discard;
    cfn<u32,address,address,address> numeric;
    cfn<u32,address,address> conflict;
};
extern "C" u32 required_fact_closure(address context,address input,address output,address roots,RequiredClosureHost host) on cpu
    requires nonzero(host.evaluate)
    requires nonzero(host.adopt)
    requires nonzero(host.discard)
    requires nonzero(host.numeric)
    requires nonzero(host.conflict);

extern "C" address required_cache_lookup(address cache,address source,address environment,usize entry_stride) on cpu;
extern "C" address required_cache_reserve(address cache,address source,address environment,usize entry_stride,
    cfn<void,address> drop_result) on cpu requires nonzero(drop_result)
    requires nonzero(entry_stride);
extern "C" void required_cache_clear(address cache,usize entry_stride,cfn<void,address> drop_result) on cpu
    requires nonzero(drop_result);

extern "C" address combine_clause_branch(address parent,address condition,u32 truth) on cpu;

extern "C" void clause_walk_drop(address owner) on cpu;
extern "C" void clause_fact_walk_start(address owner,address context,cfn<address,address> next) on cpu
    requires nonzero(next);
extern "C" address clause_fact_walk_next(address owner) on cpu;
extern "C" u32 clause_input_identities(address owner,address context,u32 nested_domains,cfn<u32,address,address> accept) on cpu
    requires nonzero(accept);
