module bootstrap.application_diagnostics;
import bootstrap.c_function;
import bootstrap.names;

extern "C" void format_application_diagnostic(
    u32 domain, u32 status, NameBytes name,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit);
