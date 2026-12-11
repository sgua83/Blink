module bootstrap.prefix_diagnostics;
import bootstrap.names;

extern "C" void format_prefix_diagnostic(
    u32 domain, u32 status, NameBytes extra,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit);
