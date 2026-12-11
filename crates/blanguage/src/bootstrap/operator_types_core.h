module bootstrap.operator_types_core;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.c_function;
import bootstrap.scalar_fold;

struct Operand {u64 components;u64 rows;u64 columns;u32 scalar;u32 flags;};
struct Plan {
    u32 status;u32 kind;u32 scalar;u32 cast_left;u32 cast_right;u32 comparison;u32 operation;
    u64 rows;u64 inner;u64 columns;u64 count;
};
struct MathShape { u32 status; u32 scalar; usize width; };
struct MathArg { u32 numeric; u32 scalar; usize width; u32 literal; u32 uniform; };
struct ComponentSlice { address data; usize count; usize stride; usize scalar_offset; usize byte_offset; };
struct UsizeSlice { address data; usize count; };
enum AtomicOrder:u32 {Unknown=0;Relaxed=1;Acquire=2;Release=3;AcquireRelease=4;};

extern "C" Plan impl_numeric(Operand a,bool a_literal,Operand b,bool b_literal) on cpu;
extern "C" Plan impl_binary(address bytes,u64 length,Operand a,bool a_literal,Operand b,bool b_literal,u32 same) on cpu;
extern "C" Plan impl_unary(address bytes,u64 length,Operand value) on cpu;
MathShape impl_floating_math(address args,usize count) on cpu;
Plan decision(u32 status) on cpu;
bool floating(u32 scalar) on cpu;
bool signed_integer(u32 scalar) on cpu;
bool has(Operand value,u32 flag) on cpu;
bool is_builtin_vector(Operand value,u32 scalar,u64 count) on cpu;
u32 component_scalar(ComponentSlice slice,usize index) on cpu;
u32 component_offset(ComponentSlice slice,usize index) on cpu;
usize slice_usize(UsizeSlice slice,usize index) on cpu;
u32 operation(address bytes,u64 length) on cpu;
Plan matrix_type(u32 op,Operand a,bool a_literal,Operand b,bool b_literal) on cpu;
u32 binary_instruction(u32 op,u32 scalar) on cpu;
