module bootstrap.operator_types;

extern "C" u32 source_custom_reduce(address bytes, usize length) on cpu { return impl_source_custom_reduce(bytes, length); }
extern "C" CollectiveBuiltin source_collective(address bytes, usize length) on cpu { return impl_source_collective(bytes, length); }
extern "C" bool collective_accepts(CollectiveOperator operation, bool numeric, bool integer) on cpu { return impl_collective_accepts(operation, numeric, integer); }
extern "C" BuiltinValueCursor builtin_value_start(address bytes,u64 length) on cpu { return impl_builtin_value_start(bytes, length); }
extern "C" BuiltinValueStep builtin_value_step(BuiltinValueCursor cursor,BuiltinValueFacts facts,address bytes,u64 length) on cpu { return impl_builtin_value_step(cursor, facts, bytes, length); }
extern "C" FunctionFromAddressStep function_from_address_step(FunctionFromAddressCursor cursor,FunctionFromAddressFacts facts) on cpu { return impl_function_from_address_step(cursor, facts); }
extern "C" BuiltinCallStep builtin_call_step(BuiltinCallCursor cursor,BuiltinCallFacts facts,address bytes,usize length) on cpu { return impl_builtin_call_step(cursor, facts, bytes, length); }
