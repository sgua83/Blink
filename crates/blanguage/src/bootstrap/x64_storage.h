module bootstrap.x64_storage;
import bootstrap.x64_encoding;
import bootstrap.x64_scalar;
import bootstrap.x64_tile;
import codec.ir_dataflow;

enum AbiMemoryMode:u32 {
    StackLoad=0;
    StackStore=1;
    IndirectParameter=2;
    IndirectResult=3;
    FallibleResult=4;
    PackIntegerResult=5;
    UnpackIntegerResult=6;
    RangeSummary=7;
};

struct AbiOperands { ColorPositions positions; address registers; u32 scalar_offset; u32 field_offset; };

struct AbiValue { Span components; Span values; u64 first_slot; u64 payload_words; };

struct AbiValueComponent { MoveLocation location; u32 scalar; u32 field_scalar; u32 offset; };

struct ScalarStorageEncoding { u64 length; u64 literal; u64 field; };

struct ScalarStorageHost {
    ScalarValueHost values;
    u32 buffer_bytes;
    u32 stride_field;
};

AbiOperands abi_operands(ScalarBodyHost host) on cpu;

AbiValueComponent abi_component(AbiValue source, AbiOperands operands, u64 index, bool summary) on cpu;

u64 abi_call_value_at(u64 cursor, u32 home, AbiValue value, AbiMemoryMode mode, AbiOperands operands) on cpu;

u64 abi_value(u32 slot, u64 count, AbiMemoryMode mode, AbiValue source, AbiOperands operands, address output) on cpu;

u64 abi_integer_result(u64 count, bool pack, AbiValue source, AbiOperands operands, address output) on cpu;

ScalarStorageEncoding emit_scalar_storage(View value, ScalarStorageHost host, address output) on cpu;

u64 emit_reference_address(Node reference, IndexedAddressHost host, address output) on cpu
    requires nonzero(host.values.ir.inspect);

u64 emit_indexed_storage(View inst, IndexedAddressHost host, address output) on cpu
    requires nonzero(host.values.ir.inspect);

u64 emit_view_load(View load, ScalarValueHost host, address output) on cpu
    requires nonzero(host.ir.inspect);

u64 emit_atomic(View value, IndexedAddressHost host, address output) on cpu
    requires nonzero(host.values.ir.inspect);

u64 emit_append(View value, ScalarValueHost host, u32 buffer_bytes, u32 stride_field, address output) on cpu;
