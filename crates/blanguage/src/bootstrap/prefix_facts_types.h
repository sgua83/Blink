module bootstrap.prefix_facts_types;
import codec.type_layout;
import codec.scalar_ranges;

struct PrefixWrite { u32 start; u32 end; u32 present; };
enum PrefixPredicate:u32 { Prefix=0; SameLength=1; Index=2; Range=3; Nonzero=4; Other=5; };
struct PrefixDeclaration { Text data; Text count; Text field; u32 kind; PrefixPredicate predicate; };
struct ElementComponentSpan { u32 word; u32 bytes; };
struct ElementWriteSpan { u32 first; u32 last; };
struct ElementContractField { ElementComponentSpan span; address scalar; };
struct ElementContractFact { usize binding; u32 word; u32 index; usize target; address scalar; BitPattern known; address ranges; usize count; };
struct ElementProofView { address ranges; usize count; address domains; u32 nonzero; };
