module bootstrap.operator_types_matrix;

bool source_spelling<const N:u32>(address bytes, usize length, read array<u8,N> expected) on cpu {
    if (length != usize(N)) { return false; }
    for (index in 0..N) {
        if (unsafe_position<u8>(unsafe_address(address_bits(bytes) + u64(index))) != expected[index]) {
            return false;
        }
    }
    return true;
}
struct GeometryPlan { GeometryStatus status; u32 side; usize width; usize result_width; };
GeometryArg geometry_arg(address args,usize index) on cpu {
    return unsafe_position<GeometryArg>(unsafe_address(address_bits(args)+u64(index)*size_of<GeometryArg>()));
}
extern "C" GeometryBuiltin impl_source_geometry(address bytes,usize length) on cpu {
    if (source_spelling(bytes,length,"dot")) { return GeometryBuiltin::Dot; }
    if (source_spelling(bytes,length,"length")) { return GeometryBuiltin::Length; }
    if (source_spelling(bytes,length,"normalize")) { return GeometryBuiltin::Normalize; }
    if (source_spelling(bytes,length,"cross")) { return GeometryBuiltin::Cross; }
    return GeometryBuiltin::Unknown;
}
GeometryPlan geometry_plan_internal(GeometryBuiltin builtin,address args,usize count,u32 same) on cpu {
    GeometryPlan result=GeometryPlan(GeometryStatus::Valid,0,0u64,1u64);
    usize arity=builtin==GeometryBuiltin::Dot || builtin==GeometryBuiltin::Cross ? 2u64 : 1u64;
    if (count!=arity) { result.status=GeometryStatus::Arity;return result; }
    if (builtin==GeometryBuiltin::Cross) {
        for (side in 0..2) {
            if (geometry_arg(args,usize(side)).float3==0) {
                result.status=GeometryStatus::CrossType;result.side=side;return result;
            }
        }
        result.width=3u64;result.result_width=3u64;return result;
    }
    if (builtin==GeometryBuiltin::Dot && same==0) {
        result.status=GeometryStatus::Same;return result;
    }
    GeometryArg first=geometry_arg(args,0u64);
    if(first.numeric==0 || first.scalar!=0){
        result.status=builtin==GeometryBuiltin::Dot ? GeometryStatus::DotType : GeometryStatus::LengthType;
        return result;
    }
    result.width=first.width;
    if (builtin==GeometryBuiltin::Normalize) { result.result_width=result.width; }
    return result;
}
struct GeometryOperand { u32 slot; usize component; u32 projected; u32 take; };
GeometryOperand geometry_slot(u32 slot,u32 take) on cpu { return GeometryOperand(slot,0u64,0,take); }
GeometryOperand geometry_component(u32 slot,usize component,u32 take) on cpu { return GeometryOperand(slot,component,1,take); }
void load_geometry_operand(GeometryOperand operand,u32 destination,address context,
    cfn<void,address,GeometryStep> step) on cpu requires nonzero(step) {
    if (operand.projected != 0) {
        step(context,GeometryStep(GeometryCommand::Project,GeometryAction::Add,destination,operand.slot,operand.component));
        if (operand.take != 0) { step(context,GeometryStep(GeometryCommand::Release,GeometryAction::Add,0,operand.slot,0u64)); }
    } else if (operand.take != 0) {
        step(context,GeometryStep(GeometryCommand::Move,GeometryAction::Add,destination,operand.slot,0u64));
    } else {
        step(context,GeometryStep(GeometryCommand::Copy,GeometryAction::Add,destination,operand.slot,0u64));
    }
}
void geometry_step_emit(address context,cfn<void,address,GeometryStep> step,GeometryAction action,
    GeometryOperand left,GeometryOperand right,u32 destination,usize width) on cpu requires nonzero(step) {
    load_geometry_operand(left,5,context,step);
    if (action != GeometryAction::Sqrt) { load_geometry_operand(right,6,context,step); }
    step(context,GeometryStep(GeometryCommand::Emit,action,destination,0,width));
}
void expand_geometry_internal(GeometryBuiltin builtin,usize width,address context,
    cfn<void,address,GeometryStep> step) on cpu requires nonzero(step) {
    if (builtin==GeometryBuiltin::Cross) {
        for (axis in 0..3) {
            usize i=usize((axis+1)%3);usize j=usize((axis+2)%3);
            geometry_step_emit(context,step,GeometryAction::Multiply,
                geometry_component(0,i,0),geometry_component(1,j,0),2,1u64);
            u32 last=axis==2 ? 1 : 0;
            geometry_step_emit(context,step,GeometryAction::Multiply,
                geometry_component(0,j,last),geometry_component(1,i,last),3,1u64);
            geometry_step_emit(context,step,GeometryAction::Subtract,
                geometry_slot(2,1),geometry_slot(3,1),4,1u64);
            step(context,GeometryStep(GeometryCommand::Output,GeometryAction::Add,1,4,0u64));
        }
        return;
    }
    if (builtin==GeometryBuiltin::Dot) {
        geometry_step_emit(context,step,GeometryAction::Multiply,
            geometry_slot(0,1),geometry_slot(1,1),2,width);
    } else {
        geometry_step_emit(context,step,GeometryAction::Multiply,
            geometry_slot(0,0),geometry_slot(0,builtin==GeometryBuiltin::Length ? 1 : 0),2,width);
    }
    GeometryOperand first=geometry_component(2,0u64,width==1u64 ? 1 : 0);
    load_geometry_operand(first,3,context,step);
    usize index=1u64;
    while (index<width) {
        geometry_step_emit(context,step,GeometryAction::Add,
            geometry_slot(3,1),geometry_component(2,index,index+1u64==width ? 1 : 0),3,1u64);
        index+=1u64;
    }
    if (builtin!=GeometryBuiltin::Dot) {
        geometry_step_emit(context,step,GeometryAction::Sqrt,
            geometry_slot(3,1),geometry_slot(3,1),3,1u64);
        if (builtin==GeometryBuiltin::Normalize) {
            geometry_step_emit(context,step,GeometryAction::Divide,
                geometry_slot(0,1),geometry_slot(3,1),3,width);
        }
    }
    step(context,GeometryStep(GeometryCommand::Output,GeometryAction::Add,0,3,0u64));
}
extern "C" GeometryOutcome impl_geometry_value(GeometryBuiltin builtin,address args,usize count,u32 same,
    address context,cfn<void,address,GeometryStep> step) on cpu requires nonzero(step) {
    GeometryPlan plan=geometry_plan_internal(builtin,args,count,same);
    if(plan.status!=GeometryStatus::Valid){return GeometryOutcome(plan.status,plan.side);}
    if(builtin==GeometryBuiltin::Cross){
        u32 uniform=1;usize index=0u64;
        while(index<count&&uniform!=0){uniform=geometry_arg(args,index).uniform;index+=1u64;}
        step(context,GeometryStep(GeometryCommand::Cross,GeometryAction::Add,uniform,0,plan.result_width));
    }
    step(context,GeometryStep(GeometryCommand::Inputs,GeometryAction::Add,0,0,0u64));
    expand_geometry_internal(builtin,plan.width,context,step);
    return GeometryOutcome(GeometryStatus::Valid,0);
}
extern "C" MatrixBuiltin impl_source_matrix_intrinsic(address bytes,usize length) on cpu {
    if (source_spelling(bytes,length,"transpose")) { return MatrixBuiltin::Transpose; }
    if (source_spelling(bytes,length,"determinant")) { return MatrixBuiltin::Determinant; }
    if (source_spelling(bytes,length,"inverse")) { return MatrixBuiltin::Inverse; }
    return MatrixBuiltin::Unknown;
}
struct MatrixIntrinsicPlan {
    MatrixIntrinsicStatus status; u32 rows; u32 columns; u32 result_rows; u32 result_columns;
    u32 transpose; u32 inverse;
};
MatrixIntrinsicPlan matrix_intrinsic_plan(MatrixBuiltin builtin,usize count,MatrixIntrinsicInput input) on cpu {
    MatrixIntrinsicPlan result=MatrixIntrinsicPlan(MatrixIntrinsicStatus::Valid,0,0,0,0,0,0);
    if (count!=1u64) { result.status=MatrixIntrinsicStatus::Arity;return result; }
    if (input.present==0) { result.status=MatrixIntrinsicStatus::Matrix;return result; }
    result.rows=input.rows;result.columns=input.columns;
    if (builtin==MatrixBuiltin::Transpose) {
        result.result_rows=input.columns;result.result_columns=input.rows;
        result.transpose=1;
        return result;
    }
    if (input.rows!=input.columns) { result.status=MatrixIntrinsicStatus::Square;return result; }
    result.inverse=builtin!=MatrixBuiltin::Determinant ? 1 : 0;
    if (result.inverse!=0) {
        result.result_rows=input.rows;result.result_columns=input.columns;
    }
    return result;
}
MatrixOperand read_matrix_slot(u32 slot) on cpu { return MatrixOperand(slot,0); }
MatrixOperand take_matrix_slot(u32 slot) on cpu { return MatrixOperand(slot,1); }
u32 first_matrix_axis(u32 axes,u32 width) on cpu {
    for (axis in 0..width) {
        if ((axes & (1 << u32(axis))) != 0) { return axis; }
    }
    return 0;
}
void expand_matrix_minor(u32 width,u32 size,u32 rows,u32 columns,u32 destination,u32 scratch,
    address context,cfn<void,address,MatrixStep> emit) on cpu requires nonzero(emit) {
    let row=first_matrix_axis(rows,width);
    let next_rows=rows & ~(1 << u32(row));
    if (size==1) {
        let source=read_matrix_slot(row*width+first_matrix_axis(columns,width));
        emit(context,MatrixStep(u32(MatrixAction::Copy),source,source,destination,0));
        return;
    }
    let next_row=size==2 ? first_matrix_axis(next_rows,width) : 0;
    u32 produced=0;
    for (column in 0..width) {
        let bit=1 << u32(column);
        if ((columns & bit)==0) { continue; }
        let next_columns=columns & ~bit;
        MatrixOperand minor;
        if (size==2) {
            minor=read_matrix_slot(next_row*width+first_matrix_axis(next_columns,width));
        } else {
            let child=scratch+size;
            expand_matrix_minor(width,size-1,next_rows,next_columns,child,child+1,context,emit);
            minor=take_matrix_slot(child);
        }
        let element=read_matrix_slot(row*width+column);
        let product=MatrixStep(u32(MatrixAction::Multiply),element,minor,scratch+produced,0);
        emit(context,product);
        produced+=1;
    }
    // Lower every term before the ordered alternating sum, as in the original IR.
    for (term in 1..size) {
        let action=(term & 1)==0 ? MatrixAction::Add : MatrixAction::Subtract;
        let target=term+1==size ? destination : scratch;
        let combine=MatrixStep(u32(action),take_matrix_slot(scratch),take_matrix_slot(scratch+term),target,0);
        emit(context,combine);
    }
}
void expand_square_matrix_internal(u32 width,bool inverse,address context,
    cfn<u64,address,MatrixCommand> action,cfn<void,address,MatrixStep> emit) on cpu
    requires nonzero(action) requires nonzero(emit) {
    let inputs=width*width;
    let axes=(1 << u32(width))-1;
    if (!inverse) {
        expand_matrix_minor(width,width,axes,axes,inputs,inputs+1,context,emit);
        action(context,MatrixCommand(MatrixControl::Output,u64(inputs),0u64));
        return;
    }

    let determinant=2*inputs;
    let scratch=determinant+1;
    for (row in 0..width) {
        let rows=axes & ~(1 << u32(row));
        for (column in 0..width) {
            let columns=axes & ~(1 << u32(column));
            let target=inputs+row*width+column;
            expand_matrix_minor(width,width-1,rows,columns,target,scratch,context,emit);
            if (((row+column) & 1)!=0) {
                let value=take_matrix_slot(target);
                u64 constant=action(context,MatrixCommand(MatrixControl::Constant,u64(value.slot),0u64));
                if((constant>>32u64)!=0u64){emit(context,MatrixStep(u32(MatrixAction::Constant),value,value,target,u32(constant)^0x80000000));}
                else{emit(context,MatrixStep(u32(MatrixAction::Negate),value,value,target,0));}
            }
        }
    }
    for (column in 0..width) {
        let target=column==0 ? determinant : scratch;
        let product=MatrixStep(u32(MatrixAction::Multiply),read_matrix_slot(column),read_matrix_slot(inputs+column),target,0);
        emit(context,product);
        if (column!=0) {
            let sum=MatrixStep(u32(MatrixAction::Add),take_matrix_slot(determinant),take_matrix_slot(scratch),determinant,0);
            emit(context,sum);
        }
    }
    for (row in 0..width) {
        for (column in 0..width) {
            let numerator=take_matrix_slot(inputs+column*width+row);
            let quotient=MatrixStep(u32(MatrixAction::Divide),numerator,read_matrix_slot(determinant),scratch,0);
            emit(context,quotient);
            action(context,MatrixCommand(MatrixControl::Output,u64(scratch),0u64));
        }
    }
}
void expand_matrix_binary_internal(Plan plan,u32 left_count,u32 input_count,address context,
    cfn<u64,address,MatrixCommand> action,cfn<void,address,MatrixStep> emit) on cpu
    requires nonzero(action) requires nonzero(emit) {
    let scratch=input_count;
    if (plan.kind==3 || plan.kind==5 || plan.kind==6) {
        for (component in 0..u32(plan.count)) {
            let left=read_matrix_slot(plan.kind==6 ? 0 : component);
            let right=read_matrix_slot(left_count+(plan.kind==5 ? 0 : component));
            emit(context,MatrixStep(plan.operation,left,right,scratch,0));
            action(context,MatrixCommand(MatrixControl::Output,u64(scratch),0u64));
        }
        return;
    }
    let rows=plan.kind==8 ? 1 : u32(plan.rows);
    let columns=plan.kind==7 ? 1 : u32(plan.columns);
    let inner=plan.kind==4 ? u32(plan.inner) : (plan.kind==7 ? u32(plan.columns) : u32(plan.rows));
    for (row in 0..rows) {
        for (column in 0..columns) {
            let left_row=row*inner;
            let right_column=left_count+column;
            let left=read_matrix_slot(left_row);
            let right=read_matrix_slot(right_column);
            emit(context,MatrixStep(u32(MatrixAction::Multiply),left,right,scratch,0));
            for (index in 1..inner) {
                let next_left=read_matrix_slot(left_row+index);
                let next_right=read_matrix_slot(right_column+index*columns);
                let term=scratch+1;
                emit(context,MatrixStep(u32(MatrixAction::Multiply),next_left,next_right,term,0));
                emit(context,MatrixStep(u32(MatrixAction::Add),take_matrix_slot(scratch),take_matrix_slot(term),scratch,0));
            }
            action(context,MatrixCommand(MatrixControl::Output,u64(scratch),0u64));
        }
    }
}
void matrix_input(address context,cfn<u64,address,MatrixCommand> action,u64 side,u64 width) on cpu requires nonzero(action) {
    action(context,MatrixCommand(MatrixControl::Select,side,0u64));
    if(width==1u64){action(context,MatrixCommand(MatrixControl::Whole,0u64,0u64));}
    else{
        u64 index=0u64;while(index<width){action(context,MatrixCommand(MatrixControl::Part,index,0u64));index+=1u64;}
        action(context,MatrixCommand(MatrixControl::Release,0u64,0u64));
    }
}
extern "C" void impl_matrix_binary_value(Plan plan,address context,
    cfn<u64,address,MatrixCommand> action,cfn<void,address,MatrixStep> emit) on cpu
    requires nonzero(action) requires nonzero(emit) {
    if(plan.cast_left!=0){action(context,MatrixCommand(MatrixControl::Cast,0u64,0u64));}
    if(plan.cast_right!=0){action(context,MatrixCommand(MatrixControl::Cast,1u64,0u64));}
    u64 left=action(context,MatrixCommand(MatrixControl::Width,0u64,0u64));
    u64 right=action(context,MatrixCommand(MatrixControl::Width,1u64,0u64));
    action(context,MatrixCommand(MatrixControl::Reserve,left+right,0u64));
    matrix_input(context,action,0u64,left);matrix_input(context,action,1u64,right);
    action(context,MatrixCommand(MatrixControl::ResultBegin,0u64,0u64));
    expand_matrix_binary_internal(plan,u32(left),u32(left+right),context,action,emit);
}
extern "C" MatrixIntrinsicStatus impl_matrix_intrinsic_value(MatrixBuiltin builtin,u64 count,MatrixIntrinsicInput input,
    address context,cfn<u64,address,MatrixCommand> action,cfn<void,address,MatrixStep> emit) on cpu
    requires nonzero(action) requires nonzero(emit) {
    MatrixIntrinsicPlan plan=matrix_intrinsic_plan(builtin,usize(count),input);
    if(plan.status!=MatrixIntrinsicStatus::Valid){return plan.status;}
    action(context,MatrixCommand(MatrixControl::Select,0u64,0u64));
    if(plan.transpose!=0){
        action(context,MatrixCommand(MatrixControl::TransposeBegin,u64(plan.result_rows),u64(plan.result_columns)));
        for (column in 0..plan.columns) {
            for (row in 0..plan.rows) {
                action(context,MatrixCommand(MatrixControl::TransposeOutput,u64(row*plan.columns+column),0u64));
            }
        }
        action(context,MatrixCommand(MatrixControl::Release,0u64,0u64));
        return MatrixIntrinsicStatus::Valid;
    }
    u64 index=0u64;u64 components=u64(plan.rows)*u64(plan.columns);
    action(context,MatrixCommand(MatrixControl::Reserve,components,0u64));
    while(index<components){action(context,MatrixCommand(MatrixControl::Part,index,0u64));index+=1u64;}
    action(context,MatrixCommand(plan.inverse!=0?MatrixControl::InverseBegin:MatrixControl::Release,0u64,0u64));
    expand_square_matrix_internal(plan.rows,plan.inverse!=0,context,action,emit);
    return MatrixIntrinsicStatus::Valid;
}
