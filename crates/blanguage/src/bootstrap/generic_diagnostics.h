module bootstrap.generic_diagnostics;
import bootstrap.c_function;
import bootstrap.names;

extern "C" void format_generic_diagnostic(
    u32 domain, u32 status, NameBytes name, NameBytes first_text, NameBytes second_text,
    u32 first_value, u32 second_value, address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit);
