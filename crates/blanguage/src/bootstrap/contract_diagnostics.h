module bootstrap.contract_diagnostics;
import bootstrap.c_function;
import bootstrap.names;

extern "C" void format_contract_diagnostic(
    u32 domain, u32 status, NameBytes first, NameBytes second,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit);
