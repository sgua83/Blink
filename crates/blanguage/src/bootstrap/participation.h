module bootstrap.participation;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.names;
import bootstrap.declarations;

struct BodyState { u32 domain; u32 local; u32 host; u32 target; u32 requirement; };
struct BodyPlan { BodyState state; Slice body; };
struct CallEdge { u64 caller; u64 callee; u64 next; u32 statement; };

struct ResolutionCatalog { address catalog; cfn<u32,address> visible; };
struct CallScope { NameBytes module_name; NameRows imports; };
enum CallKind:u32 { Function=0; Record=1; Missing=2; Ambiguous=3; Stage=4; };
struct ResolvedCall { u64 callee; CallKind kind; };

extern "C" BodyPlan plan_body(SignatureNode source,u32 compiled,u32 requirement) on cpu;
extern "C" ResolvedCall resolve_call(NameBytes name,CallScope scope,
    ResolutionCatalog records,ResolutionCatalog functions) on cpu
    requires nonzero(records.visible) requires nonzero(functions.visible);

// The worker borrows its original declaration and records only its actual call inputs.
extern "C" BodyState scan_body(SignatureNode source,BodyPlan plan,address context,
    cfn<CallKind,address,NameBytes,u32> lookup) on cpu requires nonzero(lookup);

extern "C" bool solve(address states,u64 count,address calls,u64 call_count) on cpu;
