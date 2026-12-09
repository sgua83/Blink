module bootstrap.x64_scalar;
import bootstrap.scalar_values;
import bootstrap.x64_encoding;
import codec.ir_dataflow;

struct DivisionPlan {
    u32 magic;
    u8 shift;
    u8 mode;
};

// These identities follow the original IR UnaryOp, including its bit-copy operation.
enum ValueUnaryOperation:u32 {
    FloatNegate=0; SignedNegate=1; UnsignedNegate=2; LogicalNot=3; BitNot=4; Bitcast=5;
};

// These discriminants are the IR MathOp identities.
enum ScalarMathOperation:u32 {
    Abs=0; Floor=1; Sin=2; Cos=3; Pow=4; Exp=5; Log=6;
    Exp2=7; Log2=8; Sqrt=9; Min=10; Max=11; Ceil=12;
};

struct ScalarLiteral {
    u64 bits;
    u64 field;
    u32 wide;
};

struct ScalarMathReference {
    u64 field;
    u32 length;
    array<u8,6> name;
};

struct ScalarValueEncoding {
    u64 length;
    ScalarLiteral first;
    ScalarLiteral second;
    ScalarMathReference math;
};

const u8 DIVISION_SHIFT = u8(0);

const u8 DIVISION_MULTIPLY_ADD = u8(2);

struct DivisionOutputs { MoveLocation first; MoveLocation second; u32 kind; };


enum AtomicStorage:u32 { Shared=0; Private=1; Split=2; };

struct AtomicSequence {
    MoveLocation low; MoveLocation high; MoveLocation first; MoveLocation second;
    ScalarEncoding scalar;
    AtomicOperation operation; AtomicStorage storage;
};

struct AppendBranch {
    u64 length;
    u64 full;
};

DivisionPlan division_plan(u32 divisor, bool signed) on cpu requires nonzero(divisor);

u64 pack_integer_component(u64 at, ScalarEncoding scalar, u32 offset, bool merge) on cpu;

u64 unpack_integer_component(u64 at, ScalarEncoding scalar, u32 offset) on cpu;

u8 binary_target(MoveLocation dst, MoveLocation left, MoveLocation right, u8 kind) on cpu;

extern "C" bool bit_copy(ScalarEncoding from, ScalarEncoding into) on cpu;

u64 scalar_math_outgoing_bytes(ScalarMathOperation operation) on cpu;

u64 divide_value_at(u64 at, bool signed) on cpu;

MoveLocation division_remainder(DivisionOutputs result) on cpu;

u64 atomic_split_at(u64 at, AtomicSequence input) on cpu;

u64 atomic_contiguous_at(u64 at, AtomicSequence input) on cpu;

AppendBranch reserve_append(u32 counter_slot, u32 counter_word,
    u32 capacity_slot, u32 target_slot, address output) on cpu;

AppendBranch append_result(address output) on cpu;

BinaryOperation value_binary_operation(u32 operation) on cpu;

u32 division_literal32(View divisor, ScalarEncoding scalar) on cpu;

ScalarValueEncoding emit_scalar_value(View value,
    ScalarValueHost host, address output) on cpu
    requires nonzero(host.ir.inspect);
