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
struct Queries {
    address context;
    cfn<bool,address> same;
    cfn<bool,address,u32,u32,u64> builtin;
    cfn<bool,address,u32> numeric;
    cfn<bool,address,u32> views;
};
struct MathShape { u32 status; u32 scalar; usize width; };
struct MathQueries {
    address context;
    cfn<u32,address,usize> ensures memory(read) numeric;
    cfn<u32,address,usize> ensures memory(read) scalar;
    cfn<usize,address,usize> ensures memory(read) width;
};
enum AtomicOrder:u32 {Unknown=0;Relaxed=1;Acquire=2;Release=3;AcquireRelease=4;};

Plan impl_numeric(Operand a,bool a_literal,Operand b,bool b_literal) on cpu;
Plan impl_binary(address bytes,u64 length,Operand a,bool a_literal,Operand b,bool b_literal,Queries queries) on cpu
    requires nonzero(queries.same)
    requires nonzero(queries.builtin)
    requires nonzero(queries.numeric)
    requires nonzero(queries.views);
Plan impl_unary(address bytes,u64 length,Operand value,Queries queries) on cpu
    requires nonzero(queries.builtin)
    requires nonzero(queries.numeric);
MathShape impl_floating_math(usize count,MathQueries queries) on cpu
    requires nonzero(queries.scalar) requires nonzero(queries.width);
Plan decision(u32 status) on cpu;
bool floating(u32 scalar) on cpu;
bool signed_integer(u32 scalar) on cpu;
bool has(Operand value,u32 flag) on cpu;
u32 operation(address bytes,u64 length) on cpu;
Plan matrix_type(u32 op,Operand a,bool a_literal,Operand b,bool b_literal,Queries queries) on cpu
    requires nonzero(queries.builtin)
    requires nonzero(queries.numeric);
u32 binary_instruction(u32 op,u32 scalar) on cpu;
