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
GeometryBuiltin impl_source_geometry(address bytes,usize length) on cpu {
    if (source_spelling(bytes,length,"dot")) { return GeometryBuiltin::Dot; }
    if (source_spelling(bytes,length,"length")) { return GeometryBuiltin::Length; }
    if (source_spelling(bytes,length,"normalize")) { return GeometryBuiltin::Normalize; }
    if (source_spelling(bytes,length,"cross")) { return GeometryBuiltin::Cross; }
    return GeometryBuiltin::Unknown;
}
GeometryPlan impl_geometry_plan(GeometryBuiltin builtin,usize count,GeometryQueries queries) on cpu
    requires nonzero(queries.values.numeric) requires nonzero(queries.values.scalar)
    requires nonzero(queries.values.width) requires nonzero(queries.same) requires nonzero(queries.float3) {
    GeometryPlan result=GeometryPlan(GeometryStatus::Valid,0,0u64,1u64);
    usize arity=builtin==GeometryBuiltin::Dot || builtin==GeometryBuiltin::Cross ? 2u64 : 1u64;
    if (count!=arity) { result.status=GeometryStatus::Arity;return result; }
    address context=queries.values.context;
    if (builtin==GeometryBuiltin::Cross) {
        for (side in 0..2) {
            if (queries.float3(context,usize(side))==0) {
                result.status=GeometryStatus::CrossType;result.side=side;return result;
            }
        }
        result.width=3u64;result.result_width=3u64;return result;
    }
    if (builtin==GeometryBuiltin::Dot && queries.same(context)==0) {
        result.status=GeometryStatus::Same;return result;
    }
    if(queries.values.numeric(context,0u64)==0 || queries.values.scalar(context,0u64)!=0){
        result.status=builtin==GeometryBuiltin::Dot ? GeometryStatus::DotType : GeometryStatus::LengthType;
        return result;
    }
    result.width=queries.values.width(context,0u64);
    if (builtin==GeometryBuiltin::Normalize) { result.result_width=result.width; }
    return result;
}
struct GeometryOperand { u32 slot; usize component; u32 projected; u32 take; };
GeometryOperand geometry_slot(u32 slot,u32 take) on cpu { return GeometryOperand(slot,0u64,0,take); }
GeometryOperand geometry_component(u32 slot,usize component,u32 take) on cpu { return GeometryOperand(slot,component,1,take); }
void load_geometry_operand(GeometryOperand operand,u32 destination,GeometryEmitter emitter) on cpu
    requires nonzero(emitter.copy_value) requires nonzero(emitter.move_value)
    requires nonzero(emitter.project_component) requires nonzero(emitter.release_value) {
    if (operand.projected != 0) {
        emitter.project_component(emitter.context,destination,operand.slot,operand.component);
        if (operand.take != 0) { emitter.release_value(emitter.context,operand.slot); }
    } else if (operand.take != 0) {
        emitter.move_value(emitter.context,destination,operand.slot);
    } else {
        emitter.copy_value(emitter.context,destination,operand.slot);
    }
}
void geometry_step(GeometryEmitter emitter,GeometryAction action,GeometryOperand left,GeometryOperand right,
    u32 destination,usize width) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.copy_value) requires nonzero(emitter.move_value)
    requires nonzero(emitter.project_component) requires nonzero(emitter.release_value) {
    load_geometry_operand(left,5,emitter);
    if (action != GeometryAction::Sqrt) { load_geometry_operand(right,6,emitter); }
    emitter.emit(emitter.context,action,destination,width);
}
void impl_expand_geometry(GeometryBuiltin builtin,usize width,GeometryEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output)
    requires nonzero(emitter.copy_value) requires nonzero(emitter.move_value)
    requires nonzero(emitter.project_component) requires nonzero(emitter.release_value) {
    if (builtin==GeometryBuiltin::Cross) {
        for (axis in 0..3) {
            usize i=usize((axis+1)%3);usize j=usize((axis+2)%3);
            geometry_step(emitter,GeometryAction::Multiply,
                geometry_component(0,i,0),geometry_component(1,j,0),2,1u64);
            u32 last=axis==2 ? 1 : 0;
            geometry_step(emitter,GeometryAction::Multiply,
                geometry_component(0,j,last),geometry_component(1,i,last),3,1u64);
            geometry_step(emitter,GeometryAction::Subtract,
                geometry_slot(2,1),geometry_slot(3,1),4,1u64);
            emitter.output(emitter.context,4,1);
        }
        return;
    }
    if (builtin==GeometryBuiltin::Dot) {
        geometry_step(emitter,GeometryAction::Multiply,
            geometry_slot(0,1),geometry_slot(1,1),2,width);
    } else {
        geometry_step(emitter,GeometryAction::Multiply,
            geometry_slot(0,0),geometry_slot(0,builtin==GeometryBuiltin::Length ? 1 : 0),2,width);
    }
    GeometryOperand first=geometry_component(2,0u64,width==1u64 ? 1 : 0);
    load_geometry_operand(first,3,emitter);
    usize index=1u64;
    while (index<width) {
        geometry_step(emitter,GeometryAction::Add,
            geometry_slot(3,1),geometry_component(2,index,index+1u64==width ? 1 : 0),3,1u64);
        index+=1u64;
    }
    if (builtin!=GeometryBuiltin::Dot) {
        geometry_step(emitter,GeometryAction::Sqrt,
            geometry_slot(3,1),geometry_slot(3,1),3,1u64);
        if (builtin==GeometryBuiltin::Normalize) {
            geometry_step(emitter,GeometryAction::Divide,
                geometry_slot(0,1),geometry_slot(3,1),3,width);
        }
    }
    emitter.output(emitter.context,3,0);
}
GeometryOutcome impl_geometry_value(GeometryBuiltin builtin,usize count,GeometryHost host) on cpu
    requires nonzero(host.queries.values.numeric) requires nonzero(host.queries.values.scalar)
    requires nonzero(host.queries.values.width) requires nonzero(host.queries.same) requires nonzero(host.queries.float3)
    requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output)
    requires nonzero(host.emitter.copy_value) requires nonzero(host.emitter.move_value)
    requires nonzero(host.emitter.project_component) requires nonzero(host.emitter.release_value)
    requires nonzero(host.uniform) requires nonzero(host.inputs) requires nonzero(host.cross) {
    GeometryPlan plan=impl_geometry_plan(builtin,count,host.queries);
    if(plan.status!=GeometryStatus::Valid){return GeometryOutcome(plan.status,plan.side);}
    if(builtin==GeometryBuiltin::Cross){
        u32 uniform=1;usize index=0u64;
        while(index<count&&uniform!=0){uniform=host.uniform(host.emitter.context,index);index+=1u64;}
        host.cross(host.emitter.context,plan.result_width,uniform);
    }
    host.inputs(host.emitter.context);
    impl_expand_geometry(builtin,plan.width,host.emitter);
    return GeometryOutcome(GeometryStatus::Valid,0);
}
MatrixBuiltin impl_source_matrix_intrinsic(address bytes,usize length) on cpu {
    if (source_spelling(bytes,length,"transpose")) { return MatrixBuiltin::Transpose; }
    if (source_spelling(bytes,length,"determinant")) { return MatrixBuiltin::Determinant; }
    if (source_spelling(bytes,length,"inverse")) { return MatrixBuiltin::Inverse; }
    return MatrixBuiltin::Unknown;
}
MatrixIntrinsicPlan impl_matrix_intrinsic(MatrixBuiltin builtin,usize count,address context,
    cfn<MatrixIntrinsicInput,address> ensures memory(read) inspect) on cpu requires nonzero(inspect) {
    MatrixIntrinsicPlan result=MatrixIntrinsicPlan(MatrixIntrinsicStatus::Valid,0,0,0,0,0,0);
    if (count!=1u64) { result.status=MatrixIntrinsicStatus::Arity;return result; }
    MatrixIntrinsicInput input=inspect(context);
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
void impl_expand_transpose(u32 rows,u32 columns,address context,
    cfn<void,address,u32> output) on cpu requires nonzero(output) {
    for (column in 0..columns) {
        for (row in 0..rows) { output(context,row*columns+column); }
    }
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
                          MatrixEmitter emitter) on cpu requires nonzero(emitter.emit) {
    let row=first_matrix_axis(rows,width);
    let next_rows=rows & ~(1 << u32(row));
    if (size==1) {
        let source=read_matrix_slot(row*width+first_matrix_axis(columns,width));
        emitter.emit(emitter.context,MatrixStep(u32(MatrixAction::Copy),source,source,destination,0));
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
            expand_matrix_minor(width,size-1,next_rows,next_columns,child,child+1,emitter);
            minor=take_matrix_slot(child);
        }
        let element=read_matrix_slot(row*width+column);
        let product=MatrixStep(u32(MatrixAction::Multiply),element,minor,scratch+produced,0);
        emitter.emit(emitter.context,product);
        produced+=1;
    }
    // Lower every term before the ordered alternating sum, as in the original IR.
    for (term in 1..size) {
        let action=(term & 1)==0 ? MatrixAction::Add : MatrixAction::Subtract;
        let target=term+1==size ? destination : scratch;
        let combine=MatrixStep(u32(action),take_matrix_slot(scratch),take_matrix_slot(scratch+term),target,0);
        emitter.emit(emitter.context,combine);
    }
}
void impl_expand_square_matrix(u32 width,bool inverse,MatrixEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output) requires nonzero(emitter.constant) {
    let inputs=width*width;
    let axes=(1 << u32(width))-1;
    if (!inverse) {
        expand_matrix_minor(width,width,axes,axes,inputs,inputs+1,emitter);
        emitter.output(emitter.context,inputs);
        return;
        }

    let determinant=2*inputs;
    let scratch=determinant+1;
    for (row in 0..width) {
        let rows=axes & ~(1 << u32(row));
        for (column in 0..width) {
            let columns=axes & ~(1 << u32(column));
            let target=inputs+row*width+column;
            expand_matrix_minor(width,width-1,rows,columns,target,scratch,emitter);
            if (((row+column) & 1)!=0) {
                let value=take_matrix_slot(target);
                MatrixConstant constant=emitter.constant(emitter.context,value.slot);
                if(constant.present!=0){emitter.emit(emitter.context,MatrixStep(u32(MatrixAction::Constant),value,value,target,constant.bits^0x80000000));}
                else{emitter.emit(emitter.context,MatrixStep(u32(MatrixAction::Negate),value,value,target,0));}
            }
        }
    }
    for (column in 0..width) {
        let target=column==0 ? determinant : scratch;
        let product=MatrixStep(u32(MatrixAction::Multiply),read_matrix_slot(column),read_matrix_slot(inputs+column),target,0);
        emitter.emit(emitter.context,product);
        if (column!=0) {
            let sum=MatrixStep(u32(MatrixAction::Add),take_matrix_slot(determinant),take_matrix_slot(scratch),determinant,0);
            emitter.emit(emitter.context,sum);
        }
    }
    for (row in 0..width) {
        for (column in 0..width) {
            let numerator=take_matrix_slot(inputs+column*width+row);
            let quotient=MatrixStep(u32(MatrixAction::Divide),numerator,read_matrix_slot(determinant),scratch,0);
            emitter.emit(emitter.context,quotient);
            emitter.output(emitter.context,scratch);
        }
    }
}
void impl_expand_matrix_binary(Plan plan,u32 left_count,u32 input_count,MatrixEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output) {
    let scratch=input_count;
    if (plan.kind==3 || plan.kind==5 || plan.kind==6) {
        for (component in 0..u32(plan.count)) {
            let left=read_matrix_slot(plan.kind==6 ? 0 : component);
            let right=read_matrix_slot(left_count+(plan.kind==5 ? 0 : component));
            emitter.emit(emitter.context,MatrixStep(plan.operation,left,right,scratch,0));
            emitter.output(emitter.context,scratch);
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
            emitter.emit(emitter.context,MatrixStep(u32(MatrixAction::Multiply),left,right,scratch,0));
            for (index in 1..inner) {
                let next_left=read_matrix_slot(left_row+index);
                let next_right=read_matrix_slot(right_column+index*columns);
                let term=scratch+1;
                emitter.emit(emitter.context,MatrixStep(u32(MatrixAction::Multiply),next_left,next_right,term,0));
                emitter.emit(emitter.context,MatrixStep(u32(MatrixAction::Add),take_matrix_slot(scratch),take_matrix_slot(term),scratch,0));
            }
            emitter.output(emitter.context,scratch);
        }
    }
}
u64 matrix_control(MatrixHost host,MatrixControl need,u64 first,u64 second) on cpu requires nonzero(host.action) {
 return host.action(host.emitter.context,MatrixCommand(need,first,second));
}
void matrix_input(MatrixHost host,u64 side,u64 width) on cpu requires nonzero(host.action) {
 matrix_control(host,MatrixControl::Select,side,0u64);
 if(width==1u64){matrix_control(host,MatrixControl::Whole,0u64,0u64);}
 else{
  u64 index=0u64;while(index<width){matrix_control(host,MatrixControl::Part,index,0u64);index+=1u64;}
  matrix_control(host,MatrixControl::Release,0u64,0u64);
 }
}
void impl_matrix_binary_value(Plan plan,MatrixHost host) on cpu
 requires nonzero(host.action) requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output) {
 if(plan.cast_left!=0){matrix_control(host,MatrixControl::Cast,0u64,0u64);}
 if(plan.cast_right!=0){matrix_control(host,MatrixControl::Cast,1u64,0u64);}
 u64 left=matrix_control(host,MatrixControl::Width,0u64,0u64);u64 right=matrix_control(host,MatrixControl::Width,1u64,0u64);
 matrix_control(host,MatrixControl::Reserve,left+right,0u64);
 matrix_input(host,0u64,left);matrix_input(host,1u64,right);
 matrix_control(host,MatrixControl::ResultBegin,0u64,0u64);
 impl_expand_matrix_binary(plan,u32(left),u32(left+right),host.emitter);
}
MatrixIntrinsicStatus impl_matrix_intrinsic_value(MatrixBuiltin builtin,u64 count,MatrixHost host) on cpu
 requires nonzero(host.action) requires nonzero(host.inspect) requires nonzero(host.transpose)
 requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output) requires nonzero(host.emitter.constant) {
 MatrixIntrinsicPlan plan=impl_matrix_intrinsic(builtin,count,host.emitter.context,host.inspect);
 if(plan.status!=MatrixIntrinsicStatus::Valid){return plan.status;}
 matrix_control(host,MatrixControl::Select,0u64,0u64);
 if(plan.transpose!=0){
  matrix_control(host,MatrixControl::TransposeBegin,u64(plan.result_rows),u64(plan.result_columns));
  impl_expand_transpose(plan.rows,plan.columns,host.emitter.context,host.transpose);
  matrix_control(host,MatrixControl::Release,0u64,0u64);
  return MatrixIntrinsicStatus::Valid;
 }
 u64 index=0u64;u64 components=u64(plan.rows)*u64(plan.columns);
 matrix_control(host,MatrixControl::Reserve,components,0u64);
 while(index<components){matrix_control(host,MatrixControl::Part,index,0u64);index+=1u64;}
 matrix_control(host,plan.inverse!=0?MatrixControl::InverseBegin:MatrixControl::Release,0u64,0u64);
 impl_expand_square_matrix(plan.rows,plan.inverse!=0,host.emitter);
 return MatrixIntrinsicStatus::Valid;
}
