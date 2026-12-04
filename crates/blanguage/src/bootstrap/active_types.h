module bootstrap.active_types;
import bootstrap.names;

enum TypeIdentity:u32 {
    Record=0; Cleanup=1; NamedSet=2; Reference=3;
    StoredBorrow=4; StoredCleanupBorrow=5; StoredCleanupRequirement=6;
};

bool enter_type(address active, TypeIdentity kind, NameBytes name) on cpu;
void leave_type(address active, TypeIdentity kind, NameBytes name) on cpu;
extern "C" void release_types(address active) on cpu;

// Member names borrow the original declaration for the record expansion.
enum MemberKind:u32 { Name=0; Tag=1; };
struct MemberKey { MemberKind kind; NameBytes name; u32 tag; };
bool enter_member(address members, MemberKey key) on cpu;
