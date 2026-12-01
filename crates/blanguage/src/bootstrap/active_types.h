module bootstrap.active_types;
import bootstrap.names;

enum TypeIdentity:u32 { Record=0; Cleanup=1; NamedSet=2; };

bool enter_type(address active, TypeIdentity kind, NameBytes name) on cpu;
void leave_type(address active, TypeIdentity kind, NameBytes name) on cpu;
extern "C" void release_types(address active) on cpu;
