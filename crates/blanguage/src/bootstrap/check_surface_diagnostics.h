module bootstrap.check_surface_diagnostics;
import bootstrap.names;

extern "C" void format_surface_diagnostic(
    u32 domain, u32 status, NameBytes name, address context,
    cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit);
