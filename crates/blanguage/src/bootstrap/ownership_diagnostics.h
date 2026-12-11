module bootstrap.ownership_diagnostics;
import bootstrap.names;

extern "C" void format_ownership_diagnostic(
    u32 domain, u32 status, NameBytes name,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit);

extern "C" void format_residency_parameter_diagnostic(
    NameBytes function_name, u64 parameter_index, NameBytes path_text, u32 gpu,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit);
