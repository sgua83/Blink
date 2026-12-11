module bootstrap.operator_types_matrix;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.operator_types_core;

enum GeometryBuiltin:u32 { Unknown=0; Dot=1; Length=2; Normalize=3; Cross=4; };
enum GeometryStatus:u32 { Valid=0; Arity=1; Same=2; DotType=3; LengthType=4; CrossType=5; };
struct GeometryArg { u32 numeric; u32 scalar; usize width; u32 float3; u32 uniform; };
enum GeometryAction:u32 { Add=0; Subtract=1; Multiply=2; Divide=3; Sqrt=4; };
enum GeometryCommand:u32 { Inputs=0; Cross=1; Copy=2; Move=3; Project=4; Release=5; Emit=6; Output=7; };
struct GeometryStep { GeometryCommand command; GeometryAction action; u32 destination; u32 source; usize index; };
struct GeometryOutcome { GeometryStatus status; u32 side; };
extern "C" GeometryBuiltin impl_source_geometry(address bytes,usize length) on cpu;
extern "C" GeometryOutcome impl_geometry_value(GeometryBuiltin builtin,address args,usize count,u32 same,
    address context,cfn<void,address,GeometryStep> step) on cpu requires nonzero(step);

enum MatrixAction:u32 { Copy=0; Add=1; Subtract=2; Multiply=3; Divide=4; Negate=5; Constant=6; };
struct MatrixOperand { u32 slot; u32 take; };
struct MatrixStep {
    u32 action;
    MatrixOperand left;
    MatrixOperand right;
    u32 destination;
    u32 bits;
};
enum MatrixBuiltin:u32 { Unknown=0; Transpose=1; Determinant=2; Inverse=3; };
enum MatrixIntrinsicStatus:u32 { Valid=0; Arity=1; Matrix=2; Square=3; };
struct MatrixIntrinsicInput { u32 present; u32 rows; u32 columns; };
enum MatrixControl:u32 {Cast=0;Select=1;Whole=2;Part=3;Release=4;InverseBegin=5;TransposeBegin=6;ResultBegin=7;Width=8;Reserve=9;Constant=10;Output=11;TransposeOutput=12;};
struct MatrixCommand {MatrixControl need;u64 first;u64 second;};
extern "C" MatrixBuiltin impl_source_matrix_intrinsic(address bytes,usize length) on cpu;
extern "C" void impl_matrix_binary_value(Plan plan,address context,
    cfn<u64,address,MatrixCommand> action,cfn<void,address,MatrixStep> emit) on cpu
    requires nonzero(action) requires nonzero(emit);
extern "C" MatrixIntrinsicStatus impl_matrix_intrinsic_value(MatrixBuiltin builtin,u64 count,MatrixIntrinsicInput input,
    address context,cfn<u64,address,MatrixCommand> action,cfn<void,address,MatrixStep> emit) on cpu
    requires nonzero(action) requires nonzero(emit);
