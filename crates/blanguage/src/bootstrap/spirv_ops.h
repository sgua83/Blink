module bootstrap.spirv_ops;
import bootstrap.scalar_values;
import bootstrap.spirv_memory;
import bootstrap.spirv_words;
import codec.builtin_type;
import codec.ir_dataflow;

struct BinaryEmission {
    BinaryOperation operation;
    BuiltinScalar scalar;
    u32 result_type;
    u32 result;
    u32 left;
    u32 right;
};

struct CastEmission {
    BuiltinScalar from;
    BuiltinScalar to;
    u32 result_type;
    u32 result;
    u32 value;
};

struct CollectivePair {
    CollectiveOperation operation;
    BuiltinScalar scalar;
    u32 raw_type;
    u32 value_type;
    u32 bool_type;
    u32 left;
    u32 right;
    u32 next;
};

struct ScalarDivision {
    BuiltinScalar scalar;
    u32 numerator;
    u32 denominator;
    u32 quotient;
    u32 remainder;
    u64 immediate;
};

// Operation identities follow the original IR UnaryOp and MathOp.
enum ShaderUnaryOperation:u32 {
    FloatNegate=0; SignedNegate=1; UnsignedNegate=2; LogicalNot=3; BitNot=4; Bitcast=5;
};

enum MathOperation:u32 {
    Abs=0; Floor=1; Sin=2; Cos=3; Pow=4; Exp=5; Log=6; Exp2=7; Log2=8; Sqrt=9; Min=10; Max=11; Ceil=12;
};

struct UnaryEmission {
    ShaderUnaryOperation operation;
    BuiltinScalar scalar;
    u32 result_type;
    u32 result;
    u32 value;
};

struct MathEmission {
    MathOperation operation;
    BuiltinScalar scalar;
    u32 result_type;
    u32 result;
    u32 left;
    u32 right;
    u32 extended_set;
};

struct StructuredHost { address streams; };

struct BlockValues {
    address registers;
    usize count;
    ScalarHost scalars;
    cfn<BuiltinScalar,address,usize> scalar;
    cfn<BinaryOperation,address> binary;
    u32 extended_set;
};

struct BlockSubgroup { u32 lane; u32 size; u32 id; u32 ballot_type; };

struct TextureSampling {
    address bindings;
    address offsets;
    address used;
    cfn<TextureDeclaration,address,usize> declaration;
};

struct BlockHost {
    Host ir;
    BlockValues values;
    PageInputs paging;
    TileStorage tile;
    BlockSubgroup subgroup;
    TextureSampling textures;
    Span rays;
};

struct AppendEmission {
    u32 uint_type;
    u32 bool_type;
    u32 ballot_type;
    u32 device_scope;
    u32 relaxed;
    u32 subgroup_scope;
    u32 active;
    u32 counter;
    u32 push_pointer_type;
    u32 push;
    u32 capacity_word;
    u32 outer;
    u32 accepted;
    u32 next;
};

struct AppendWords {
    u64 words;
    u32 next;
    u32 ticket;
    u32 write_label;
    u32 finish;
};

struct CollectiveWords { u64 body; u64 decorations; u32 next; u32 value; };

ScalarWords scalar_binary(BinaryEmission input, ScalarHost host) on cpu;

CollectiveWords collective_pair(CollectivePair input, address body, address decorations) on cpu;

ScalarWords scalar_cast(CastEmission input, ScalarHost host) on cpu;

// Zero operand ID selects an immediate divisor or an absent output.
ScalarWords scalar_division(ScalarDivision input, ScalarHost host) on cpu;

ScalarWords scalar_unary(UnaryEmission input, ScalarHost host) on cpu;

// A zero right operand denotes unary math. Zero body words report unsupported f64 math.
ScalarWords scalar_math(MathEmission input, ScalarHost host) on cpu;

void block_subgroup(View instruction, BlockValues values, BlockSubgroup group, ScalarHost memory) on cpu
    requires nonzero(values.scalar);

void block_texture_store(View store, View texture, BlockValues values, TextureSampling bindings) on cpu
    requires nonzero(bindings.declaration);

void block_texture_sample(View sample, View texture, BlockValues values, TextureSampling bindings) on cpu
    requires nonzero(bindings.declaration);

void block_atomic(View instruction, View target, View op, BlockHost emit, ScalarHost stream) on cpu
    requires nonzero(emit.values.scalar) requires nonzero(emit.ir.inspect);

AppendWords encode_append_reservation(AppendEmission input, address body) on cpu;

void block_ray_query(View source, Span direction_values, BlockValues values, Span queries, StructuredHost host) on cpu
    requires nonzero(values.scalar);
