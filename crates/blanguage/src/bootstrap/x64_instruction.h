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

enum FunctionRangeKind:u32 { HiddenHome=0; Home=1; Input=2; ScratchSave=3;
    ScratchRestore=4; FrameAllocate=5; FrameRelease=6; NonvolatileSave=7; NonvolatileRestore=8;
    ResultAddress=9; IndirectResult=10; FloatResult=11; IntegerResult=12; SuccessStatus=13; FunctionReturn=14; };

struct FunctionCodeInput {
    FrameSaveLayout storage;
    Span code;
    address emitter;
    Node result;
    u32 flags;
    Span parameters;
    Span inputs;
    Span outputs;
};

struct FunctionCode { u32 oversized; u32 status; };

struct RangeBodyProduct { u32 status; u32 oversized; };

struct CustomRangeInput {
    Span code;
    Span summary;
    CpuRangeBody body;
    CpuRangePlan plan;
    FrameSaveLayout storage;
};

extern "C" FunctionCode emit_function_code(address context, FunctionCodeInput input,
    cfn<void,address,address,u32> publish, ScalarBodyHost scalar) on cpu
    requires nonzero(publish)
    requires nonzero(scalar.addresses.values.ir.inspect)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.publish);

// The frame, range body and phase steps write to the same emitter.
RangeBodyProduct emit_map_range(MapRangeInput input, MapRangeHost host, address packet) on cpu
    requires nonzero(host.phase)
    requires nonzero(host.scalar.addresses.values.ir.inspect)
    requires nonzero(host.scalar.publish)
    requires nonzero(host.scalar.tile.observe);

// B owns the frame, literals, unwind records and tail completion for this emission.
extern "C" RangeBodyProduct emit_custom_range(address emitter, CustomRangeInput input,
    ScalarBodyHost scalar) on cpu
    requires nonzero(scalar.addresses.values.ir.inspect)
    requires nonzero(scalar.tile.observe)
    requires nonzero(scalar.publish);

extern "C" u64 scalar_math_outgoing(ScalarMathOperation operation) on cpu;

extern "C" u64 texture_sample_ir(Span coordinate, u64 lod, Span result, u64 first_register, SampleHost storage) on cpu
    requires nonzero(storage.register) requires nonzero(storage.emit) requires nonzero(storage.texture)
    requires nonzero(storage.copy_registers) requires nonzero(storage.append) requires nonzero(storage.take);

extern "C" void emit_builtin_range(RangeSource source, RangeEntry entry, usize key, address code)
    on cpu requires nonzero(source.ir.inspect);

extern "C" CustomSource resolve_custom_range(RangeSource source,CpuRangePass pass) on cpu
    requires nonzero(source.ir.inspect);

extern "C" void emit_ranges(RangeSource source, RangeSink sink)
    on cpu requires nonzero(source.ir.inspect)
    requires nonzero(sink.entry) requires nonzero(sink.initialize) requires nonzero(sink.map)
    requires nonzero(sink.custom) requires nonzero(sink.stage.move_code)
    requires nonzero(sink.stage.move_initializers) requires nonzero(sink.stage.put_continuation);
