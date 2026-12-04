module codec.builtin_type;

// Structural kinds carry the name identity. Only intrinsic values carry layout data.
enum BuiltinKind:u32 {
    Missing=0; Numeric=1; Address=2; Handle=3; RayHit=4;
    Array=5; Result=6; Owned=7; Task=8; TaskStartError=9; Void=10; Never=11; CFunction=12;
};
enum BuiltinScalar:u32 { F32=0; U32=1; I32=2; Bool=3; U64=4; I64=5; F64=6; U8=7; I8=8; U16=9; I16=10; };
// Stable operation numbers from the compiler's original MathOp.
enum BuiltinMath:u32 {
    Abs=0; Floor=1; Sin=2; Cos=3; Pow=4; Exp=5; Log=6;
    Exp2=7; Log2=8; Sqrt=9; Min=10; Max=11; Ceil=12;
};
enum TexelFormat:u32 {
    Rgba32Float=0; Rgba8Unorm=1; Rgba8Srgb=2; R8Unorm=3;
    Rg16Unorm=4; Rgb10A2Unorm=5; R11G11B10Float=6; R16Float=7;
};
struct BuiltinType { BuiltinKind kind; BuiltinScalar scalar; u32 rows; u32 columns; };
extern "C" BuiltinType recognize(address name, u64 length) on cpu;

enum BuiltinLayout:u32 { None=0; Scalar=1; Vector=2; Matrix=3; Address=4; Handle=5; RayHit=6; };
extern "C" BuiltinLayout value_layout(BuiltinType builtin) on cpu;
u32 scalar_storage_bits(u32 scalar) on cpu;

u8 name_byte(address name, u64 index) on cpu;

enum CollectiveOperation:u32 { Sum=0; Min=1; Max=2; BitAnd=3; BitOr=4; BitXor=5; };
extern "C" u64 collective_identity(CollectiveOperation operation, u32 width,
    u32 signed, u32 floating) on cpu;
