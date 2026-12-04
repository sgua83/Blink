module bootstrap.ir_return_alias;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;

struct ReturnAliasFunction { address unit; Node body; };
struct ReturnAliasCall { ReturnAliasFunction function; address bindings; usize parameters; };
struct ReturnAliasHost {
 Host ir; address module;
 cfn<ReturnAliasCall,address,address,address> ensures memory(read) call;
 cfn<Span,address,usize> ensures memory(read) arguments;
 cfn<Word,address> ensures memory(read) origin;
 cfn<u32,address,usize,usize> ensures memory(read) compiled;
};
extern "C" void returned_input_aliases(ReturnAliasFunction function, ReturnAliasHost host,
 address result, cfn<void,address,usize,usize> emit) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.call) requires nonzero(host.arguments)
 requires nonzero(host.origin) requires nonzero(host.compiled) requires nonzero(emit);
