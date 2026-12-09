module bootstrap.x64_instruction;
import bootstrap.cpu_range;
import bootstrap.frame_layout;
import bootstrap.x64_collective;
import bootstrap.x64_encoding;
import bootstrap.x64_scalar;
import bootstrap.x64_tail;
import bootstrap.x64_texture;
import bootstrap.x64_tile;
import codec.ir_dataflow;

enum ScalarBodyStatus:u32 { Done=0; Unlowered=1; Subgroup=2; RayQuery=3; };

struct ScalarStorageEncoding { u64 length; u64 literal; u64 field; };

struct ScalarStorageHost {
    ScalarValueHost values;
    u32 buffer_bytes;
    u32 stride_field;
};

enum FunctionRangeKind:u32 { HiddenHome=0; Home=1; Input=2; ScratchSave=3;
    ScratchRestore=4; FrameAllocate=5; FrameRelease=6; NonvolatileSave=7; NonvolatileRestore=8;
    ResultAddress=9; IndirectResult=10; FloatResult=11; IntegerResult=12; SuccessStatus=13; FunctionReturn=14; };

struct FunctionHost {
    Host ir;
    cfn<Node,address,u64> ensures memory(read) parameter;
    address range;
    cfn<void,address,u64,address> parameter_origin;
    cfn<void,address,u64,u64,address> publish;
};

struct FunctionCodeInput {
    FrameSaveLayout storage;
    Span code;
    address emitter;
    Node result;
    u32 flags;
    u64 parameters;
    Span inputs;
    Span outputs;
};

struct FunctionCode { u64 stack; u32 oversized; u32 status; };

struct RangeBodyProduct { u32 stack_bytes; u32 status; u32 oversized; };

struct CustomRangeInput {
    Span code;
    Span summary;
    CpuRangeBody body;
    CpuRangePlan plan;
    FrameSaveLayout storage;
};

extern "C" FunctionCode emit_function_code(address context, FunctionCodeInput input, FunctionHost abi, RangeFrameHost storage, ScalarBodyHost scalar) on cpu
    requires nonzero(abi.ir.inspect) requires nonzero(abi.parameter)
    requires nonzero(abi.parameter_origin) requires nonzero(abi.publish)
    requires nonzero(storage.reserve) requires nonzero(storage.publish)
    requires nonzero(scalar.addresses.values.ir.inspect)
 requires nonzero(scalar.reserve) requires nonzero(scalar.commit)
    requires nonzero(scalar.references.external) requires nonzero(scalar.references.defined)
    requires nonzero(scalar.references.print) requires nonzero(scalar.references.direct_call)
    requires nonzero(scalar.references.indirect_call)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.position) requires nonzero(scalar.publish);

// The frame, range body and phase steps write to the same emitter.
RangeBodyProduct emit_map_range(MapRangeInput input, MapRangeHost host, address packet) on cpu
    requires nonzero(host.frame.reserve) requires nonzero(host.frame.publish)
    requires nonzero(host.phase)
    requires nonzero(host.scalar.addresses.values.ir.inspect)

    requires nonzero(host.scalar.reserve) requires nonzero(host.scalar.commit)
    requires nonzero(host.scalar.position) requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.references.external) requires nonzero(host.scalar.references.defined)
    requires nonzero(host.scalar.references.print) requires nonzero(host.scalar.references.direct_call)
    requires nonzero(host.scalar.references.indirect_call)
    requires nonzero(host.scalar.tile.observe);

// B owns the frame and lexical control targets for this emission. The original
// emitter lends its buffers and owns the final image and source observations.
extern "C" RangeBodyProduct emit_custom_range(address emitter, CustomRangeInput input,
    ScalarBodyHost scalar, RangeFrameHost frame) on cpu
    requires nonzero(frame.reserve) requires nonzero(frame.publish)
    requires nonzero(scalar.addresses.values.ir.inspect)
 requires nonzero(scalar.reserve) requires nonzero(scalar.commit)
    requires nonzero(scalar.references.external) requires nonzero(scalar.references.defined)
    requires nonzero(scalar.references.print) requires nonzero(scalar.references.direct_call)
    requires nonzero(scalar.references.indirect_call)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.position) requires nonzero(scalar.publish);

extern "C" void release_literal_uses(read LiteralUses uses) on cpu;

// The original owner lends the current image, tail records and unwind storage.
extern "C" void finish_tail(u64 end,u32 stack_bytes,u64 probe,read LiteralUses literals,Span operations,u8 prolog,
    address context,TailHost host) on cpu requires nonzero(host.reserve) requires nonzero(host.complete)
    requires nonzero(host.references.reserve) requires nonzero(host.references.publish);

extern "C" u64 scalar_math_outgoing(ScalarMathOperation operation) on cpu;

extern "C" u64 texture_sample_ir(Span coordinate, u64 lod, Span result, u64 first_register, SampleHost storage) on cpu
    requires nonzero(storage.register) requires nonzero(storage.emit) requires nonzero(storage.texture)
    requires nonzero(storage.copy_registers) requires nonzero(storage.append) requires nonzero(storage.take);

extern "C" void emit_builtin_range(RangeSource source, RangeEntry entry, usize key, RangeLeafStorage storage)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(storage.reserve) requires nonzero(storage.complete)
    requires nonzero(storage.references.reserve) requires nonzero(storage.references.publish);

extern "C" CustomSource resolve_custom_range(RangeSource source,CpuRangePass pass) on cpu
    requires nonzero(source.ir.inspect);

extern "C" void emit_ranges(RangeSource source, RangeSink sink)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(sink.leaf.reserve) requires nonzero(sink.leaf.complete)
    requires nonzero(sink.leaf.references.reserve) requires nonzero(sink.leaf.references.publish)
    requires nonzero(sink.entry) requires nonzero(sink.initialize) requires nonzero(sink.map)
    requires nonzero(sink.custom) requires nonzero(sink.stage.move_code)
    requires nonzero(sink.stage.move_initializers) requires nonzero(sink.stage.put_continuation);
