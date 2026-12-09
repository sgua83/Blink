module bootstrap.x64_texture;
import bootstrap.x64_encoding;
import codec.ir_dataflow;

enum TextureColor:u32 { Rgba8=1; Srgb=2; R8=3; Rg16=4; Rgb10A2=5; Rg11B10=6; R16=7; };

enum SampleBlock:u32 {
    Output=0; FloatArm=1; FormatTest=2; ByteArm=3; PackedArm=4;
    FormatArm=5; PreviousArm=6; FormatChoice=7; SrgbArm=8; Empty=9;
};

struct SampleOpcode { u32 tag; u32 operation; };

struct SampleRegisters { array<u64,4> values; };

struct SampleHost {
    address context;
    Span blocks;
    address scratch;
    usize block_bytes;
    usize texture_bytes;
    usize register_bytes;
    cfn<void,address,u8> register;
    cfn<void,address,address,address> emit;
    cfn<void,address,address> texture;
    cfn<void,address,address,usize> copy_registers;
    cfn<void,address,address> append;
    cfn<void,address,address> take;
};

u64 lower_texture_sample_ir(Span coordinate, u64 lod, Span result, u64 first_register, SampleHost storage) on cpu
    requires nonzero(storage.register) requires nonzero(storage.emit) requires nonzero(storage.texture)
    requires nonzero(storage.copy_registers) requires nonzero(storage.append) requires nonzero(storage.take);

// Borrows the assigned locations and 248 writable bytes from the scalar body.
u64 emit_texture_access(View access, ScalarBodyHost host, address output) on cpu
    requires nonzero(host.addresses.values.ir.inspect);
