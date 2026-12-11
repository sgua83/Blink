module bootstrap.operator_types;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.c_function;
import bootstrap.operator_types_core;
import bootstrap.operator_types_builtins;

extern "C" u32 source_custom_reduce(address bytes, usize length) on cpu;
extern "C" CollectiveBuiltin source_collective(address bytes, usize length) on cpu;
extern "C" bool collective_accepts(CollectiveOperator operation, bool numeric, bool integer) on cpu;
extern "C" BuiltinValueCursor builtin_value_start(address bytes,u64 length) on cpu;
extern "C" BuiltinValueStep builtin_value_step(BuiltinValueCursor cursor,BuiltinValueFacts facts,address bytes,u64 length) on cpu;
extern "C" FunctionFromAddressStep function_from_address_step(FunctionFromAddressCursor cursor,FunctionFromAddressFacts facts) on cpu;
extern "C" BuiltinCallStep builtin_call_step(BuiltinCallCursor cursor,BuiltinCallFacts facts,address bytes,usize length) on cpu;
