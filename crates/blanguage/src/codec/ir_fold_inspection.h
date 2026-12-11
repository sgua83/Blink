module codec.ir_fold_inspection;
import codec.ir_inspection;

IrFields project_fold_anchor(u32 tag, address data, cfn<IrFields, IrValue> project) on cpu
    requires nonzero(project);
