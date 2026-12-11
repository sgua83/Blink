module codec.ir_control_inspection;
import codec.ir_inspection;

IrFields project_stage_for_bound(address data, cfn<IrFields, IrValue> project) on cpu requires nonzero(project);
IrFields project_stage_for_iteration(address data, cfn<IrFields, IrValue> project) on cpu requires nonzero(project);
IrFields project_control_anchor(u32 tag, address data, cfn<IrFields, IrValue> project) on cpu requires nonzero(project);
