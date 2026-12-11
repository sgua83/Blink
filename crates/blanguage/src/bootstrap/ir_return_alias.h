module bootstrap.ir_return_alias;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;

struct ReturnAliasFunction { address unit; Node body; };
struct ReturnAliasCall { ReturnAliasFunction function; address bindings; usize parameters; };

extern "C" void returned_input_aliases(ReturnAliasFunction function,
    Host ir, address module,
    cfn<ReturnAliasCall,address,address,address> call,
    cfn<Span,address,usize> arguments,
    cfn<u32,address,address> origin,
    cfn<u32,address,usize,usize> compiled,
    address result, cfn<void,address,usize,usize> emit) on cpu
    requires nonzero(ir.inspect) requires nonzero(call) requires nonzero(arguments)
    requires nonzero(origin) requires nonzero(compiled) requires nonzero(emit);
