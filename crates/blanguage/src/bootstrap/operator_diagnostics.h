module bootstrap.operator_diagnostics;
import bootstrap.c_function;
import bootstrap.names;

extern "C" void format_operator_diagnostic(
    u32 domain, u32 status, NameBytes first, NameBytes second, NameBytes third, u64 value,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit);
