module codec.ir_origin_inspection;
import codec.ir_inspection;

// Projects native optimization-origin records (roles 55..60 and pure-C variants of 63)
// directly into IrFields; delegates non-C anchor variants to project.
extern "C" IrFields project_origin_record(IrValue value, cfn<IrFields, IrValue> project) on cpu
    requires nonzero(project);
