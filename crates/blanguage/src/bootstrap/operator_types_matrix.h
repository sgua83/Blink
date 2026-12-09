module bootstrap.operator_types_matrix;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.operator_types_core;

enum GeometryBuiltin:u32 { Unknown=0; Dot=1; Length=2; Normalize=3; Cross=4; };
enum GeometryStatus:u32 { Valid=0; Arity=1; Same=2; DotType=3; LengthType=4; CrossType=5; };
struct GeometryPlan { GeometryStatus status; u32 side; usize width; usize result_width; };
struct GeometryQueries {
    MathQueries values;
    cfn<u32,address> ensures memory(read) same;
    cfn<u32,address,usize> ensures memory(read) float3;
};
GeometryBuiltin impl_source_geometry(address bytes,usize length) on cpu;
GeometryPlan impl_geometry_plan(GeometryBuiltin builtin,usize count,GeometryQueries queries) on cpu
    requires nonzero(queries.values.numeric) requires nonzero(queries.values.scalar)
    requires nonzero(queries.values.width) requires nonzero(queries.same) requires nonzero(queries.float3);
enum GeometryAction:u32 { Add=0; Subtract=1; Multiply=2; Divide=3; Sqrt=4; };
struct GeometryEmitter {
    address context;
    cfn<void,address,u32,u32> copy_value;
    cfn<void,address,u32,u32> move_value;
    cfn<void,address,u32,u32,usize> project_component;
    cfn<void,address,u32> release_value;
    cfn<void,address,GeometryAction,u32,usize> emit;
    cfn<void,address,u32,u32> output;
};
void impl_expand_geometry(GeometryBuiltin builtin,usize width,GeometryEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output)
    requires nonzero(emitter.copy_value) requires nonzero(emitter.move_value)
    requires nonzero(emitter.project_component) requires nonzero(emitter.release_value);
struct GeometryOutcome {GeometryStatus status;u32 side;};
struct GeometryHost {
    GeometryQueries queries;
    GeometryEmitter emitter;
    cfn<u32,address,usize> ensures memory(read) uniform;
    cfn<void,address> inputs;
    cfn<void,address,usize,u32> cross;
};
GeometryOutcome impl_geometry_value(GeometryBuiltin builtin,usize count,GeometryHost host) on cpu
    requires nonzero(host.queries.values.numeric) requires nonzero(host.queries.values.scalar)
    requires nonzero(host.queries.values.width) requires nonzero(host.queries.same) requires nonzero(host.queries.float3)
    requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output)
    requires nonzero(host.emitter.copy_value) requires nonzero(host.emitter.move_value)
    requires nonzero(host.emitter.project_component) requires nonzero(host.emitter.release_value)
    requires nonzero(host.uniform) requires nonzero(host.inputs) requires nonzero(host.cross);
enum MatrixAction:u32 { Copy=0; Add=1; Subtract=2; Multiply=3; Divide=4; Negate=5; Constant=6; };
struct MatrixConstant {u32 present;u32 bits;};
struct MatrixOperand { u32 slot; u32 take; };
struct MatrixStep {
    u32 action;
    MatrixOperand left;
    MatrixOperand right;
    u32 destination;
    u32 bits;
};
struct MatrixEmitter {
    address context;
    cfn<MatrixConstant,address,u32> ensures memory(read) constant;
    cfn<void,address,MatrixStep> emit;
    cfn<void,address,u32> output;
};
void impl_expand_square_matrix(u32 width, bool inverse, MatrixEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output) requires nonzero(emitter.constant);
void impl_expand_matrix_binary(Plan plan,u32 left_count,u32 input_count,MatrixEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output);
enum MatrixBuiltin:u32 { Unknown=0; Transpose=1; Determinant=2; Inverse=3; };
enum MatrixIntrinsicStatus:u32 { Valid=0; Arity=1; Matrix=2; Square=3; };
struct MatrixIntrinsicInput { u32 present; u32 rows; u32 columns; };
struct MatrixIntrinsicPlan {
    MatrixIntrinsicStatus status; u32 rows; u32 columns; u32 result_rows; u32 result_columns;
    u32 transpose; u32 inverse;
};
MatrixBuiltin impl_source_matrix_intrinsic(address bytes,usize length) on cpu;
MatrixIntrinsicPlan impl_matrix_intrinsic(MatrixBuiltin builtin,usize count,address context,
    cfn<MatrixIntrinsicInput,address> ensures memory(read) inspect) on cpu requires nonzero(inspect);
void impl_expand_transpose(u32 rows,u32 columns,address context,
    cfn<void,address,u32> output) on cpu requires nonzero(output);
enum MatrixControl:u32 {Cast=0;Select=1;Whole=2;Part=3;Release=4;InverseBegin=5;TransposeBegin=6;ResultBegin=7;Width=8;Reserve=9;};
struct MatrixCommand {MatrixControl need;u64 first;u64 second;};
struct MatrixHost {
 MatrixEmitter emitter;
 cfn<u64,address,MatrixCommand> action;
 cfn<MatrixIntrinsicInput,address> ensures memory(read) inspect;
 cfn<void,address,u32> transpose;
};
void impl_matrix_binary_value(Plan plan,MatrixHost host) on cpu
 requires nonzero(host.action) requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output);
MatrixIntrinsicStatus impl_matrix_intrinsic_value(MatrixBuiltin builtin,u64 count,MatrixHost host) on cpu
 requires nonzero(host.action) requires nonzero(host.inspect) requires nonzero(host.transpose)
 requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output) requires nonzero(host.emitter.constant);
