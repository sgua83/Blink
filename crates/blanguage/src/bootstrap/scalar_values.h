module bootstrap.scalar_values;

enum UnaryOperation : u32 {
    Negate = 0; LogicalNot = 1; BitNot = 2; FloatNegate = 3;
};

enum BinaryOperation : u32 {
    Add = 0; Subtract = 1; Multiply = 2; Divide = 3;
    And = 4; Or = 5; Xor = 6;
    ShiftLeft = 7; ShiftRight = 8; ShiftRightSigned = 9;
    Equal = 10; NotEqual = 11; Less = 12; Greater = 13; LessEqual = 14; GreaterEqual = 15;
};

extern "C" u64 unary(UnaryOperation operation, u32 width, u64 bits) on cpu;
extern "C" u64 binary(BinaryOperation operation, u32 width, u32 signed, u64 left, u64 right) on cpu;
extern "C" u64 float_binary(BinaryOperation operation, u32 width, u64 left, u64 right) on cpu;
enum ScalarKind : u32 {
    Unsigned = 0; Signed = 1; Float = 2; Boolean = 3;
};

struct ScalarEncoding {
    ScalarKind kind;
    u32 width;
};

extern "C" ScalarEncoding scalar_encoding(u32 scalar) on cpu;

struct FoldedCast {
    u64 bits;
    u32 present;
};

extern "C" FoldedCast divide_integer(u32 width, bool signed, u64 left, u64 right, u32 remainder) on cpu;
extern "C" FoldedCast cast(ScalarEncoding source, ScalarEncoding target, u64 bits) on cpu;

u64 truncate(u64 bits,u32 width) on cpu;
i64 signed_value(u64 bits,u32 width) on cpu;
f64 floating_value(u64 bits,u32 width) on cpu;
u64 cast_to_float(ScalarEncoding source,u32 width,u64 bits) on cpu;
