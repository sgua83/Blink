module bootstrap.stage_diagnostics;
import bootstrap.names;

extern "C" void format_stage_diagnostic(
    u32 domain, u32 status, NameBytes name, NameBytes extra, address context,
    cfn<void,address,u32,NameBytes> emit) on cpu
    requires nonzero(emit);
