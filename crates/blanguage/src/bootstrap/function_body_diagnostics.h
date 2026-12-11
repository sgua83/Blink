module bootstrap.function_body_diagnostics;
import bootstrap.names;

extern "C" void format_body_diagnostic(
    u32 domain, u32 status, NameBytes name, NameBytes extra, address context,
    cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit);
