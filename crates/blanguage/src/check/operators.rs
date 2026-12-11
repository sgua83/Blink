//! 运算规则由B统一决定；这里借原Ty、形成原结果与诊断。
use super::*;
use crate::names::Bytes;
use std::ffi::c_void;

pub(super) use crate::codec::types::SourceMath as MathSignature;
#[repr(C)]
struct MathShape { status:u32, scalar:u32, width:usize }
#[repr(C)]
struct MathArg { numeric:u32, scalar:u32, width:usize, literal:u32, uniform:u32 }
impl MathArg {
    fn of(value:&Value)->Self {
        Self { numeric:u32::from(value.ty.is_numeric()), scalar:value.ty.components.first().map_or(u32::MAX,|c|c.0 as u32),
            width:value.regs.len(), literal:u32::from(value.literal), uniform:u32::from(value.uniform) }
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ComponentSlice { data:*const u8, count:usize, stride:usize, scalar_offset:usize, byte_offset:usize }
impl ComponentSlice {
    fn empty()->Self { Self { data:std::ptr::null(), count:0, stride:0, scalar_offset:0, byte_offset:0 } }
    fn of(components:&[(Scalar,u32)])->Self {
        Self { data:components.as_ptr().cast(), count:components.len(),
            stride:std::mem::size_of::<(Scalar,u32)>(),
            scalar_offset:std::mem::offset_of!((Scalar,u32),0),
            byte_offset:std::mem::offset_of!((Scalar,u32),1) }
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct UsizeSlice { data:*const usize, count:usize }
impl UsizeSlice {
    fn of(values:&[usize])->Self { Self { data:values.as_ptr(), count:values.len() } }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Operand { components: u64, rows: u64, columns: u64, scalar: u32, flags: u32 }
#[repr(u32)]
#[derive(Clone, Copy)]
pub(super) enum Kind { Numeric, Identity, Handle, Elements, Product, MatrixScalar, ScalarMatrix, MatrixVector, VectorMatrix }
#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct Plan {
    status: u32, pub(super) kind: Kind, scalar: u32,
    pub(super) cast_left: u32, pub(super) cast_right: u32, comparison: u32, operation: u32,
    rows: u64, inner: u64, columns: u64, count: u64,
}
pub(super) const SCALARS: [Scalar;11] = [
    Scalar::F32,Scalar::U32,Scalar::I32,Scalar::Bool,Scalar::U64,Scalar::I64,
    Scalar::F64,Scalar::U8,Scalar::I8,Scalar::U16,Scalar::I16,
];
impl Operand {
    fn of(ty:&Ty)->Self {
        let matrix=ty.matrix_shape();
        let builtin_vector=ty.fields.is_empty() && ty.array.is_none() && ty.variants.is_empty()
            && ty.components.first().is_some_and(|&(scalar,_)|*ty==Ty::vector(scalar,ty.components.len()));
        Self {
            components:ty.components.len() as u64, rows:matrix.map_or(0,|shape|shape.0 as u64),
            columns:matrix.map_or(0,|shape|shape.1 as u64),
            scalar:ty.components.first().map_or(u32::MAX,|value|value.0 as u32),
            flags:u32::from(ty.is_c_function()) | (u32::from(ty.is_address())<<1)
                | (u32::from(ty.is_handle())<<2) | (u32::from(ty.has_variants())<<3)
                | (u32::from(ty.enumeration)<<4) | (u32::from(ty.array.is_some())<<5)
                | (u32::from(!ty.fields.is_empty())<<6) | (u32::from(matrix.is_some())<<7)
                | (u32::from(ty.is_numeric())<<8) | (u32::from(ty.contains_views())<<9)
                | (u32::from(builtin_vector)<<10),
        }
    }
}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types_core::impl_numeric"]
    fn source_numeric(a:Operand,a_literal:u32,b:Operand,b_literal:u32)->Plan;
    #[link_name="bootstrap.operator_types_core::impl_binary"]
    fn source_binary(op:*const u8,length:u64,a:Operand,a_literal:u32,b:Operand,b_literal:u32,same:u32)->Plan;
    #[link_name="bootstrap.operator_types_core::impl_unary"]
    fn source_unary(op:*const u8,length:u64,value:Operand)->Plan;
    #[link_name="bootstrap.operator_diagnostics::format_operator_diagnostic"]
    fn format_operator_diagnostic(domain:u32,status:u32,first:Bytes,second:Bytes,third:Bytes,value:u64,
        context:*mut c_void,emit:unsafe extern "C" fn(*mut c_void,u32,Bytes));
}
fn operator_error(source:&Source,span:Span,domain:u32,status:u32,first:&str,second:&str,third:&str,value:u64)->Diagnostic {
    let mut out=(0u32,String::new());
    unsafe { format_operator_diagnostic(domain,status,Bytes::new(first),Bytes::new(second),Bytes::new(third),value,std::ptr::from_mut(&mut out).cast(),record_body_diagnostic); }
    let code=match out.0 {
        124=>"B124",141=>"B141",146=>"B146",147=>"B147",148=>"B148",149=>"B149",
        150=>"B150",151=>"B151",153=>"B153",154=>"B154",157=>"B157",158=>"B158",
        177=>"B177",178=>"B178",179=>"B179",185=>"B185",195=>"B195",196=>"B196",
        197=>"B197",200=>"B200",214=>"B214",215=>"B215",216=>"B216",217=>"B217",
        224=>"B224",237=>"B237",238=>"B238",268=>"B268",269=>"B269",_=>unreachable!(),
    };
    Diagnostic { source:source.clone(), span, code, message:out.1 }
}
fn finish<T>(plan:Plan,source:&Source,span:Span,first:&str,second:&str,third:&str,apply:impl FnOnce(Plan)->T)->Result<T> {
    if plan.status==0 { Ok(apply(plan)) } else { Err(operator_error(source,span,0,plan.status,first,second,third,0)) }
}
pub(super) fn same(a:&Ty,b:&Ty,source:&Source,span:Span)->Result<()> {
    if a==b {Ok(())} else {Err(operator_error(source,span,0,124,&a.name,&b.name,"",0))}
}
pub(super) struct Numeric {pub scalar:Scalar,pub cast_left:bool,pub cast_right:bool}
fn numeric_result(plan:Plan)->Numeric {
    Numeric {scalar:SCALARS[plan.scalar as usize],cast_left:plan.cast_left!=0,cast_right:plan.cast_right!=0}
}
pub(super) fn numeric(a:&Ty,a_literal:bool,b:&Ty,b_literal:bool,source:&Source,span:Span)->Result<Numeric> {
    let plan=unsafe {source_numeric(Operand::of(a),u32::from(a_literal),Operand::of(b),u32::from(b_literal))};
    finish(plan,source,span,&a.name,&b.name,"",numeric_result)
}
pub(super) enum Binary {
    Identity,Handle,Matrix(Plan),Numeric {operands:Numeric,comparison:bool,operation:Option<BinaryOp>},
}
fn binary_plan(op:&str,a:&Ty,a_literal:bool,b:&Ty,b_literal:bool,source:&Source,span:Span)->Result<Plan> {
    let plan=unsafe {source_binary(op.as_ptr(),op.len() as u64,Operand::of(a),u32::from(a_literal),Operand::of(b),u32::from(b_literal),u32::from(a==b))};
    finish(plan,source,span,&a.name,&b.name,op,|plan|plan)
}
fn binary_result_type(plan:Plan,a:&Ty,b:&Ty)->Ty {
    let count=plan.count as usize;let rows=plan.rows as usize;let columns=plan.columns as usize;
    match plan.kind {
        Kind::Identity|Kind::Handle=>Ty::scalar(Scalar::Bool),
        Kind::Elements|Kind::MatrixScalar=>a.clone(),Kind::ScalarMatrix=>b.clone(),
        Kind::Product=>Ty::matrix(rows,columns),Kind::MatrixVector=>Ty::vector(Scalar::F32,rows),
        Kind::VectorMatrix=>Ty::vector(Scalar::F32,columns),
        Kind::Numeric=>Ty::vector(if plan.comparison!=0 {Scalar::Bool} else {SCALARS[plan.scalar as usize]},count),
    }
}
fn binary_instruction(code:u32)->Option<BinaryOp> {
    use BinaryOp::*;use Comparison as C;
    [None,Some(FAdd),Some(FSub),Some(FMul),Some(FDiv),Some(IAdd),Some(ISub),Some(IMul),
        Some(Compare(C::Equal)),Some(Compare(C::NotEqual)),Some(Compare(C::Less)),Some(Compare(C::Greater)),
        Some(Compare(C::LessEqual)),Some(Compare(C::GreaterEqual)),Some(And),Some(Or),Some(Xor),
        Some(ShiftLeft),Some(ShiftRightLogical),Some(ShiftRightArithmetic)][code as usize]
}
pub(super) fn binary(op:&str,a:&Ty,a_literal:bool,b:&Ty,b_literal:bool,source:&Source,span:Span)->Result<(Ty,Binary)> {
    let plan=binary_plan(op,a,a_literal,b,b_literal,source,span)?;
    let kind=match plan.kind {
        Kind::Identity=>Binary::Identity,Kind::Handle=>Binary::Handle,
        Kind::Numeric=>Binary::Numeric {operands:numeric_result(plan),comparison:plan.comparison!=0,operation:binary_instruction(plan.operation)},
        _=>Binary::Matrix(plan),
    };
    Ok((binary_result_type(plan,a,b),kind))
}
struct UnaryRule { instruction:Option<UnaryOp>,code:u32 }
fn unary_rule(op:&str,ty:&Ty,source:&Source,span:Span)->Result<UnaryRule> {
    let plan=unsafe {source_unary(op.as_ptr(),op.len() as u64,Operand::of(ty))};
    finish(plan,source,span,"bool",&ty.name,op,|plan|UnaryRule {
        instruction:[None,Some(UnaryOp::FloatNegate),Some(UnaryOp::SignedNegate),Some(UnaryOp::UnsignedNegate),
            Some(UnaryOp::LogicalNot),Some(UnaryOp::BitNot)][plan.operation as usize],code:plan.operation,
    })
}
pub(super) fn unary(op:&str,ty:&Ty,source:&Source,span:Span)->Result<Option<UnaryOp>> {
    unary_rule(op,ty,source,span).map(|rule|rule.instruction)
}

#[repr(u32)]
#[derive(Clone,Copy,PartialEq,Eq)]
pub(super) enum GeometryBuiltin { Unknown,Dot,Length,Normalize,Cross }
#[repr(C)]
struct GeometryOutcome { status:u32, side:u32 }
#[repr(C)]
struct GeometryArg { numeric:u32, scalar:u32, width:usize, float3:u32, uniform:u32 }
#[repr(u32)]
enum GeometryAction { Add,Subtract,Multiply,Divide,Sqrt }
#[repr(u32)]
enum GeometryCommand { Inputs,Cross,Copy,Move,Project,Release,Emit,Output }
#[repr(C)]
struct GeometryStep { command:GeometryCommand, action:GeometryAction, destination:u32, source:u32, index:usize }
unsafe extern "C" {
    #[link_name="bootstrap.operator_types_matrix::impl_source_geometry"]
    fn source_geometry(bytes:*const u8,length:usize)->GeometryBuiltin;
    #[link_name="bootstrap.operator_types_matrix::impl_geometry_value"]
    fn source_geometry_value(builtin:GeometryBuiltin,args:*const GeometryArg,count:usize,same:u32,
        context:*mut c_void,step:unsafe extern "C" fn(*mut c_void,GeometryStep))->GeometryOutcome;
}
impl GeometryBuiltin {
    pub(super) fn recognize(name:&str)->Self { unsafe { source_geometry(name.as_ptr(),name.len()) } }
}
// B selects the live input, product and accumulator slots. Slots 5 and 6
// carry the current instruction's operands only until it consumes them.
struct GeometryValues<'a,'w> {
    builder:&'a mut Builder<'w>,args:Vec<Value>,slots:[Option<Value>;7],output:Option<Value>,
}
unsafe extern "C" fn geometry_step(context:*mut c_void,step:GeometryStep) {
    let values=unsafe { &mut *context.cast::<GeometryValues<'_,'_>>() };
    match step.command {
        GeometryCommand::Inputs=>{
            let mut inputs=std::mem::take(&mut values.args).into_iter();
            values.slots[0]=inputs.next();values.slots[1]=inputs.next();
        },
        GeometryCommand::Cross=>values.output=Some(Value {proof:bounds::Proof::default(),literal:false,
            ty:Ty::vector(Scalar::F32,step.index),regs:Vec::with_capacity(step.index),uniform:step.destination!=0,constant:None}),
        GeometryCommand::Copy=>values.slots[step.destination as usize]=values.slots[step.source as usize].clone(),
        GeometryCommand::Move=>values.slots[step.destination as usize]=values.slots[step.source as usize].take(),
        GeometryCommand::Project=>{
            let input=values.slots[step.source as usize].as_ref().unwrap();
            let projected=values.builder.component_value(input,&Ty::scalar(Scalar::F32),&[step.index]);
            values.slots[step.destination as usize]=Some(projected);
        },
        GeometryCommand::Release=>values.slots[step.source as usize]=None,
        GeometryCommand::Emit=>{
            let left=values.slots[5].take().unwrap();
            let (token,operation)=match step.action {
                GeometryAction::Add=>("+",BinaryOp::FAdd),
                GeometryAction::Subtract=>("-",BinaryOp::FSub),
                GeometryAction::Multiply=>("*",BinaryOp::FMul),
                GeometryAction::Divide=>("/",BinaryOp::FDiv),
                GeometryAction::Sqrt=>{
                    values.slots[step.destination as usize]=Some(values.builder.lower_math(MathOp::Sqrt,vec![left],Scalar::F32,1));
                    return;
                }
            };
            let right=values.slots[6].take().unwrap();
            values.slots[step.destination as usize]=Some(values.builder.lower_numeric_binary(
                token,Ty::vector(Scalar::F32,step.index),&left,&right,Scalar::F32,false,Some(operation),false,None,None,
            ));
        },
        GeometryCommand::Output=>{
            let value=values.slots[step.source as usize].take().unwrap();
            if step.destination!=0 { values.output.as_mut().unwrap().regs.push(value.regs[0]); }
            else { values.output=Some(value); }
        },
    }
}
impl Builder<'_> {
    pub(super) fn geometry_value(&mut self,builtin:GeometryBuiltin,values:Vec<Value>,span:Span)->Result<Value> {
        let float3=Ty::vector(Scalar::F32,3);
        let args:Vec<GeometryArg>=values.iter().map(|v|GeometryArg {
            numeric:u32::from(v.ty.is_numeric()), scalar:v.ty.components.first().map_or(u32::MAX,|c|c.0 as u32),
            width:v.regs.len(), float3:u32::from(v.ty==float3), uniform:u32::from(v.uniform),
        }).collect();
        let same=u32::from(values.len()>=2 && values[0].ty==values[1].ty);
        let mut context=GeometryValues {builder:self,args:values,slots:std::array::from_fn(|_|None),output:None};
        let outcome=unsafe { source_geometry_value(builtin,args.as_ptr(),args.len(),same,std::ptr::from_mut(&mut context).cast(),geometry_step) };
        if outcome.status!=0 {
            let first=context.args.first().map_or("",|v|v.ty.name.as_str());
            let second=context.args.get(1).map_or("",|v|v.ty.name.as_str());
            return Err(operator_error(context.builder.scope.source(),span,1,outcome.status,first,second,"",((builtin as u64)<<32)|u64::from(outcome.side)));
        }
        Ok(context.output.unwrap())
    }
}


#[repr(C)]
struct ConstructArg { operand:Operand, width:usize, same:u32, scalar_identity:u32, uniform:u32 }
#[repr(u32)]
enum ConstructControl { Zero,Identity,Enumeration,Begin,Argument,Component,Splat }
#[repr(C)]
struct ConstructStep { size:usize, control:ConstructControl, value:u32, mode:u32 }
unsafe extern "C" {
    #[link_name="bootstrap.operator_types_values::impl_construct_value"]
    fn source_construct_value(target:Operand,args:*const ConstructArg,count:usize,
        context:*mut c_void,step:unsafe extern "C" fn(*mut c_void,ConstructStep)->usize)->u32;
}
struct ConstructValues<'a,'w> {
    builder:&'a mut Builder<'w>,target:Option<Ty>,input:std::vec::IntoIter<Value>,
    current:Option<Value>,zero:Option<Value>,output:Option<Value>,
}
unsafe extern "C" fn construct_step(context:*mut c_void,step:ConstructStep)->usize {
    let values=unsafe { &mut *context.cast::<ConstructValues<'_,'_>>() };
    match step.control {
        ConstructControl::Zero=>values.output=Some(values.builder.constant_value(values.target.take().unwrap(),vec![0;step.size],None)),
        ConstructControl::Identity=>{
            let mut value=values.input.next().unwrap();value.literal=false;values.output=Some(value);
        },
        ConstructControl::Enumeration=>values.output=Some(values.builder.cast(values.input.next().unwrap(),SCALARS[step.value as usize])),
        ConstructControl::Begin=>values.output=Some(Value {proof:bounds::Proof::default(),literal:false,
            ty:values.target.take().unwrap(),regs:Vec::with_capacity(step.size),uniform:step.value!=0,
            constant:Some(Vec::with_capacity(step.size))}),
        ConstructControl::Argument=>{
            let input=values.input.next().unwrap();
            let value=values.builder.cast(input,SCALARS[step.value as usize]);
            let width=value.regs.len();
            match step.mode {
                0=>Builder::append_value(values.output.as_mut().unwrap(),value,false),
                1=>Builder::append_value(values.output.as_mut().unwrap(),value,true),
                2=>values.current=Some(value),
                _=>{ values.current=Some(value);values.zero=Some(values.builder.constant(Scalar::F32,0)); },
            }
            return width;
        },
        ConstructControl::Component=>{
            let value=match step.mode {
                0=>{
                    let value=Builder::matrix_component(values.current.as_ref().unwrap(),step.size);
                    if step.value!=0 { values.current=None; }
                    value
                },
                1=>if step.value!=0 {values.current.take().unwrap()}else{values.current.as_ref().unwrap().clone()},
                _=>if step.value!=0 {values.zero.take().unwrap()}else{values.zero.as_ref().unwrap().clone()},
            };
            Builder::append_value(values.output.as_mut().unwrap(),value,false);
        },
        ConstructControl::Splat=>{
            let output=values.output.as_mut().unwrap();
            output.proof.splat(step.size);output.regs.resize(step.size,output.regs[0]);
            if let Some(bits)=&mut output.constant { bits.resize(step.size,bits[0]); }
        },
    }
    0
}
impl Builder<'_> {
    pub(super) fn construct_value(&mut self,ty:Ty,values:Vec<Value>,span:Span)->Result<Value> {
        let target=Operand::of(&ty);
        let args:Vec<ConstructArg>=values.iter().map(|v|ConstructArg {
            operand:Operand::of(&v.ty), width:v.regs.len(), same:u32::from(ty==v.ty),
            scalar_identity:u32::from(v.ty.components.first().is_some_and(|&(s,_)|ty==Ty::scalar(s))),
            uniform:u32::from(v.uniform),
        }).collect();
        let mut context=ConstructValues {builder:self,target:Some(ty),input:values.into_iter(),current:None,zero:None,output:None};
        let status=unsafe { source_construct_value(target,args.as_ptr(),args.len(),std::ptr::from_mut(&mut context).cast(),construct_step) };
        if status!=0 { return Err(operator_error(context.builder.scope.source(),span,2,status,"","","",0)); }
        Ok(context.output.unwrap())
    }
}


#[repr(C)]
#[derive(Clone,Copy)]
pub(super) struct BitcastSignature { present:u32,source:u32,target:u32,maximum:usize }
#[repr(C)]
struct BitcastPlan { status:u32,source:u32,target:u32,width:usize }
unsafe extern "C" {
    #[link_name="bootstrap.operator_types_values::impl_source_bitcast"]
    fn source_bitcast(bytes:*const u8,length:usize)->BitcastSignature;
    #[link_name="bootstrap.operator_types_values::impl_bitcast_plan"]
    fn source_bitcast_plan(signature:BitcastSignature,count:usize,input:Operand,width:usize)->BitcastPlan;
}
impl BitcastSignature {
    pub(super) fn recognize(name:&str)->Self { unsafe { source_bitcast(name.as_ptr(),name.len()) } }
    pub(super) fn is_present(self)->bool { self.present!=0 }
}
#[repr(u32)]
enum ConversionMode { Numeric,Bitcast }
#[repr(u32)]
enum ConversionAction { DiscardConstants,CastProof,BitcastProof,ConstantValue,CastOrigin,BitcastOrigin,Reuse,Cast,Bitcast,ConstantBitcast,BeginConstants,PushConstant }
#[repr(u32)]
enum ConversionOutcome { Registers,Constant }
#[repr(C)]
struct ConversionInput {
    mode:ConversionMode,target:u32,components:ComponentSlice,register_scalars:*const u8,registers:usize,
    constants:*const Bits,constant_count:usize,constant_present:u32,
}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types_values::impl_convert_value"]
    fn source_convert_value(input:ConversionInput,context:*mut c_void,
        action:unsafe extern "C" fn(*mut c_void,ConversionAction,usize,Bits)->usize)->ConversionOutcome;
}
struct ConversionValues<'a,'w> {
    builder:&'a mut Builder<'w>,input:Value,target:Scalar,ty:Option<Ty>,proof:Option<bounds::Proof>,
    constant:Option<Vec<Bits>>,registers:Vec<Reg>,first:usize,output:Option<Value>,
}
impl ConversionValues<'_,'_> {
    fn constant_value(&mut self,bits:Vec<Bits>)->usize {
        self.first=self.builder.code.len();
        self.output=Some(self.builder.constant_value(self.ty.take().unwrap(),bits,None));
        self.builder.code.len()-self.first
    }
}
unsafe extern "C" fn conversion_action(context:*mut c_void,action:ConversionAction,index:usize,bits:Bits)->usize {
    let values=unsafe { &mut *context.cast::<ConversionValues<'_,'_>>() };
    match action {
        ConversionAction::DiscardConstants=>values.constant=None,
        ConversionAction::CastProof=>values.proof=Some(bounds::Proof::cast(&values.input,values.target)),
        ConversionAction::BitcastProof=>values.proof=Some(bounds::Proof::bitcast(&values.input,values.target)),
        ConversionAction::ConstantValue=>{
            let bits=values.constant.take().unwrap();
            let count=values.constant_value(bits);
            values.output.as_mut().unwrap().proof=values.proof.take().unwrap();
            return count;
        },
        ConversionAction::ConstantBitcast=>{
            let bits=values.input.constant.take().unwrap();
            return values.constant_value(bits);
        },
        ConversionAction::BeginConstants=>values.constant=Some(Vec::with_capacity(values.input.constant.as_ref().unwrap().len())),
        ConversionAction::PushConstant=>values.constant.as_mut().unwrap().push(bits),
        ConversionAction::CastOrigin|ConversionAction::BitcastOrigin=>{
            let inst=&mut values.builder.code[values.first+index];
            let result_bits=values.output.as_ref().unwrap().constant.as_ref().unwrap()[index];
            let source=values.input.ty.components[index].0;
            let (reason,trigger)=match action {
                ConversionAction::CastOrigin=>(GenerationReason::CastConstantFold,GenerationAnchor::CastConstantFold {
                    origin:OperationOrigin { source_site:inst.source_site.clone(), generated_origin:None },
                    source_scalar:source,target_scalar:values.target,
                    input_bits:values.input.constant.as_ref().unwrap()[index],result_bits,
                    component_index:index,component_count:values.input.regs.len(),
                }),
                _=>(GenerationReason::BitcastConstantFold,GenerationAnchor::BitcastConstantFold {
                    origin:OperationOrigin { source_site:inst.source_site.clone(), generated_origin:None },
                    source_scalar:source,target_scalar:values.target,
                    bits:result_bits,component_index:index,component_count:values.input.regs.len(),
                }),
            };
            inst.generated_origin=Some(Arc::new(GeneratedOrigin { reason,trigger:Some(trigger) }));
        },
        ConversionAction::Reuse=>values.registers.push(values.input.regs[index]),
        ConversionAction::Cast=>{
            let src=values.input.regs[index];let dst=values.builder.reg(values.target);
            values.builder.emit(InstKind::Cast { dst,src });values.registers.push(dst);
        },
        ConversionAction::Bitcast=>{
            let a=values.input.regs[index];let dst=values.builder.reg(values.target);
            values.builder.emit(InstKind::Unary { dst,op:UnaryOp::Bitcast,a });values.registers.push(dst);
        },
    }
    0
}
impl Builder<'_> {
    fn convert_value(&mut self,mode:ConversionMode,input:Value,target:Scalar)->Value {
        let constants=input.constant.as_deref();
        let register_scalars:Vec<u8>=input.regs.iter().map(|&r|self.registers[r] as u8).collect();
        let fact=ConversionInput {
            mode,target:target as u32,components:ComponentSlice::of(&input.ty.components),
            register_scalars:register_scalars.as_ptr(),registers:input.regs.len(),
            constants:constants.map_or(std::ptr::null(),|bits|bits.as_ptr()),
            constant_count:constants.map_or(0,|bits|bits.len()),constant_present:u32::from(constants.is_some()),
        };
        let ty=Some(Ty::vector(target,input.regs.len()));
        let mut context=ConversionValues { builder:self,input,target,ty,proof:None,constant:None,registers:Vec::new(),first:0,output:None };
        let outcome=unsafe { source_convert_value(fact,std::ptr::from_mut(&mut context).cast(),conversion_action) };
        match outcome {
            ConversionOutcome::Constant=>context.output.unwrap(),
            ConversionOutcome::Registers=>Value {
                proof:context.proof.unwrap(),literal:false,ty:context.ty.unwrap(),regs:context.registers,
                uniform:context.input.uniform,constant:context.constant,
            },
        }
    }
    pub(super) fn cast_value(&mut self,value:Value,target:Scalar)->Value { self.convert_value(ConversionMode::Numeric,value,target) }
    pub(super) fn bitcast_value(&mut self,name:&str,signature:BitcastSignature,values:Vec<Value>,span:Span)->Result<Value> {
        let (input,width)=values.first().map_or((Operand {components:0,rows:0,columns:0,scalar:u32::MAX,flags:0},0),|v|(Operand::of(&v.ty),v.regs.len()));
        let plan=unsafe { source_bitcast_plan(signature,values.len(),input,width) };
        if plan.status!=0 { return Err(operator_error(self.scope.source(),span,3,plan.status,name,"","",0)); }
        Ok(self.convert_value(ConversionMode::Bitcast,values.into_iter().next().unwrap(),SCALARS[plan.target as usize]))
    }
}


#[repr(u32)]
#[derive(Clone,Copy,PartialEq,Eq)]
pub(super) enum MathPath { Floating,Minimum,Maximum }
#[repr(C)]
struct MathPreparation { status:u32,path:MathPath,pair:u32 }
#[repr(u32)]
enum MathAction { IntegerProof,IntegerConstant,KnownOrigin,CompareMinimum,CompareMaximum,Select,FloatBegin,FloatInput,FloatEnd,FloatingProof,InputPreserve,ResultPreserve }
#[repr(C)]
struct MathStep { action:MathAction,component:usize,left:usize,right:usize,float_preserve:u32 }
#[repr(C)]
struct MathOutcome { constant:u32,literal:u32,uniform:u32 }
unsafe extern "C" {
    #[link_name="bootstrap.operator_types_values::impl_prepare_math"]
    fn prepare_math(arity:usize,extremum:u32,args:*const MathArg,count:usize)->MathPreparation;
    #[link_name="bootstrap.operator_types_values::impl_math_shape"]
    fn source_math_shape(path:MathPath,args:*const MathArg,count:usize)->MathShape;
    #[link_name="bootstrap.operator_types_values::impl_expand_math"]
    fn expand_math(path:MathPath,operation:u32,args:*const MathArg,count:usize,width:usize,
        context:*mut c_void,action:unsafe extern "C" fn(*mut c_void,MathStep)->usize)->MathOutcome;
}
struct MathValues<'a,'w> {
    builder:&'a mut Builder<'w>,name:&'a str,args:Vec<Value>,operation:Option<MathOp>,scalar:Scalar,width:usize,
    ty:Option<Ty>,proof:Option<bounds::Proof>,known:Option<Vec<(Bits,IntegerKnownValueBasis)>>,
    comparison:Option<Value>,registers:Vec<Reg>,current:OriginList<Reg>,pending:Option<Reg>,first:usize,output:Option<Value>,
}
unsafe extern "C" fn math_action(context:*mut c_void,step:MathStep)->usize {
    let values=unsafe { &mut *context.cast::<MathValues<'_,'_>>() };
    match step.action {
        MathAction::IntegerProof=>{
            let proof=bounds::arithmetic(values.builder,values.name,&values.args[0],&values.args[1]);
            values.known=proof.known_integer_value(values.ty.as_ref().unwrap());values.proof=Some(proof);
            return usize::from(values.known.is_some());
        },
        MathAction::IntegerConstant=>{
            values.first=values.builder.code.len();
            let bits=values.known.as_ref().unwrap().iter().map(|(bits,_)|*bits).collect();
            let mut value=values.builder.constant_value(values.ty.take().unwrap(),bits,None);
            value.proof=values.proof.take().unwrap();values.output=Some(value);
            return values.builder.code.len()-values.first;
        },
        MathAction::KnownOrigin=>{
            let (result_bits,basis)=values.known.as_ref().unwrap()[step.component];
            let a=&values.args[0];let b=&values.args[1];let ai=step.left;let bi=step.right;
            let inst=&mut values.builder.code[values.first+step.component];
            inst.generated_origin=Some(Arc::new(GeneratedOrigin {
                reason:GenerationReason::MinmaxKnownValue,
                trigger:Some(GenerationAnchor::MinmaxKnownValue {
                    origin:OperationOrigin { source_site:inst.source_site.clone(), generated_origin:None },
                    operation:OriginList::from_str(values.name),
                    left_ranges:OriginList::from_pairs(&a.component_range_intervals(ai)),
                    right_ranges:OriginList::from_pairs(&b.component_range_intervals(bi)),
                    scalar:values.scalar,
                    left_constant_present:a.constant.is_some(),right_constant_present:b.constant.is_some(),
                    same_value:a.same_component(ai,b,bi),basis,result_bits,
                    left_component_index:ai,left_component_count:a.regs.len(),right_component_index:bi,right_component_count:b.regs.len(),
                    component_index:step.component,component_count:values.width,
                }),
            }));
        },
        MathAction::CompareMinimum|MathAction::CompareMaximum=>{
            let (name,comparison)=match step.action {MathAction::CompareMinimum=>("<",Comparison::Less),_=>(">",Comparison::Greater)};
            values.comparison=Some(values.builder.lower_numeric_binary(name,Ty::vector(Scalar::Bool,values.width),
                &values.args[0],&values.args[1],values.scalar,true,Some(BinaryOp::Compare(comparison)),false,None,None));
        },
        MathAction::Select=>{
            let dst=values.builder.reg(values.scalar);
            values.builder.emit(InstKind::Select { dst,condition:values.comparison.as_ref().unwrap().regs[step.component],
                a:values.args[0].regs[step.left],b:values.args[1].regs[step.right] });values.registers.push(dst);
        },
        MathAction::FloatBegin=>{
            values.pending=Some(values.builder.reg(values.scalar));values.current=OriginList::default();
        },
        MathAction::FloatInput=>values.current.push(values.args[step.left].regs[step.right]),
        MathAction::FloatEnd=>{
            let dst = values.pending.take().unwrap();
            let op = values.operation.unwrap();
            let instruction = values.builder.code.len();
            values.builder.emit(InstKind::Math { dst, op, args: std::mem::take(&mut values.current) });
            values.builder.code[instruction].float_preserve = step.float_preserve!=0;
            values.registers.push(dst);
        },
        MathAction::FloatingProof=>values.proof=Some(bounds::math(values.operation.unwrap(),&values.args)),
        MathAction::InputPreserve=>return usize::from(values.args[0].requires_float_preserve(step.component)),
        MathAction::ResultPreserve=>return usize::from(values.proof.as_ref().unwrap()
            .result_requires_float_preserve(values.scalar,step.component)),
    }
    0
}
impl Builder<'_> {
    pub(super) fn math_value(&mut self,name:&str,signature:MathSignature,mut args:Vec<Value>,span:Span)->Result<Value> {
        let initial:Vec<MathArg>=args.iter().map(MathArg::of).collect();
        let preparation=unsafe { prepare_math(signature.arity as usize,signature.extremum,initial.as_ptr(),initial.len()) };
        if preparation.status!=0 { return Err(operator_error(self.scope.source(),span,4,preparation.status,name,"","",u64::from(signature.arity))); }
        if preparation.pair!=0 {
            let b=args.pop().unwrap();let a=args.pop().unwrap();
            let (a,b)=self.numeric_operands(a,b,span)?;args.push(a);args.push(b);
        }
        let prepared:Vec<MathArg>=args.iter().map(MathArg::of).collect();
        let shape=unsafe { source_math_shape(preparation.path,prepared.as_ptr(),prepared.len()) };
        if shape.status!=0 { return Err(operator_error(self.scope.source(),span,4,2,name,"","",0)); }
        let operation=if preparation.path==MathPath::Floating {
            Some(signature.operation().ok_or_else(||operator_error(self.scope.source(),span,4,3,name,"","",0))?)
        } else {None};
        Ok(self.expand_math_value(name,preparation.path,operation,args,SCALARS[shape.scalar as usize],shape.width))
    }
    pub(super) fn floating_math_value(&mut self,operation:MathOp,args:Vec<Value>,scalar:Scalar,width:usize)->Value {
        self.expand_math_value("",MathPath::Floating,Some(operation),args,scalar,width)
    }
    fn expand_math_value(&mut self,name:&str,path:MathPath,operation:Option<MathOp>,args:Vec<Value>,scalar:Scalar,width:usize)->Value {
        let facts:Vec<MathArg>=args.iter().map(MathArg::of).collect();
        let mut values=MathValues { builder:self,name,args,operation,scalar,width,ty:Some(Ty::vector(scalar,width)),proof:None,known:None,
            comparison:None,registers:Vec::new(),current:OriginList::default(),pending:None,first:0,output:None };
        let outcome=unsafe { expand_math(path,operation.map_or(u32::MAX,|op|op as u32),facts.as_ptr(),facts.len(),width,std::ptr::from_mut(&mut values).cast(),math_action) };
        if outcome.constant!=0 {
            let mut value=values.output.unwrap();value.literal=outcome.literal!=0;value.uniform=outcome.uniform!=0;value
        } else { Value {proof:values.proof.unwrap(),literal:outcome.literal!=0,ty:values.ty.unwrap(),regs:values.registers,
            uniform:outcome.uniform!=0,constant:None} }
    }
}


#[repr(u32)]
enum ValueUnaryAction { BeginConstants,Proof,ConstantValue,Origin,Emit,PushConstant }
#[repr(u32)]
enum ValueUnaryOutcome { Registers,Constant }
#[repr(C)]
struct ValueUnaryInput { operation:u32,scalar:u32,registers:usize,constants:*const Bits,constant_count:usize,constant_present:u32 }
unsafe extern "C" {
    #[link_name="bootstrap.operator_types_values::impl_expand_unary_value"]
    fn expand_unary_value(input:ValueUnaryInput,context:*mut c_void,
        action:unsafe extern "C" fn(*mut c_void,ValueUnaryAction,usize,Bits)->usize)->ValueUnaryOutcome;
}
struct UnaryValues<'a,'w> {
    builder:&'a mut Builder<'w>,input:Option<Value>,operation:UnaryOp,scalar:Scalar,
    constant:Option<Vec<Bits>>,source_bits:Option<Vec<Bits>>,proof:Option<bounds::Proof>,
    registers:Vec<Reg>,first:usize,output:Option<Value>,
}
unsafe extern "C" fn unary_action(context:*mut c_void,action:ValueUnaryAction,index:usize,bits:Bits)->usize {
    let values=unsafe { &mut *context.cast::<UnaryValues<'_,'_>>() };
    match action {
        ValueUnaryAction::BeginConstants=>values.constant=Some(Vec::with_capacity(values.input.as_ref().unwrap().constant.as_ref().unwrap().len())),
        ValueUnaryAction::PushConstant=>values.constant.as_mut().unwrap().push(bits),
        ValueUnaryAction::Proof=>values.proof=Some(bounds::unary(values.operation,values.input.as_ref().unwrap())),
        ValueUnaryAction::ConstantValue=>{
            let input=values.input.take().unwrap();
            values.source_bits=input.constant;values.first=values.builder.code.len();
            let mut value=values.builder.constant_value(input.ty,values.constant.take().unwrap(),None);
            value.literal=input.literal;value.proof=values.proof.take().unwrap();values.output=Some(value);
            return values.builder.code.len()-values.first;
        },
        ValueUnaryAction::Origin=>{
            let value=values.output.as_ref().unwrap();
            let inst=&mut values.builder.code[values.first+index];
            inst.generated_origin=Some(Arc::new(GeneratedOrigin {
                reason:GenerationReason::UnaryConstantFold,
                trigger:Some(GenerationAnchor::UnaryConstantFold {
                    origin:OperationOrigin { source_site:inst.source_site.clone(), generated_origin:None },
                    operation:values.operation,scalar:values.scalar,
                    input_bits:values.source_bits.as_ref().unwrap()[index],result_bits:value.constant.as_ref().unwrap()[index],
                    component_index:index,component_count:value.regs.len(),
                }),
            }));
        },
        ValueUnaryAction::Emit=>{
            let a=values.input.as_ref().unwrap().regs[index];
            let dst=values.builder.reg(values.builder.registers[a]);
            values.builder.emit(InstKind::Unary {dst,op:values.operation,a});values.registers.push(dst);
        },
    }
    0
}
impl Builder<'_> {
    pub(super) fn lower_unary_value(&mut self,name:&str,input:Value,span:Span)->Result<Value> {
        let rule=unary_rule(name,&input.ty,self.scope.source(),span)?;
        let Some(operation)=rule.instruction else {return Ok(input);};
        let scalar=input.ty.components[0].0;
        let bits=input.constant.as_deref();
        let facts=ValueUnaryInput { operation:rule.code,scalar:scalar as u32,registers:input.regs.len(),
            constants:bits.map_or(std::ptr::null(),|bits|bits.as_ptr()),constant_count:bits.map_or(0,|bits|bits.len()),
            constant_present:u32::from(bits.is_some()) };
        let mut values=UnaryValues {builder:self,input:Some(input),operation,scalar,constant:None,source_bits:None,
            proof:None,registers:Vec::new(),first:0,output:None};
        let outcome=unsafe { expand_unary_value(facts,std::ptr::from_mut(&mut values).cast(),unary_action) };
        Ok(match outcome {
            ValueUnaryOutcome::Constant=>values.output.unwrap(),
            ValueUnaryOutcome::Registers=>{
                let input=values.input.unwrap();
                Value {proof:values.proof.unwrap(),literal:input.literal,ty:input.ty,regs:values.registers,uniform:input.uniform,constant:None}
            },
        })
    }
}


fn binary_code(operation:BinaryOp)->u32 {
    use BinaryOp::*;use Comparison as C;
    match operation {
        FAdd=>1,FSub=>2,FMul=>3,FDiv=>4,IAdd=>5,ISub=>6,IMul=>7,
        Compare(C::Equal)=>8,Compare(C::NotEqual)=>9,Compare(C::Less)=>10,Compare(C::Greater)=>11,
        Compare(C::LessEqual)=>12,Compare(C::GreaterEqual)=>13,And=>14,Or=>15,Xor=>16,
        ShiftLeft=>17,ShiftRightLogical=>18,ShiftRightArithmetic=>19,
    }
}
#[repr(C)]
struct BinaryWords { constants:*const Bits,constant_count:usize,registers:usize,constant_present:u32 }
impl BinaryWords {
    fn of(value:&Value)->Self {
        let bits=value.constant.as_deref();
        Self {constants:bits.map_or(std::ptr::null(),|bits|bits.as_ptr()),constant_count:bits.map_or(0,|bits|bits.len()),
            registers:value.regs.len(),constant_present:u32::from(bits.is_some())}
    }
}
#[repr(C)]
struct ValueBinaryInput {
    count:usize,scalar:u32,operation:u32,comparison:u32,remainder:u32,
    left:BinaryWords,right:BinaryWords,divisors:*const IntegerDivisor,divisor_count:usize,divisors_present:u32,
}
#[repr(u32)]
#[derive(Clone,Copy)]
enum ValueBinaryAction {
    BeginConstants,DiscardConstants,ArithmeticProof,ComparisonProof,KnownComparison,FoldConstantValue,KnownConstantValue,
    ConstantOrigin,KnownOrigin,Binary,Quotient,Remainder,Negate,Zero,PreserveFloat,FinishRegisters,ObserveInteger,
    PushConstant,
}
#[repr(u32)]
enum ValueBinaryOutcome { Registers,Constant }
#[repr(C)]
struct ValueBinaryStep {action:ValueBinaryAction,component:usize,left:usize,right:usize,divisor:usize,bits:Bits}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types_values::impl_expand_binary_value"]
    fn expand_binary_value(input:ValueBinaryInput,context:*mut c_void,
        action:unsafe extern "C" fn(*mut c_void,ValueBinaryStep)->usize)->ValueBinaryOutcome;
}
struct BinaryValues<'a,'w> {
    builder:&'a mut Builder<'w>,name:&'a str,left:&'a Value,right:&'a Value,scalar:Scalar,
    comparison:bool,operation:Option<BinaryOp>,literal:bool,ty:Option<Ty>,
    divisors:Option<Vec<IntegerDivisor>>,generated_origin:Option<Arc<GeneratedOrigin>>,
    proof:Option<bounds::Proof>,known:Option<Vec<(Bits,[bool;2])>>,constant:Option<Vec<Bits>>,
    registers:Vec<Reg>,first:usize,output:Option<Value>,
}
unsafe extern "C" fn binary_action(context:*mut c_void,step:ValueBinaryStep)->usize {
    let values=unsafe { &mut *context.cast::<BinaryValues<'_,'_>>() };
    let a=values.left;let b=values.right;let scalar=values.scalar;
    match step.action {
        ValueBinaryAction::BeginConstants=>values.constant=Some(Vec::with_capacity(values.ty.as_ref().unwrap().components.len())),
        ValueBinaryAction::PushConstant=>values.constant.as_mut().unwrap().push(step.bits),
        ValueBinaryAction::DiscardConstants=>values.constant=None,
        ValueBinaryAction::ArithmeticProof=>values.proof=Some(bounds::arithmetic(values.builder,values.name,a,b)),
        ValueBinaryAction::ComparisonProof=>{
            let comparison=[Comparison::Equal,Comparison::NotEqual,Comparison::Less,Comparison::Greater,Comparison::LessEqual,Comparison::GreaterEqual]
                [(binary_code(values.operation.unwrap())-8) as usize];
            values.proof=Some(bounds::Proof::comparison(comparison,a,b));
        },
        ValueBinaryAction::KnownComparison=>{
            values.known=values.proof.as_ref().unwrap().known_boolean_value(values.ty.as_ref().unwrap().components.len());
            return usize::from(values.known.is_some());
        },
        action @ (ValueBinaryAction::FoldConstantValue|ValueBinaryAction::KnownConstantValue)=>{
            let bits=match action {
                ValueBinaryAction::FoldConstantValue=>values.constant.take().unwrap(),
                _=>values.known.as_ref().unwrap().iter().map(|(bits,_)|*bits).collect(),
            };
            values.first=values.builder.code.len();
            let mut value=values.builder.constant_value(values.ty.take().unwrap(),bits,values.generated_origin.take());
            value.literal=values.literal;value.proof=values.proof.take().unwrap();values.output=Some(value);
            return values.builder.code.len()-values.first;
        },
        ValueBinaryAction::ConstantOrigin=>{
            let value=values.output.as_ref().unwrap();
            let left=a.constant.as_ref().unwrap();let right=b.constant.as_ref().unwrap();
            let inst=&mut values.builder.code[values.first+step.component];
            inst.generated_origin=Some(Arc::new(GeneratedOrigin {
                reason:GenerationReason::BinaryConstantFold,
                trigger:Some(GenerationAnchor::BinaryConstantFold {
                    origin:OperationOrigin { source_site:inst.source_site.clone(), generated_origin:inst.generated_origin.clone() },
                    operation:OriginList::from_str(values.name),scalar,
                    result_scalar:value.ty.components[step.component].0,left_bits:left[step.left],right_bits:right[step.right],
                    result_bits:value.constant.as_ref().unwrap()[step.component],
                    left_component_index:step.left,left_component_count:left.len(),right_component_index:step.right,right_component_count:right.len(),
                    component_index:step.component,component_count:value.regs.len(),
                }),
            }));
        },
        ValueBinaryAction::KnownOrigin=>{
            let (result_bits,[false_possible,true_possible])=values.known.as_ref().unwrap()[step.component];
            let numeric=scalar.is_integer()||scalar.is_float();
            let inst=&mut values.builder.code[values.first+step.component];
            inst.generated_origin=Some(Arc::new(GeneratedOrigin {
                reason:GenerationReason::ComparisonKnownValue,
                trigger:Some(GenerationAnchor::ComparisonKnownValue {
                    origin:OperationOrigin { source_site:inst.source_site.clone(), generated_origin:inst.generated_origin.clone() },
                    operation:OriginList::from_str(values.name),
                    left_ranges:if numeric { OriginList::from_pairs(&a.component_range_intervals(step.left)) } else { OriginList::default() },
                    right_ranges:if numeric { OriginList::from_pairs(&b.component_range_intervals(step.right)) } else { OriginList::default() },
                    scalar,left_ranges_present:numeric,right_ranges_present:numeric,
                    left_constant_present:a.constant.is_some(),right_constant_present:b.constant.is_some(),same_value:a.same_component(step.left,b,step.right),
                    false_possible,true_possible,result_bits,left_component_index:step.left,left_component_count:a.regs.len(),
                    right_component_index:step.right,right_component_count:b.regs.len(),component_index:step.component,
                    component_count:values.output.as_ref().unwrap().regs.len(),
                }),
            }));
        },
        ValueBinaryAction::PreserveFloat=>{
            values.builder.code[step.left].float_preserve=values.proof.as_ref().unwrap()
                .binary_requires_float_preserve(scalar,step.component,a,b,values.comparison);
        },
        ValueBinaryAction::FinishRegisters=>values.output=Some(Value {
            proof:values.proof.take().unwrap(),literal:values.literal,ty:values.ty.take().unwrap(),regs:std::mem::take(&mut values.registers),
            uniform:a.uniform&&b.uniform,constant:None,
        }),
        ValueBinaryAction::ObserveInteger=>values.builder.observe_integer_binary(values.name,a,b,values.output.as_mut().unwrap()),
        action @ (ValueBinaryAction::Binary|ValueBinaryAction::Quotient|ValueBinaryAction::Remainder|ValueBinaryAction::Negate|ValueBinaryAction::Zero)=>{
            let dst=values.builder.reg(if values.comparison {Scalar::Bool} else {scalar});
            let ar=a.regs[step.left];let br=b.regs[step.right];
            let kind=if matches!(action,ValueBinaryAction::Binary) {
                InstKind::Binary {dst,op:values.operation.unwrap(),a:ar,b:br}
            } else if matches!(action,ValueBinaryAction::Negate) {
                InstKind::Unary {dst,op:UnaryOp::SignedNegate,a:ar}
            } else if matches!(action,ValueBinaryAction::Zero) {
                InstKind::Constant(dst,scalar,0)
            } else {
                InstKind::IntegerDivide {
                    result:if matches!(action,ValueBinaryAction::Quotient) {IntegerDivisionResult::Quotient(dst)} else {IntegerDivisionResult::Remainder(dst)},
                    src:ar,divisor:values.divisors.as_ref().unwrap()[step.divisor],
                }
            };
            let instruction=values.builder.code.len();
            if let Some(origin)=&values.generated_origin {values.builder.code.push(Inst::generated(kind,origin.clone()));}
            else {values.builder.emit(kind);}
            values.registers.push(dst);return instruction;
        },
    }
    0
}
impl Builder<'_> {
    pub(super) fn numeric_binary_value(&mut self,name:&str,ty:Ty,a:&Value,b:&Value,scalar:Scalar,comparison:bool,
        operation:Option<BinaryOp>,literal:bool,divisors:Option<Vec<IntegerDivisor>>,generated_origin:Option<Arc<GeneratedOrigin>>)->Value {
        let input=ValueBinaryInput {count:ty.components.len(),scalar:scalar as u32,operation:operation.map(binary_code).unwrap_or(0),
            comparison:u32::from(comparison),remainder:u32::from(name=="%"),left:BinaryWords::of(a),right:BinaryWords::of(b),
            divisors:divisors.as_ref().map_or(std::ptr::null(),|d|d.as_ptr()),
            divisor_count:divisors.as_ref().map_or(0,|divisors|divisors.len()),divisors_present:u32::from(divisors.is_some())};
        let mut values=BinaryValues {builder:self,name,left:a,right:b,scalar,comparison,operation,literal,ty:Some(ty),divisors,generated_origin,
            proof:None,known:None,constant:None,registers:Vec::new(),first:0,output:None};
        unsafe {expand_binary_value(input,std::ptr::from_mut(&mut values).cast(),binary_action)};
        values.output.unwrap()
    }
}


#[repr(u32)]
enum SourceBinaryAction {
    Identity,Handle,HandleLeft,HandleRight,DifferenceWithZero,Matrix,CastLeft,CastRight,
    IntegerDivisors,PendingDivisors,DeferredDivisors,MissingDivisors,Numeric,Reenter,
}
#[repr(C)]
struct SourceBinaryInput {plan:Plan,division:u32,left_literal:u32,right_literal:u32}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types_values::impl_lower_source_binary"]
    fn lower_source_binary(input:SourceBinaryInput,context:*mut c_void,
        action:unsafe extern "C" fn(*mut c_void,SourceBinaryAction,u32)->u32)->u32;
}
struct SourceBinaryValues<'a,'w> {
    builder:&'a mut Builder<'w>,name:&'a str,span:Span,plan:Plan,left:Option<Value>,right:Option<Value>,
    origin:Option<Arc<GeneratedOrigin>>,divisors:Option<Vec<IntegerDivisor>>,path:Option<bounds::Clause>,result:Option<Result<Value>>,
}
unsafe extern "C" fn source_binary_action(context:*mut c_void,action:SourceBinaryAction,argument:u32)->u32 {
    let values=unsafe {&mut *context.cast::<SourceBinaryValues<'_,'_>>()};let plan=values.plan;
    match action {
        SourceBinaryAction::Reenter=>{
            let name=match argument {1=>"^",2=>"|",_=>values.name};
            let result=values.builder.binary(name,values.left.take().unwrap(),values.right.take().unwrap(),values.span,values.origin.clone());
            let ok=u32::from(result.is_ok());values.result=Some(result);return ok;
        },
        SourceBinaryAction::Identity=>{
            values.left.as_mut().unwrap().ty=Ty::scalar(Scalar::U64);
            values.right.as_mut().unwrap().ty=Ty::scalar(Scalar::U64);
        },
        SourceBinaryAction::Handle=>{
            values.left.as_mut().unwrap().ty=Ty::vector(Scalar::U32,2);
            values.right.as_mut().unwrap().ty=Ty::vector(Scalar::U32,2);
        },
        SourceBinaryAction::HandleLeft|SourceBinaryAction::HandleRight=>{
            let index=argument as usize;let input=values.result.as_ref().unwrap().as_ref().unwrap();
            let word=Value {ty:Ty::scalar(Scalar::U32),regs:vec![input.regs[index]],proof:input.projected_proof(&[index]),
                literal:false,uniform:input.uniform,constant:input.constant.as_ref().map(|bits|vec![bits[index]])};
            match action {
                SourceBinaryAction::HandleLeft=>values.left=Some(word),
                _=>{values.right=Some(word);values.result=None;},
            }
        },
        SourceBinaryAction::DifferenceWithZero=>{
            values.left=Some(values.result.take().unwrap().unwrap());values.right=Some(values.builder.constant(Scalar::U32,0));
        },
        SourceBinaryAction::Matrix=>{
            let a=values.left.take().unwrap();let b=values.right.take().unwrap();let ty=binary_result_type(plan,&a.ty,&b.ty);
            values.result=Some(Ok(values.builder.matrix_binary(ty,plan,a,b)));
        },
        SourceBinaryAction::CastLeft=>values.left=Some(values.builder.cast(values.left.take().unwrap(),SCALARS[argument as usize])),
        SourceBinaryAction::CastRight=>values.right=Some(values.builder.cast(values.right.take().unwrap(),SCALARS[argument as usize])),
        SourceBinaryAction::IntegerDivisors=>{
            let path=values.builder.residency_path();
            values.divisors=bounds::integer_divisors(values.right.as_ref().unwrap(),&path);values.path=Some(path);
            return u32::from(values.divisors.is_some());
        },
        SourceBinaryAction::PendingDivisors=>return u32::from(values.builder.view_model.pending_values()||values.builder.loop_contexts.iter()
            .any(|context|context.view_inputs.iter().any(|slot|matches!(slot,view::InputSlot::Value{identity:Some(_),..})))),
        SourceBinaryAction::DeferredDivisors=>{
            let result=values.builder.check_view_requirement(view::Requirement::Nonzero {
                value:Box::new(values.right.as_ref().unwrap().clone()),path:values.path.take().unwrap(),span:values.span,
            });
            if let Err(error)=result {values.result=Some(Err(error));return 0;}
            values.divisors=Some(values.right.as_ref().unwrap().regs.iter().copied().map(IntegerDivisor::Value).collect());
        },
        SourceBinaryAction::MissingDivisors=>{
            values.result=Some(values.builder.body_fail(values.span,12,1,""));return 0;
        },
        SourceBinaryAction::Numeric=>{
            values.path=None;
            let a=values.left.as_ref().unwrap();let b=values.right.as_ref().unwrap();let ty=binary_result_type(plan,&a.ty,&b.ty);
            values.result=Some(Ok(values.builder.lower_numeric_binary(values.name,ty,a,b,SCALARS[plan.scalar as usize],
                plan.comparison!=0,binary_instruction(plan.operation),argument!=0,values.divisors.take(),values.origin.take())));
        },
    }1
}
impl Builder<'_> {
    pub(super) fn source_binary_value(&mut self,name:&str,a:Value,b:Value,span:Span,origin:Option<Arc<GeneratedOrigin>>)->Result<Value> {
        let plan=binary_plan(name,&a.ty,a.literal,&b.ty,b.literal,self.scope.source(),span)?;
        let input=SourceBinaryInput {plan,division:u32::from(matches!(name,"/"|"%")),left_literal:u32::from(a.literal),right_literal:u32::from(b.literal)};
        let mut values=SourceBinaryValues {builder:self,name,span,plan,left:Some(a),right:Some(b),origin,divisors:None,path:None,result:None};
        unsafe {lower_source_binary(input,std::ptr::from_mut(&mut values).cast(),source_binary_action)};
        values.result.unwrap()
    }
}

mod subgroup {
    use super::*;

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct Builtin {
        operation: SubgroupOp,
        arity: u32,
        rule: u32,
    }

    #[allow(dead_code)] // Produced by bootstrap.operator_types.
    #[repr(u32)]
    enum OutputShape { U32, Bool, PredicateU32, PredicateBool, Operand, BadShape, BadBits }

    #[allow(dead_code)] // Produced by bootstrap.operator_types.
    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum Input { None, Operand, Pair, BadTarget, BadArity }

    unsafe extern "C" {
        #[link_name="bootstrap.operator_types_builtins::impl_source_subgroup_name"]
        fn source_subgroup_name(bytes: *const u8, length: usize) -> Builtin;
        #[link_name="bootstrap.operator_types_builtins::impl_subgroup_input"]
        fn subgroup_input(builtin: Builtin, count: usize, gpu: u32) -> Input;
        #[link_name="bootstrap.operator_types_builtins::impl_subgroup_result"]
        fn subgroup_result(rule: u32, flags: u32) -> OutputShape;
        #[link_name="bootstrap.operator_types_builtins::impl_subgroup_emit"]
        fn subgroup_emit(operands: *const Reg, count: usize, context: *mut c_void,
            emit: unsafe extern "C" fn(*mut c_void, usize, Reg, u32));
    }

    struct Output<'a, 'w> {
        builder: &'a mut Builder<'w>,
        ty: &'a Ty,
        operation: SubgroupOp,
        lane: Option<Reg>,
        regs: Vec<Reg>,
    }

    unsafe extern "C" fn emit_component(context: *mut c_void, index: usize, input: Reg, has_input: u32) {
        let out = unsafe { &mut *context.cast::<Output<'_, '_>>() };
        let dst = out.builder.reg(out.ty.components[index].0);
        out.builder.emit(InstKind::Subgroup {
            dst, op: out.operation,
            value: OptionalReg { value: input, present: has_input },
            argument: out.lane.map_or(OptionalReg::default(), |value| OptionalReg { value, present: 1 }),
        });
        out.regs.push(dst);
    }

    impl Builder<'_> {
        pub(in crate::check) async fn subgroup(
            &mut self, name: &str, count: usize, span: Span,
            mut argument: impl std::ops::AsyncFnMut(&mut Self, usize) -> Result<Option<Value>>,
            argument_span: impl Fn(usize) -> Span,
        ) -> Option<Result<Option<Value>>> {
            let builtin = unsafe { source_subgroup_name(name.as_ptr(), name.len()) };
            if builtin.rule == 0 { return None; }
            let input = unsafe { subgroup_input(builtin, count, u32::from(self.program.target == Target::Gpu)) };
            let world = self.world;
            Some(unsafe { world.call(async {
                let value = match input {
                    Input::BadTarget => return Err(operator_error(self.scope.source(), span, 5, 1, "", "", "", 0)),
                    Input::BadArity => return Err(operator_error(self.scope.source(), span, 5, 2, "", "", "", 0)),
                    Input::None => None,
                    Input::Operand | Input::Pair => {
                        let Some(value) = argument(self, 0).await? else { return Ok(None); };
                        Some(value)
                    }
                };
                let lane = if matches!(input, Input::Pair) {
                    let Some(lane) = argument(self, 1).await? else { return Ok(None); };
                    self.require_same(&Ty::scalar(Scalar::U32), &lane.ty, argument_span(1))?;
                    Some(lane.regs[0])
                } else {
                    None
                };
                let flags = value.as_ref().map_or(0, |v| {
                    let ty = &v.ty;
                    u32::from(!ty.components.is_empty() && ty.fields.is_empty() && ty.view.is_none() && ty.array.is_none())
                        | (u32::from(ty.is_numeric()) << 1)
                        | (u32::from(ty.components.first().is_some_and(|&(s, _)| s.is_integer())) << 2)
                });
                let shape = subgroup_result(builtin.rule, flags);
                let fixed = match shape {
                    OutputShape::U32 | OutputShape::PredicateU32 => Some(Ty::scalar(Scalar::U32)),
                    OutputShape::Bool | OutputShape::PredicateBool => Some(Ty::scalar(Scalar::Bool)),
                    OutputShape::Operand => None,
                    OutputShape::BadShape => return Err(operator_error(self.scope.source(), span, 5, 3, "", "", "", 0)),
                    OutputShape::BadBits => return Err(operator_error(self.scope.source(), span, 5, 4, "", "", "", 0)),
                };
                if matches!(shape, OutputShape::PredicateU32 | OutputShape::PredicateBool) {
                    self.require_bool(value.as_ref().unwrap(), span)?;
                }
                let ty = fixed.as_ref().unwrap_or_else(|| &value.as_ref().unwrap().ty);
                let count = ty.components.len();
                let operands = value.as_ref().map_or(std::ptr::null(), |v| v.regs.as_ptr());
                let mut out = Output { builder: self, ty, operation: builtin.operation, lane, regs: Vec::with_capacity(count) };
                subgroup_emit(operands, count, std::ptr::from_mut(&mut out).cast(), emit_component);
                let regs = out.regs;
                let ty = fixed.unwrap_or_else(|| value.unwrap().ty);
                Ok(Some(Value { proof: bounds::Proof::default(), literal: false, ty, regs, uniform: false, constant: None }))
            }).await })
        }
    }
}

pub(super) mod atomic {
    use super::*;

    #[allow(dead_code)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    #[repr(u32)]
    enum AtomicSourceKind { Unknown, Load, Store, Add, Sub, Exchange, CompareExchange, Min, Max, And, Or, Xor }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(in crate::check) struct AtomicBuiltin {
        kind: AtomicSourceKind,
        access: Access,
        arity: u32,
        order_index: u32,
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum AtomicOrder { Unknown, Relaxed, Acquire, Release, AcquireRelease }

    #[allow(dead_code)]
    #[derive(PartialEq, Eq)]
    #[repr(u32)]
    enum Location { Invalid, Parameter, Data, Tile, Array, Reference, Application }

    #[repr(C)]
    struct TargetPlan {
        location: Location,
        reference_effect: u32,
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum Inputs { Load, Store, Update, Compare }

    #[repr(C)]
    struct OperationPlan {
        arity: u32,
        inputs: Inputs,
        proof_value: u32,
        result: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operator_types_builtins::impl_source_atomic_name"]
        fn source_atomic_name(bytes: *const u8, length: usize, statement: u32) -> AtomicBuiltin;
        #[link_name = "bootstrap.operator_types_builtins::impl_atomic_target"]
        fn atomic_target(kind: u32, access: u32, indexed: u32) -> TargetPlan;
        #[link_name = "bootstrap.operator_types_builtins::impl_atomic_scalar_supported"]
        fn atomic_scalar_supported(scalar: u32) -> u32;
        #[link_name = "bootstrap.function_body_places::impl_atomic_argument_order"]
        fn argument_order(source: crate::syntax::wire::StorageView, arguments: crate::syntax::wire::Slice, index: usize) -> AtomicOrder;
        #[link_name = "bootstrap.operator_types_builtins::impl_atomic_order_allowed"]
        fn order_allowed(kind: AtomicSourceKind, order: u32, failure: u32) -> u32;
        #[link_name = "bootstrap.operator_types_builtins::impl_atomic_operation_plan"]
        fn atomic_operation_plan(builtin: AtomicBuiltin, count: usize) -> OperationPlan;
    }

    fn atomic_type(ty: &Ty) -> Option<Scalar> {
        let &(scalar, _) = ty.components.first()?;
        (unsafe { atomic_scalar_supported(scalar as u32) } != 0 && *ty == Ty::scalar(scalar))
            .then_some(scalar)
    }

    impl AtomicBuiltin {
        pub(in crate::check) fn from_source(name: &str, statement: bool) -> Option<Self> {
            let builtin = unsafe { source_atomic_name(name.as_ptr(), name.len(), u32::from(statement)) };
            (builtin.kind != AtomicSourceKind::Unknown).then_some(builtin)
        }
    }

    type AtomicAddress = (IndexedSource, Option<Reg>, u32);

    struct AtomicOperands {
        order: MemoryOrder,
        operation: AtomicOp,
        written: Option<Value>,
    }

    impl Builder<'_> {
        pub(in crate::check) fn require_atomic_type(&self, ty: &Ty, span: Span) -> Result<()> {
            if atomic_type(ty).is_some() { Ok(()) } else { Err(operator_error(self.scope.source(), span, 6, 8, "", "", "", 0)) }
        }

        fn atomic_target_plan(&self, place: &Place) -> TargetPlan {
            let (kind, access) = match place.storage() {
                Place::AtomicParameter(_) => (1, Access::Atomic),
                Place::Reference { access, .. } => (2, *access),
                Place::ApplicationElement { access, .. } => (3, *access),
                Place::Element { binding, .. } => (4, self.view_access[binding]),
                Place::TileElement { tile, .. } => (5, self.tiles[*tile].access),
                _ => (0, Access::Value),
            };
            let indexed = u32::from(matches!(place, Place::Indexed { .. }));
            unsafe { atomic_target(kind, access as u32, indexed) }
        }

        pub(in crate::check) fn atomic_storage(&self, place: &Place) -> bool {
            self.atomic_target_plan(place).location != Location::Invalid
        }

        pub(in crate::check) async fn atomic_place(&mut self, target: &Expr) -> Result<Option<Place>> {
            let Some(place) = (unsafe { self.world.call(self.place(target)).await })? else {
                return Ok(None);
            };
            self.atomic_place_value(place, target.span())
        }

        pub(in crate::check) fn atomic_place_value(&mut self, place: Place, span: Span) -> Result<Option<Place>> {
            if self.atomic_storage(&place) { Ok(Some(place)) } else { Err(operator_error(self.scope.source(), span, 6, 10, "", "", "", 0)) }
        }

        pub(in crate::check) async fn atomic_position_borrows(&self, place: &Place, span: Span) -> Result<view::Borrow> {
            let borrow = unsafe { self.world.call(self.position_borrows(place, span)).await }?;
            Ok(borrow.map_sources(|source| match source {
                view::Source::Position(mut origin) => {
                    Arc::make_mut(&mut origin).writable = true;
                    view::Borrow::source(view::Source::Position(origin))
                }
                source => view::Borrow::source(source),
            }))
        }

        async fn atomic_location(
            &mut self, target: &Expr, access: Access,
        ) -> Result<Option<(Place, Option<AtomicAddress>, Scalar)>> {
            let Some(place) = (unsafe { self.world.call(self.place(target)).await })? else {
                return Ok(None);
            };
            let span = target.span();
            let plan = self.atomic_target_plan(&place);
            if plan.location == Location::Invalid {
                return Err(operator_error(self.scope.source(), span, 6, 10, "", "", "", 0));
            }
            let Some(scalar) = atomic_type(place.ty()) else {
                return Err(operator_error(self.scope.source(), span, 6, 9, "", "", "", 0));
            };
            unsafe { self.world.call(self.require_place_access(&place, access, span)).await }?;
            if plan.reference_effect != 0 {
                let borrow = unsafe { self.world.call(self.atomic_position_borrows(&place, span)).await }?;
                self.check_view_requirement(view::Requirement::Dataset {
                    borrow, index: None, access, atomic: true, values: None, span,
                })?;
            } else {
                self.dataset_effect(&place, access, true, span)?;
            }

            if plan.location == Location::Parameter {
                return Ok(Some((place, None, scalar)));
            }

            let (offset, word) = match &place {
                Place::Indexed { offset, words, .. } => (Some(*offset), words[0]),
                Place::Element { words, .. } | Place::TileElement { words, .. }
                    | Place::Reference { words, .. } | Place::ApplicationElement { words, .. } =>
                    (None, words[0]),
                _ => unreachable!(),
            };
            let address = match (plan.location, place.storage()) {
                (Location::Data, Place::Element { binding, index, .. }) =>
                    (IndexedSource::Data { binding: *binding, index: *index }, offset, word),
                (Location::Tile, Place::TileElement { tile, index, .. }) =>
                    (IndexedSource::Tile { tile: *tile, index: *index }, offset, word),
                (Location::Array, storage) => {
                    let (source, index, byte) =
                        self.array_memory(storage, offset.unwrap(), word, scalar, access.writes(), span)?;
                    (source, Some(index), byte)
                }
                (Location::Reference, Place::Reference { address, .. }) => {
                    let (address, byte) = address.component(word);
                    let index = self.constant(Scalar::U32, 0).regs[0];
                    (IndexedSource::View { address, index, stride: ElementStride::Constant(0) }, None, byte)
                }
                (Location::Application, Place::ApplicationElement { handle, identity, index, stride, .. }) => {
                    let (address, index, stride) = self.application_memory(
                        *handle, *identity, *index, *stride, access.writes(), None, [(scalar, word)], span,
                    )?;
                    (IndexedSource::View { address, index, stride: ElementStride::Constant(u64::from(stride)) }, offset, word)
                }
                _ => unreachable!(),
            };
            Ok(Some((place, Some(address), scalar)))
        }

        fn atomic_order(&self, args: &Expressions, index: usize) -> Result<MemoryOrder> {
            let source = args.source_view();
            match unsafe { argument_order(source.storage(), args.source_slice(), index) } {
                AtomicOrder::Relaxed => Ok(MemoryOrder::Relaxed),
                AtomicOrder::Acquire => Ok(MemoryOrder::Acquire),
                AtomicOrder::Release => Ok(MemoryOrder::Release),
                AtomicOrder::AcquireRelease => Ok(MemoryOrder::AcquireRelease),
                AtomicOrder::Unknown =>
                    Err(operator_error(self.scope.source(), args.at(index).span(), 6, 3, "", "", "", 0)),
            }
        }

        async fn atomic_value(&mut self, expression: &Expr, scalar: Scalar) -> Result<Option<Value>> {
            let Some(value) = (unsafe { self.world.call(self.expr(expression)).await })? else {
                return Ok(None);
            };
            self.require_same(&Ty::scalar(scalar), &value.ty, expression.span())?;
            Ok(Some(value))
        }

        async fn atomic_operands(
            &mut self, builtin: AtomicBuiltin, plan: &OperationPlan, args: &Expressions, scalar: Scalar,
            name: &str, span: Span,
        ) -> Result<Option<AtomicOperands>> {
            let order_index = builtin.order_index as usize;
            if matches!(plan.inputs, Inputs::Store) {
                let Some(value) = (unsafe { self.world.call(self.atomic_value(&args.at(1), scalar)).await })? else {
                    return Ok(None);
                };
                let order = self.atomic_order(args, order_index)?;
                if unsafe { order_allowed(builtin.kind, order as u32, 0) } == 0 {
                    return Err(operator_error(self.scope.source(), args.at(order_index).span(), 6, 4, "", "", "", 0));
                }
                return Ok(Some(AtomicOperands {
                    order, operation: AtomicOp::Store(value.regs[0]), written: Some(value),
                }));
            }
            let order = self.atomic_order(args, order_index)?;
            if matches!(plan.inputs, Inputs::Load) {
                if unsafe { order_allowed(builtin.kind, order as u32, 0) } == 0 {
                    return Err(operator_error(self.scope.source(), args.at(order_index).span(), 6, 5, "", "", "", 0));
                }
                return Ok(Some(AtomicOperands { order, operation: AtomicOp::Load, written: None }));
            }

            let Some(value) = (unsafe { self.world.call(self.atomic_value(&args.at(1), scalar)).await })? else {
                return Ok(None);
            };
            let register = value.regs[0];
            if matches!(plan.inputs, Inputs::Compare) {
                let Some(desired) = (unsafe { self.world.call(self.atomic_value(&args.at(2), scalar)).await })? else {
                    return Ok(None);
                };
                let failure = self.atomic_order(args, 4)?;
                if unsafe { order_allowed(builtin.kind, order as u32, failure as u32) } == 0 {
                    return Err(operator_error(self.scope.source(), args.at(4).span(), 6, 6, "", "", "", 0));
                }
                let operation = AtomicOp::CompareExchange { expected: register, desired: desired.regs[0], failure };
                return Ok(Some(AtomicOperands { order, operation, written: Some(desired) }));
            }

            let operation = match builtin.kind {
                AtomicSourceKind::Unknown | AtomicSourceKind::Load | AtomicSourceKind::Store | AtomicSourceKind::CompareExchange =>
                    return Err(operator_error(self.scope.source(), span, 6, 7, name, "", "", 0)),
                AtomicSourceKind::Add => AtomicOp::Add(register),
                AtomicSourceKind::Sub => AtomicOp::Sub(register),
                AtomicSourceKind::Exchange => AtomicOp::Exchange(register),
                AtomicSourceKind::Min => AtomicOp::Min(register),
                AtomicSourceKind::Max => AtomicOp::Max(register),
                AtomicSourceKind::And => AtomicOp::And(register),
                AtomicSourceKind::Or => AtomicOp::Or(register),
                AtomicSourceKind::Xor => AtomicOp::Xor(register),
            };
            let written = (plan.proof_value != 0).then_some(value);
            Ok(Some(AtomicOperands { order, operation, written }))
        }

        pub(in crate::check) async fn atomic_operation(
            &mut self, builtin: AtomicBuiltin, name: &str, args: &Expressions, span: Span,
        ) -> Result<Option<Value>> {
            let plan = unsafe { atomic_operation_plan(builtin, args.len()) };
            if plan.arity != 0 {
                return Err(operator_error(self.scope.source(), span, 6, plan.arity, name, "", "", u64::from(builtin.arity)));
            }

            let Some((place, address, scalar)) =
                (unsafe { self.world.call(self.atomic_location(&args.at(0), builtin.access)).await })?
            else {
                return Ok(None);
            };
            let Some(operands) =
                (unsafe { self.world.call(self.atomic_operands(builtin, &plan, args, scalar, name, span)).await })?
            else {
                return Ok(None);
            };

            let result = (plan.result != 0).then(|| self.reg(scalar));
            if let Some((target, offset, word)) = address {
                if builtin.access.writes() {
                    let output = operands.written.as_ref().map(|value| {
                        self.path_proof(&value.ty, bounds::Proof::capture(value))
                            .element_facts(|binding| bounds::Proof::default().with_domains(Domains::from([IndexDomain::Data(binding)])))
                    });
                    self.data_access(&place, Access::Write, output.as_ref());
                }
                if let IndexedSource::Data { binding, .. } = &target {
                    if builtin.access.reads() {
                        self.reads.insert(*binding);
                    }
                    if builtin.access.writes() {
                        self.writes.insert(*binding);
                        self.cross_access.insert(*binding);
                    }
                }
                self.emit(InstKind::Atomic(Atomic {
                    result: result.into(), scalar, target, word, offset: offset.into(), op: operands.operation, order: operands.order,
                }));
            }

            Ok(result.map(|register| Value {
                proof: bounds::Proof::default(), literal: false, ty: Ty::scalar(scalar),
                regs: vec![register], uniform: false, constant: None,
            }))
        }
    }
}

pub(super) mod matrix {
    use super::*;

    #[repr(u32)]
    #[derive(Clone,Copy,PartialEq,Eq)]
    pub(in crate::check) enum MatrixBuiltin { Unknown,Transpose,Determinant,Inverse }
    #[repr(C)]
    struct MatrixIntrinsicInput { present:u32, rows:u32, columns:u32 }
    unsafe extern "C" {
        #[link_name="bootstrap.operator_types_matrix::impl_source_matrix_intrinsic"]
        fn source_matrix_intrinsic(bytes:*const u8,length:usize)->MatrixBuiltin;
    }
    impl MatrixBuiltin {
        pub(in crate::check) fn recognize(name:&str)->Self { unsafe { source_matrix_intrinsic(name.as_ptr(),name.len()) } }
    }

    #[repr(u32)]
    enum MatrixAction { Copy, Add, Subtract, Multiply, Divide, Negate, Constant }

    #[derive(Clone, Copy)]
    #[repr(C)]
    struct MatrixOperand {
        slot: u32,
        take: u32,
    }

    #[repr(C)]
    struct MatrixStep {
        action: MatrixAction,
        left: MatrixOperand,
        right: MatrixOperand,
        destination: u32,
        bits: u32,
    }

    #[repr(u32)]
    enum MatrixControl { Cast,Select,Whole,Part,Release,InverseBegin,TransposeBegin,ResultBegin,Width,Reserve,Constant,Output,TransposeOutput }
    #[repr(C)]
    struct MatrixCommand { need:MatrixControl,first:u64,second:u64 }
    unsafe extern "C" {
        #[link_name="bootstrap.operator_types_matrix::impl_matrix_binary_value"]
        fn matrix_binary_value(plan:operators::Plan,context:*mut c_void,
            action:unsafe extern "C" fn(*mut c_void,MatrixCommand)->u64,
            emit:unsafe extern "C" fn(*mut c_void,MatrixStep));
        #[link_name="bootstrap.operator_types_matrix::impl_matrix_intrinsic_value"]
        fn matrix_intrinsic_value(builtin:MatrixBuiltin,count:u64,input:MatrixIntrinsicInput,
            context:*mut c_void,
            action:unsafe extern "C" fn(*mut c_void,MatrixCommand)->u64,
            emit:unsafe extern "C" fn(*mut c_void,MatrixStep))->u32;
    }

    enum MatrixInputs { Binary([Option<Value>;2]),Intrinsic(Vec<Value>) }
    impl MatrixInputs {
        fn get(&self,index:usize)->&Value {
            match self {Self::Binary(values)=>values[index].as_ref().unwrap(),Self::Intrinsic(values)=>&values[index]}
        }
        fn take(&mut self,index:usize)->Value {
            match self {Self::Binary(values)=>values[index].take().unwrap(),Self::Intrinsic(values)=>values.pop().unwrap()}
        }
        fn put(&mut self,index:usize,value:Value) {
            match self {Self::Binary(values)=>values[index]=Some(value),Self::Intrinsic(values)=>values.push(value)}
        }
    }

    // The slots hold the actual typed values. Only the B expansion assigns a
    // temporary position, moves its last use, or publishes a result component.
    struct MatrixValues<'a, 'w> {
        builder: &'a mut Builder<'w>,
        inputs: MatrixInputs,
        current: Option<Value>,
        ty: Option<Ty>,
        slots: Vec<Option<Value>>,
        result: Option<Value>,
    }

    impl<'a,'w> MatrixValues<'a,'w> {
        fn new(builder:&'a mut Builder<'w>,inputs:MatrixInputs,ty:Option<Ty>)->Self {
            Self {builder,inputs,current:None,ty,slots:Vec::new(),result:None}
        }
        fn operand(&mut self, operand: MatrixOperand) -> Value {
            let slot = &mut self.slots[operand.slot as usize];
            if operand.take != 0 {
                slot.take().unwrap()
            } else {
                slot.as_ref().unwrap().clone()
            }
        }

        fn emit(&mut self, step: MatrixStep) -> Value {
            let (token, operation) = match step.action {
                MatrixAction::Copy => return self.operand(step.left),
                MatrixAction::Constant => {
                    self.slots[step.left.slot as usize].take();
                    return self.builder.constant(Scalar::F32, u64::from(step.bits));
                }
                MatrixAction::Negate => {
                    let mut value = self.operand(step.left);
                    let dst = self.builder.reg(Scalar::F32);
                    self.builder.emit(InstKind::Unary {
                        dst,
                        op: UnaryOp::FloatNegate,
                        a: value.regs[0],
                    });
                    value.regs[0] = dst;
                    value.proof = bounds::Proof::default();
                    return value;
                }
                MatrixAction::Multiply => ("*", BinaryOp::FMul),
                MatrixAction::Add => ("+", BinaryOp::FAdd),
                MatrixAction::Subtract => ("-", BinaryOp::FSub),
                MatrixAction::Divide => ("/", BinaryOp::FDiv),
            };
            let left = self.operand(step.left);
            let right = self.operand(step.right);
            self.builder.lower_numeric_binary(token, Ty::scalar(Scalar::F32), &left, &right,
                Scalar::F32, false, Some(operation), false, None, None)
        }
    }

    fn matrix_output(ty: Ty) -> Value {
        let width = ty.components.len();
        Value {
            ty, proof: bounds::Proof::default(), literal: false, uniform: true,
            regs: Vec::with_capacity(width), constant: Some(Vec::with_capacity(width)),
        }
    }

    unsafe extern "C" fn matrix_action(context:*mut c_void,command:MatrixCommand)->u64 {
        let values=unsafe { &mut *context.cast::<MatrixValues<'_,'_>>() };
        let first=command.first as usize;
        match command.need {
            MatrixControl::Cast=>{
                let value=values.inputs.take(first);
                let value=values.builder.cast(value,Scalar::F32);
                values.inputs.put(first,value);
            }
            MatrixControl::Select=>values.current=Some(values.inputs.take(first)),
            MatrixControl::Whole=>values.slots.push(values.current.take()),
            MatrixControl::Part=>values.slots.push(Some(Builder::matrix_component(values.current.as_ref().unwrap(),first))),
            MatrixControl::Release=>{values.current.take();}
            MatrixControl::InverseBegin => {
                let ty = values.current.take().unwrap().ty;
                values.result = Some(matrix_output(ty));
            }
            MatrixControl::TransposeBegin => {
                values.result = Some(matrix_output(Ty::matrix(first, command.second as usize)));
            }
            MatrixControl::ResultBegin => values.result = Some(matrix_output(values.ty.take().unwrap())),
            MatrixControl::Width => return values.inputs.get(first).regs.len() as u64,
            MatrixControl::Reserve => values.slots.reserve_exact(first),
            MatrixControl::Constant => return match &values.slots[first].as_ref().unwrap().constant {
                Some(bits) => (1u64 << 32) | u64::from(bits[0] as u32),
                None => 0,
            },
            MatrixControl::Output => {
                let value = values.slots[first].take().unwrap();
                match values.result.as_mut() {
                    Some(result) => Builder::append_value(result, value, false),
                    None => values.result = Some(value),
                }
            }
            MatrixControl::TransposeOutput => {
                let component = Builder::matrix_component(values.current.as_ref().unwrap(), first);
                Builder::append_value(values.result.as_mut().unwrap(), component, false);
            }
        }
        0
    }

    unsafe extern "C" fn emit_matrix(context: *mut c_void, step: MatrixStep) {
        let values = unsafe { &mut *context.cast::<MatrixValues<'_, '_>>() };
        let destination = step.destination as usize;
        let value = values.emit(step);
        if destination >= values.slots.len() {
            values.slots.resize_with(destination + 1, || None);
        }
        values.slots[destination] = Some(value);
    }

    impl Builder<'_> {
        pub(in crate::check) fn matrix_component(value: &Value, at: usize) -> Value {
            Value {
                proof: value.projected_proof(&[at]),
                literal: false,
                ty: Ty::scalar(Scalar::F32),
                regs: vec![value.regs[at]],
                uniform: value.uniform,
                constant: value.constant.as_ref().map(|v| vec![v[at]]),
            }
        }
        pub(in crate::check) fn append_value(result:&mut Value,value:Value,replace_proof:bool) {
            result.uniform &= value.uniform;
            if replace_proof { result.proof=value.proof; } else { result.proof.append(&value); }
            result.regs.extend(value.regs);
            result.constant=result.constant.take().zip(value.constant).map(|(mut a,b)|{a.extend(b);a});
        }
        pub(in crate::check) fn matrix_binary(&mut self, ty: Ty, plan: operators::Plan, a: Value, b: Value) -> Value {
            let mut values=MatrixValues::new(self,MatrixInputs::Binary([Some(a),Some(b)]),Some(ty));
            unsafe { matrix_binary_value(plan,std::ptr::from_mut(&mut values).cast(),matrix_action,emit_matrix); }
            values.result.take().unwrap()
        }

        pub(in crate::check) fn matrix_intrinsic(
            &mut self,
            builtin:MatrixBuiltin,
            args:Vec<Value>,
            span:Span,
        )->Result<Value> {
            let count=args.len() as u64;
            let input=args.first().and_then(|v|v.ty.matrix_shape()).map_or(
                MatrixIntrinsicInput { present:0,rows:0,columns:0 },
                |(rows,columns)|MatrixIntrinsicInput { present:1,rows:rows as u32,columns:columns as u32 },
            );
            let mut values=MatrixValues::new(self,MatrixInputs::Intrinsic(args),None);
            let status=unsafe { matrix_intrinsic_value(builtin,count,input,std::ptr::from_mut(&mut values).cast(),matrix_action,emit_matrix) };
            if status!=0 { return Err(operator_error(values.builder.scope.source(),span,7,status,"","","",0)); }
            Ok(values.result.take().unwrap())
        }
    }
}

pub(super) mod results {
    use super::*;

    impl Builder<'_> {
        #[inline(never)]
        pub(in crate::check) async fn variant_constructor_type(&self,name:&str,explicit:Option<&[GenericArgument]>,expected:Option<&Ty>,span:Span)->Result<Option<(Ty,usize)>> {
            unsafe{self.world.call(self.variant_constructor_type_with(name,expected,span,|parent|{
                explicit.map(|arguments|{let mut syntax=TypeName::named(parent);syntax.arguments=arguments.to_vec();syntax})
            })).await}
        }
        pub(in crate::check) async fn variant_constructor_type_with(&self,name:&str,expected:Option<&Ty>,span:Span,
            explicit:impl FnOnce(&str)->Option<TypeName>)->Result<Option<(Ty,usize)>> {
            let Some((parent,member))=name.rsplit_once("::") else{return Ok(None)};
            let Some(key)=self.world.resolve(parent,self.scope.module(),self.scope.imports(),false).unique() else{return Ok(None)};
            if self.world.record(&key).0.variants().is_empty(){return Ok(None);}
            let syntax=explicit(parent).unwrap_or_else(||{
                let mut syntax=TypeName::named(parent);
                if let Some(expected)=expected.filter(|ty|ty.name.split_once('<').map_or(ty.name.as_str(),|(root,_)|root)==key){
                    syntax.arguments=expected.syntax().arguments;
                }
                syntax
            });
            let ty=unsafe { self.world.call(self.expected_storage(&syntax,span)).await }?;
            let Some(index)=ty.variants.iter().position(|variant|variant.name==member) else{return Err(operator_error(self.scope.source(),span,8,1,&ty.name,member,"",0));};
            Ok(Some((ty,index)))
        }
        #[inline(never)]
        pub(in crate::check) async fn expr_expected(
            &mut self,
            e: &Expr,
            expected: Option<&Ty>,
        ) -> Result<Option<Value>> {
            unsafe{self.world.call(invocation::expected(self,e,expected)).await}
        }

        #[inline(never)]
        pub(in crate::check) async fn value_variant_constructor(&mut self,ty:Ty,index:usize,args:&Expressions,span:Span)->Result<Option<Value>> {
            unsafe { self.world.call(self.variant_values(ty,index,args.len(),span,async |builder,expected| builder.world.call(builder.expr_expected(&args.at(0),Some(expected))).await)).await }
        }
        pub(in crate::check) async fn variant_values(&mut self,ty:Ty,index:usize,count:usize,span:Span,
            argument:impl std::ops::AsyncFnOnce(&mut Self,&Ty)->Result<Option<Value>>)->Result<Option<Value>> {
            let mut cursor=crate::check::flow::LocalCursor {phase:0};
            let mut facts=VariantBuildFacts {owned:0,cpu:0,application:0,unit:0,arguments:count,continuing:0,present:0};
            let mut argument=Some(argument);let mut value=None;
            loop {
                let step=unsafe {variant_build_step(cursor,facts)};cursor=step.cursor;
                match step.need {
                    VariantBuildNeed::Payload=>facts.unit=u32::from(ty.variants[index].ty.name=="void"),
                    VariantBuildNeed::VoidArguments=>return Err(operator_error(self.scope.source(),span,8,2,"","","",0)),
                    VariantBuildNeed::PayloadArguments=>return Err(operator_error(self.scope.source(),span,8,3,"","","",0)),
                    VariantBuildNeed::Evaluate=>{value=argument.take().unwrap()(self,&ty.variants[index].ty).await?;facts.present=u32::from(value.is_some());}
                    VariantBuildNeed::Check=>self.require_same(&ty.variants[index].ty,&value.as_ref().unwrap().ty,span)?,
                    VariantBuildNeed::Build=>return Ok(Some(self.variant_value(ty,index,value))),
                    VariantBuildNeed::Complete=>return Ok(None),
                    VariantBuildNeed::InvalidTarget|VariantBuildNeed::Unit|VariantBuildNeed::Missing|VariantBuildNeed::Storage=>unsafe {std::hint::unreachable_unchecked()},
                }
            }
        }
        fn result_component(&mut self,value:&Value,index:usize,scalar:Scalar)->Value {
            let source=value.ty.components[index].0;
            let mut values=WordValues {builder:self,input:value,offset:0,current:None,right:None,joined:None};
            unsafe {lower_variant_component(source as u32,scalar as u32,index,std::ptr::from_mut(&mut values).cast(),word_action)};
            values.current.unwrap()
        }
        fn result_word(&mut self,value:&Value,offset:u32,scalar:Scalar)->Value {
            let input=WordInput {components:ComponentSlice::of(&value.ty.components),offset,target:scalar as u32};
            let mut values=WordValues {builder:self,input:value,offset,current:None,right:None,joined:None};
            unsafe {lower_variant_word(input,std::ptr::from_mut(&mut values).cast(),word_known,word_action)};
            values.current.unwrap()
        }
        pub(in crate::check) fn result_value(&mut self, ty: Ty, success: bool, payload: Option<Value>) -> Value {
            self.variant_value(ty,usize::from(!success),payload)
        }
        pub(in crate::check) fn variant_value(&mut self, ty: Ty, index: usize, payload: Option<Value>) -> Value {
            let storage_views:Vec<usize>=view_contracts::components(&ty).into_iter().collect();
            let selected_views:Vec<usize>=view_contracts::components(&ty.variants[index].ty).into_iter().collect();
            let payload_views:Vec<usize>=payload.as_ref().map_or_else(Vec::new,|v|view_contracts::components(&v.ty).into_iter().collect());
            let input=VariantInput {
                storage:ComponentSlice::of(&ty.components),
                payload:payload.as_ref().map_or_else(ComponentSlice::empty,|v|ComponentSlice::of(&v.ty.components)),
                selected:ComponentSlice::of(&ty.variants[index].ty.components),
                storage_views:UsizeSlice::of(&storage_views),
                payload_views:UsizeSlice::of(&payload_views),
                selected_views:UsizeSlice::of(&selected_views),
                offset:ty.variant_payload_offset(),
                has_payload:u32::from(payload.is_some()),
                unit:u32::from(ty.variants[index].ty.name=="void"),
                scalar:ty.components[0].0 as u32,
                discriminant:Bits::from(ty.variants[index].discriminant),
            };
            let mut values=VariantValues {builder:self,mode:VariantMode::Build,input:None,ty:Some(ty),payload,output:None,
                index,offset:input.offset,word:None,expected:None,span:None,origin:None,test:None};
            unsafe {run_variant_value(VariantMode::Build,input,std::ptr::from_mut(&mut values).cast(),variant_load,variant_action)};values.output.unwrap()
        }
        pub(in crate::check) fn result_payload(&mut self, value: &Value, success: bool) -> Option<Value> {
            self.variant_payload(value,usize::from(!success))
        }
        pub(in crate::check) fn variant_payload(&mut self, value: &Value, index: usize) -> Option<Value> {
            let payload_views:Vec<usize>=view_contracts::components(&value.ty.variants[index].ty).into_iter().collect();
            let input=VariantInput {
                storage:ComponentSlice::of(&value.ty.components),
                payload:ComponentSlice::of(&value.ty.variants[index].ty.components),
                selected:ComponentSlice::empty(),
                storage_views:UsizeSlice::of(&[]),
                payload_views:UsizeSlice::of(&payload_views),
                selected_views:UsizeSlice::of(&[]),
                offset:value.ty.variant_payload_offset(),
                has_payload:0,
                unit:u32::from(value.ty.variants[index].ty.name=="void"),
                scalar:value.ty.components[0].0 as u32,
                discriminant:Bits::from(value.ty.variants[index].discriminant),
            };
            let mut values=VariantValues {builder:self,mode:VariantMode::Read,input:Some(value),ty:None,payload:None,output:None,
                index,offset:input.offset,word:None,expected:None,span:None,origin:None,test:None};
            unsafe {run_variant_value(VariantMode::Read,input,std::ptr::from_mut(&mut values).cast(),variant_load,variant_action)};values.output
        }
        pub(in crate::check) fn result_condition(&mut self, value: &Value, span: Span) -> Result<Value> {
            self.variant_condition(value,0,span,None)
        }
        pub(in crate::check) fn variant_condition(&mut self,value:&Value,index:usize,span:Span,origin:Option<Arc<GeneratedOrigin>>)->Result<Value> {
            let input=VariantInput {
                storage:ComponentSlice::empty(),payload:ComponentSlice::empty(),selected:ComponentSlice::empty(),
                storage_views:UsizeSlice::of(&[]),payload_views:UsizeSlice::of(&[]),selected_views:UsizeSlice::of(&[]),
                offset:value.ty.variant_payload_offset(),has_payload:0,unit:u32::from(value.ty.variants[index].ty.name=="void"),
                scalar:value.ty.components[0].0 as u32,discriminant:Bits::from(value.ty.variants[index].discriminant),
            };
            let mut values=VariantValues {builder:self,mode:VariantMode::Test,input:Some(value),ty:None,payload:None,output:None,
                index,offset:input.offset,word:None,expected:None,span:Some(span),origin,test:None};
            unsafe {run_variant_value(VariantMode::Test,input,std::ptr::from_mut(&mut values).cast(),variant_load,variant_action)};values.test.unwrap()
        }
        pub(in crate::check) async fn check_variant_patterns(&self,ty:&Ty,arms:&MatchArms,span:Span)->Result<Vec<MatchArm>> {
            let mut cursor=PatternCursor {phase:0,index:0};
            let mut facts=PatternFacts {eligible:u32::from(ty.has_variants()),owner:0,found:0,duplicate:0,unit:0,binding:0,named:0,present:0,arms:arms.len(),variants:ty.variants.len()};
            let mut selected=vec![None;ty.variants.len()];let mut arm=None;let mut label=PatternLabel {qualified:0,owner:0,start:0};let mut index=0;
            loop {let step=unsafe {pattern_step(cursor,facts)};cursor=step.cursor;match step.need {
                PatternNeed::InvalidType=>return Err(operator_error(self.scope.source(),span,8,4,"","","",0)),
                PatternNeed::Arm=>{let current=arms.at(cursor.index);let spelling=current.variant();label=unsafe {pattern_label(Bytes::new(spelling))};facts.owner=label.qualified;arm=Some(current);},
                PatternNeed::Owner=>{let arm=arm.as_ref().unwrap();let mut syntax=ty.syntax();syntax.name=arm.variant()[..label.owner].into();syntax.canonical=false;let expected=unsafe {self.world.call(self.expected_storage(&syntax,arm.span())).await}?;self.require_same(ty,&expected,arm.span())?;},
                PatternNeed::Find=>{let name=&arm.as_ref().unwrap().variant()[label.start..];let variants:Vec<Bytes>=ty.variants.iter().map(|v|Bytes::new(&v.name)).collect();index=unsafe {pattern_find(Bytes::new(name),variants.as_ptr(),variants.len())};facts.found=u32::from(index<ty.variants.len());},
                PatternNeed::Unknown=>return Err(operator_error(self.scope.source(),arm.as_ref().unwrap().span(),8,1,&ty.name,&arm.as_ref().unwrap().variant()[label.start..],"",0)),
                PatternNeed::Select=>{facts.duplicate=u32::from(selected[index].replace(arm.as_ref().unwrap().clone()).is_some());},
                PatternNeed::Duplicate=>return Err(operator_error(self.scope.source(),arm.as_ref().unwrap().span(),8,5,"","","",0)),
                PatternNeed::Inspect=>{let name=arm.as_ref().unwrap().binding();let spelling=name.unwrap_or("");facts.unit=u32::from(ty.variants[index].ty.name=="void");facts.binding=u32::from(name.is_some());facts.named=unsafe {pattern_binding(facts.binding,spelling.as_ptr(),spelling.len())};},
                PatternNeed::MissingBinding=>return Err(operator_error(self.scope.source(),arm.as_ref().unwrap().span(),8,6,"","","",0)),
                PatternNeed::UnitBinding=>return Err(operator_error(self.scope.source(),arm.as_ref().unwrap().span(),8,7,"","","",0)),
                PatternNeed::Coverage=>facts.present=u32::from(selected[cursor.index].is_some()),
                PatternNeed::Incomplete=>return Err(operator_error(self.scope.source(),span,8,8,"","","",0)),
                PatternNeed::Complete=>return Ok(selected.into_iter().map(Option::unwrap).collect()),
            }}
        }

    }


    #[repr(C)]
    struct WordConstants {left:Bits,right:Bits,left_present:u32,right_present:u32}
    #[repr(C)]
    struct WordInput {components:ComponentSlice,offset:u32,target:u32}
    #[repr(u32)]
    #[derive(Clone,Copy)]
    enum WordOperation {ShiftRight,And,ShiftLeft,Or}
    #[repr(u32)]
    enum WordAction {BeginComponent,Bitcast,Cast,CastKeepProof,Project,RightConstant,TakeJoined,Emit,Accumulate,TakeAccumulated,Zero,FinalComponent,NonzeroBytes,MarkNonzero}
    #[repr(C)]
    struct WordStep {action:WordAction,index:usize,scalar:u32,operation:WordOperation,present:u32,bits:Bits}
    unsafe extern "C" {
        #[link_name="bootstrap.operator_types_values::impl_lower_variant_component"]
        fn lower_variant_component(source:u32,target:u32,index:usize,context:*mut c_void,
            action:unsafe extern "C" fn(*mut c_void,WordStep)->u32);
        #[link_name="bootstrap.operator_types_values::impl_lower_variant_word"]
        fn lower_variant_word(input:WordInput,context:*mut c_void,
            known:unsafe extern "C" fn(*const c_void)->WordConstants,
            action:unsafe extern "C" fn(*mut c_void,WordStep)->u32);
    }
    struct WordValues<'a,'w> {builder:&'a mut Builder<'w>,input:&'a Value,offset:u32,current:Option<Value>,right:Option<Value>,joined:Option<Value>}
    unsafe extern "C" fn word_known(context:*const c_void)->WordConstants {
        let values=unsafe {&*context.cast::<WordValues<'_,'_>>()};
        let bits=|value:&Value|value.constant.as_ref().map_or((0,0),|bits|(bits[0],1));
        let(left,left_present)=bits(values.current.as_ref().unwrap());let(right,right_present)=bits(values.right.as_ref().unwrap());
        WordConstants {left,right,left_present,right_present}
    }
    unsafe extern "C" fn word_action(context:*mut c_void,step:WordStep)->u32 {
        let values=unsafe {&mut *context.cast::<WordValues<'_,'_>>()};let scalar=operators::SCALARS[step.scalar as usize];
        match step.action {
            WordAction::BeginComponent=>{
                let input=values.input;let index=step.index;
                values.current=Some(Value {ty:Ty::scalar(scalar),regs:vec![input.regs[index]],proof:input.projected_proof(&[index]),
                    uniform:input.uniform,literal:false,constant:input.constant.as_ref().map(|bits|vec![bits[index]])});
            },
            WordAction::Bitcast=>{
                let value=values.current.as_mut().unwrap();let reg=values.builder.reg(scalar);
                values.builder.emit(InstKind::Unary {dst:reg,op:UnaryOp::Bitcast,a:value.regs[0]});
                value.ty=Ty::scalar(scalar);value.regs=vec![reg];value.proof=bounds::Proof::default();
            },
            WordAction::Cast=>values.current=Some(values.builder.cast(values.current.take().unwrap(),scalar)),
            WordAction::CastKeepProof=>{
                let value=values.current.take().unwrap();let proof=bounds::Proof::capture(&value);
                let mut value=values.builder.cast(value,scalar);value.proof=proof;values.current=Some(value);
            },
            WordAction::Project=>values.current=Some(values.builder.result_component(values.input,step.index,scalar)),
            WordAction::RightConstant=>values.right=Some(values.builder.constant(scalar,step.bits)),
            WordAction::TakeJoined=>{values.right=values.joined.take();return u32::from(values.right.is_some());},
            WordAction::Emit=>{
                let word=values.current.take().unwrap();let rhs=values.right.take().unwrap();
                let(name,op)=match step.operation {WordOperation::ShiftRight=>(">>",BinaryOp::ShiftRightLogical),WordOperation::And=>("&",BinaryOp::And),
                    WordOperation::ShiftLeft=>("<<",BinaryOp::ShiftLeft),WordOperation::Or=>("|",BinaryOp::Or)};
                let proof=bounds::arithmetic(values.builder,name,&word,&rhs);let dst=values.builder.reg(scalar);
                values.builder.emit(InstKind::Binary {dst,op,a:word.regs[0],b:rhs.regs[0]});
                values.current=Some(Value {ty:Ty::scalar(scalar),regs:vec![dst],proof,uniform:word.uniform&&rhs.uniform,literal:false,
                    constant:(step.present!=0).then(||vec![step.bits])});
            },
            WordAction::Accumulate=>values.joined=values.current.take(),
            WordAction::TakeAccumulated=>{values.current=values.joined.take();return u32::from(values.current.is_some());},
            WordAction::Zero=>values.current=Some(values.builder.constant(scalar,0)),
            WordAction::FinalComponent=>values.current=Some(values.builder.result_component(values.current.as_ref().unwrap(),0,scalar)),
            WordAction::NonzeroBytes=>return u32::from(values.input.nonzero_bytes(values.offset,scalar.size(),&values.builder.residency_path())),
            WordAction::MarkNonzero=>values.current.as_mut().unwrap().proof.mark_nonzero(0),
        }1
    }


    #[repr(C)]
    struct VariantInput {
        storage:ComponentSlice,payload:ComponentSlice,selected:ComponentSlice,
        storage_views:UsizeSlice,payload_views:UsizeSlice,selected_views:UsizeSlice,
        offset:u32,has_payload:u32,unit:u32,scalar:u32,discriminant:Bits,
    }
    #[repr(C)]
    struct VariantWord {bits:Bits,constant:u32}
    #[repr(u32)]
    enum VariantAction {InitializeBuild,Tag,StoreBuild,PayloadFacts,RetainBuild,Inactive,
        InitializeRead,StoreRead,Borrow,FinishRead,ExpectedTag,CompareTag,ZeroBuild}
    #[repr(C)]
    struct VariantStep {action:VariantAction,component:usize,other:usize,scalar:u32,offset:u32,known:u32,bits:Bits}
    #[repr(u32)]
    enum VariantMode {Build,Read,Test}
    unsafe extern "C" {
        #[link_name="bootstrap.operator_types_values::impl_variant_value"]
        fn run_variant_value(mode:VariantMode,input:VariantInput,context:*mut c_void,
            load:unsafe extern "C" fn(*mut c_void,u32,u32)->VariantWord,
            action:unsafe extern "C" fn(*mut c_void,VariantStep));
    }
    struct VariantValues<'a,'w> {
        builder:&'a mut Builder<'w>,mode:VariantMode,input:Option<&'a Value>,ty:Option<Ty>,payload:Option<Value>,output:Option<Value>,
        index:usize,offset:u32,word:Option<Value>,expected:Option<Value>,
        span:Option<Span>,origin:Option<Arc<GeneratedOrigin>>,test:Option<Result<Value>>,
    }
    unsafe extern "C" fn variant_load(context:*mut c_void,offset:u32,scalar:u32)->VariantWord {
        let values=unsafe {&mut *context.cast::<VariantValues<'_,'_>>()};let source=match values.mode {VariantMode::Build=>values.payload.as_ref().unwrap(),VariantMode::Read|VariantMode::Test=>values.input.unwrap()};
        let word=values.builder.result_word(source,offset,operators::SCALARS[scalar as usize]);
        let(bits,constant)=word.constant.as_ref().map_or((0,0),|bits|(bits[0],1));values.word=Some(word);VariantWord {bits,constant}
    }
    unsafe extern "C" fn variant_action(context:*mut c_void,step:VariantStep) {
        let values=unsafe {&mut *context.cast::<VariantValues<'_,'_>>()};
        match step.action {
            VariantAction::InitializeBuild=>{
                let ty = values.ty.take().unwrap();
                let width = ty.components.len();
                let bits = vec![0; width];
                let proof = bounds::Proof::default().with_constant_address_borrows(&ty, &bits);
                values.output = Some(Value {
                    ty, proof, literal: false, uniform: true,
                    regs: Vec::with_capacity(width), constant: Some(bits),
                });
            },
            VariantAction::Tag=>{
                let tag=values.builder.constant(operators::SCALARS[step.scalar as usize],step.bits);let output=values.output.as_mut().unwrap();
                output.regs.push(tag.regs[0]);output.proof.assign(&[0],output.ty.components.len(),bounds::Proof::capture(&tag));output.constant.as_mut().unwrap()[0]=step.bits;
            },
            VariantAction::StoreBuild=>{
                let word=values.word.take().unwrap();let output=values.output.as_mut().unwrap();output.regs.push(word.regs[0]);
                output.proof.assign(&[step.component],output.ty.components.len(),bounds::Proof::capture(&word));
                if step.known!=0 {output.constant.as_mut().unwrap()[step.component]=step.bits;}else{output.constant=None;}
            },
            VariantAction::ZeroBuild => {
                let word = values.builder.constant(operators::SCALARS[step.scalar as usize], 0);
                values.output.as_mut().unwrap().regs.push(word.regs[0]);
            }
            VariantAction::PayloadFacts=>{let payload=values.payload.take().unwrap();let output=values.output.as_mut().unwrap();output.retain_payload_nonzero(&payload,values.offset);output.uniform=payload.uniform;},
            VariantAction::RetainBuild=>{let output=values.output.as_mut().unwrap();output.proof.retain_view_borrows(&output.ty);},
            VariantAction::Inactive=>values.output.as_mut().unwrap().proof.set_view_borrow(step.component,view::Borrow::source(view::Source::Inactive)),
            VariantAction::InitializeRead=>{
                let input=values.input.unwrap();let ty=(*input.ty.variants[values.index].ty).clone();values.output=Some(Value {ty,proof:bounds::Proof::default(),regs:Vec::new(),constant:Some(Vec::new()),literal:false,uniform:input.uniform});
            },
            VariantAction::StoreRead=>{
                let word=values.word.take().unwrap();let output=values.output.as_mut().unwrap();output.regs.push(word.regs[0]);
                output.proof.assign(&[step.component],output.ty.components.len(),bounds::Proof::capture(&word));
                if step.known!=0 {output.constant.as_mut().unwrap().push(step.bits);}else{output.constant=None;}
            },
            VariantAction::Borrow=>{
                let source=match values.mode {VariantMode::Build=>values.payload.as_ref().unwrap(),VariantMode::Read|VariantMode::Test=>values.input.unwrap()};
                values.output.as_mut().unwrap().proof.set_view_borrow(step.component,source.proof.view_borrow(step.other));
            },
            VariantAction::FinishRead=>{
                let output=values.output.as_mut().unwrap();output.proof.retain_view_borrows(&output.ty);
                output.proof=values.builder.path_proof(&output.ty,std::mem::take(&mut output.proof));
            },
            VariantAction::ExpectedTag=>values.expected=Some(values.builder.constant_with_origin(operators::SCALARS[step.scalar as usize],step.bits,values.origin.clone())),
            VariantAction::CompareTag=>values.test=Some(values.builder.binary("==",values.word.take().unwrap(),values.expected.take().unwrap(),values.span.unwrap(),values.origin.take())),
        }
    }

    #[repr(C)]#[derive(Clone,Copy)]struct PatternCursor {phase:u32,index:usize}
    #[repr(C)]#[derive(Clone,Copy)]struct PatternLabel {qualified:u32,owner:usize,start:usize}
    #[repr(C)]#[derive(Clone,Copy)]struct PatternFacts {eligible:u32,owner:u32,found:u32,duplicate:u32,unit:u32,binding:u32,named:u32,present:u32,arms:usize,variants:usize}
    #[repr(u32)]enum PatternNeed {InvalidType,Arm,Owner,Find,Unknown,Select,Duplicate,Inspect,MissingBinding,UnitBinding,Coverage,Incomplete,Complete}
    #[repr(C)]struct PatternStep {cursor:PatternCursor,need:PatternNeed}
    unsafe extern "C" {
     #[link_name="bootstrap.function_body_values::impl_pattern_label"]fn pattern_label(spelling:Bytes)->PatternLabel;
     #[link_name="bootstrap.function_body_values::impl_pattern_find"]fn pattern_find(name:Bytes,variants:*const Bytes,count:usize)->usize;
     #[link_name="bootstrap.function_body_values::impl_match_binding"]fn pattern_binding(present:u32,data:*const u8,length:usize)->u32;
     #[link_name="bootstrap.function_body_values::impl_pattern_step"]fn pattern_step(cursor:PatternCursor,facts:PatternFacts)->PatternStep;
    }

    #[repr(C)]#[derive(Clone,Copy)]pub(in crate::check) struct VariantBuildFacts {pub owned:u32,pub cpu:u32,pub application:u32,pub unit:u32,pub arguments:usize,pub continuing:u32,pub present:u32}
    #[repr(u32)]pub(in crate::check) enum VariantBuildNeed {InvalidTarget,Payload,VoidArguments,PayloadArguments,Unit,Evaluate,Missing,Check,Storage,Build,Complete}
    #[repr(C)]pub(in crate::check) struct VariantBuildStep {pub cursor:crate::check::flow::LocalCursor,pub need:VariantBuildNeed}
    unsafe extern "C" {
     #[link_name="bootstrap.function_body_values::impl_variant_build_step"]pub(in crate::check) fn variant_build_step(cursor:crate::check::flow::LocalCursor,facts:VariantBuildFacts)->VariantBuildStep;
    }
}

pub(super) mod records {
    use super::*;
    impl Builder<'_> {
        pub(in crate::check) fn dataset_layout<'a>(&'a self,view:&DatasetView)->(u32,&'a Ty) {
            let mut context=DatasetLayoutContext {ty:&self.program.buffers[view.binding].ty,view};
            let offset=unsafe {dataset_layout(view.projection.len()as u64,std::ptr::from_mut(&mut context).cast(),dataset_projection_part)};
            (offset,context.ty)
        }
        fn dataset_projection<'a>(&'a self,expr:&Expr,usage:DatasetProjectionUse)->Result<(DatasetProjection,Option<DatasetView>,Option<&'a Ty>)> {
            let mut context=DatasetProjectionContext {builder:self,source:expr.source_view(),view:None,ty:None};
            let result=unsafe {dataset_projection(expr.signature_node(),usage,std::ptr::from_mut(&mut context).cast(),dataset_projection_step)};
            let span=Span {start:result.span.start as usize,end:result.span.end as usize};
            match result.kind {
                DatasetProjectionKind::BadField=>return Err(operator_error(self.scope.source(),span,8,9,"","","",0)),
                DatasetProjectionKind::BadRoot=>return Err(operator_error(self.scope.source(),span,8,10,"","","",0)),
                _=>{},
            }
            Ok((result,context.view,context.ty))
        }
        pub(in crate::check) fn dataset_reference(&self,expr:&Expr)->Result<Option<DatasetView>> {
            Ok(self.dataset_projection(expr,DatasetProjectionUse::Reference)?.1)
        }
        pub(in crate::check) fn is_dataset_reference(&self,expr:&Expr)->Result<bool> {
            Ok(matches!(self.dataset_projection(expr,DatasetProjectionUse::Presence)?.0.kind,DatasetProjectionKind::Found))
        }
        pub(in crate::check) fn dataset_element(&self,view:&DatasetView,index:Reg,writable:bool)->Place {
            let (offset,ty)=self.dataset_layout(view);
            element_at(ty,view.binding,index,offset,view.access,writable)
        }
        pub(in crate::check) fn dataset_field(&self,expr:&Expr)->Result<(usize,u32,Ty)> {
            let (result,_,ty)=self.dataset_projection(expr,DatasetProjectionUse::Field)?;
            Ok((result.binding as usize,result.offset,ty.unwrap().clone()))
        }
        #[inline(never)]
        pub(in crate::check) async fn record_expression(
            &mut self,
            name: &TypeName,
            args: &Expressions,
            span: Span,
        ) -> Result<Option<Value>> {
            let ty = unsafe { self.world.call(self.world.ty(
                name,
                self.scope.source(),
                span,
                self.scope.module(),
                self.scope.imports(),
            )).await }?;
            unsafe { self.world.call(self.record_values(ty,args.len(),span,async |builder,index,expected|
                builder.world.call(builder.expr_expected(&args.at(index),expected)).await)).await }
        }
        pub(in crate::check) async fn record_values(&mut self,ty:Ty,count:usize,span:Span,
            mut argument:impl std::ops::AsyncFnMut(&mut Self,usize,Option<&Ty>)->Result<Option<Value>>)->Result<Option<Value>> {
            let mut cursor=LexicalCursor {phase:0,flags:0,index:0,part:0};
            let mut facts=RecordConstructFacts {arguments:count as u64,held:0,fields:ty.fields.len()as u64,owns:u32::from(ty.owns_resources()),variants:u32::from(ty.has_variants()),enumeration:u32::from(ty.enumeration),matrix:u32::from(ty.matrix_shape().is_some()),c_function:u32::from(ty.is_c_function()),numeric:u32::from(ty.is_numeric()),array:u32::from(ty.array.is_some()),present:0,borrows:0,same:0};
            let mut values:Vec<Value>=Vec::new();let mut held=Vec::new();let mut released:Option<std::vec::IntoIter<String>>=None;let mut value:Option<Value>=None;
            loop {let step=unsafe {record_construct_step(cursor,RecordConstructFacts {..facts})};cursor=step.cursor;match step.need {
                RecordConstructNeed::Argument=>{
                    let expected=match step.expected {1=>ty.array.as_deref(),2=>Some(ty.fields[cursor.index as usize].2.as_ref()),_=>None};
                    value=argument(self,cursor.index as usize,expected).await?;facts.present=u32::from(value.is_some());facts.borrows=value.as_ref().map_or(0,|v|u32::from(v.ty.contains_borrows()));
                },
                RecordConstructNeed::Hold=>{held.push(self.hold_binding(Binding::Value(value.as_ref().unwrap().clone())));facts.held=held.len()as u64;},
                RecordConstructNeed::Push=>values.push(value.take().unwrap()),
                RecordConstructNeed::ReleaseBegin=>released=Some(std::mem::take(&mut held).into_iter()),
                RecordConstructNeed::Release=>{let name=released.as_mut().unwrap().next().unwrap();self.env.remove(&name);},
                RecordConstructNeed::Owned=>return Err(operator_error(self.scope.source(),span,8,11,"","","",0)),
                RecordConstructNeed::Variant=>return Err(operator_error(self.scope.source(),span,8,12,"","","",0)),
                RecordConstructNeed::BadEnum=>return Err(operator_error(self.scope.source(),span,8,13,"","","",0)),
                RecordConstructNeed::EnumValue=>{value=values.pop();facts.same=u32::from(value.as_ref().unwrap().ty==ty);},
                RecordConstructNeed::EnumType=>self.require_same(&Ty::scalar(ty.components[0].0),&value.as_ref().unwrap().ty,span)?,
                RecordConstructNeed::EnumReturn=>{let mut value=value.take().unwrap();value.ty=ty;value.literal=false;return Ok(Some(value));},
                RecordConstructNeed::Matrix|RecordConstructNeed::Numeric=>return self.construct_value(ty,values,span).map(Some),
                RecordConstructNeed::SameArray=>facts.same=u32::from(values[0].ty==ty),
                RecordConstructNeed::Single=>return Ok(values.pop()),
                RecordConstructNeed::Array=>return self.assemble(ty,values,span,AggregateKind::Array).map(Some),
                RecordConstructNeed::Record=>return self.pack_record(ty,values,span).map(Some),
                RecordConstructNeed::Empty=>return Ok(None),
            }}
        }
        pub(in crate::check) fn pack_record(&self,ty:Ty,values:Vec<Value>,span:Span)->Result<Value> {
            self.assemble(ty,values,span,AggregateKind::Record)
        }

        fn assemble(&self,ty:Ty,mut values:Vec<Value>,span:Span,kind:AggregateKind)->Result<Value> {
            let input = AggregateInput {
                arguments: values.len(),
                fields: match kind { AggregateKind::Record => ty.aggregate_len(), AggregateKind::Array => ty.values[0] as usize },
                kind,
                empty: u32::from(ty.components.is_empty()),
            };
            let mut context = AggregateContext {
                builder: self, ty: &ty, span, values: &mut values,
                proof: bounds::Proof::default(), registers: Vec::new(), constant: Some(Vec::new()), error: None,
            };
            let result = unsafe { pack_aggregate(input, std::ptr::from_mut(&mut context).cast(), aggregate_action) };
            let AggregateContext { proof, registers, constant, error, .. } = context;
            match result.status {
                AggregateStatus::BadCount => Err(operator_error(self.scope.source(), span, 8, 14, "", "", "", kind as u64)),
                AggregateStatus::BadType => Err(error.unwrap()),
                AggregateStatus::Value => Ok(Value {
                    ty, proof, regs: registers, literal: false,
                    uniform: result.flags & 1 != 0, constant: constant.filter(|_| result.flags & 2 != 0),
                }),
            }
        }
    }

    #[repr(C)]struct RecordConstructFacts {arguments:u64,held:u64,fields:u64,owns:u32,variants:u32,enumeration:u32,matrix:u32,c_function:u32,numeric:u32,array:u32,present:u32,borrows:u32,same:u32}
    #[repr(u32)]enum RecordConstructNeed {Argument,Hold,Push,ReleaseBegin,Release,Owned,Variant,BadEnum,EnumValue,EnumType,EnumReturn,Matrix,Numeric,SameArray,Single,Array,Record,Empty}
    #[repr(C)]struct RecordConstructStep {cursor:LexicalCursor,need:RecordConstructNeed,expected:u32}
    #[derive(Clone,Copy)]
    #[repr(u32)]enum AggregateKind {Record,Array}
    #[repr(C)]struct AggregateInput {arguments:usize,fields:usize,kind:AggregateKind,empty:u32}
    #[repr(C)]struct AggregateField {accepted:u32,uniform:u32,constant:u32}
    #[repr(u32)]enum AggregateStatus {Value,BadCount,BadType}
    #[repr(C)]struct AggregateResult {status:AggregateStatus,flags:u32}
    unsafe extern "C" {
        #[link_name="bootstrap.function_body_values::impl_record_construct_step"]fn record_construct_step(cursor:LexicalCursor,facts:RecordConstructFacts)->RecordConstructStep;
        #[link_name="bootstrap.function_body_values::impl_pack_aggregate"]
        fn pack_aggregate(input:AggregateInput,context:*mut std::ffi::c_void,action:unsafe extern "C" fn(*mut std::ffi::c_void,u32,usize,u32,u32)->AggregateField)->AggregateResult;
    }

    struct AggregateContext<'a,'w> {
        builder: &'a Builder<'w>,
        ty: &'a Ty,
        span: Span,
        values: &'a mut [Value],
        proof: bounds::Proof,
        registers: Vec<Reg>,
        constant: Option<Vec<Bits>>,
        error: Option<Diagnostic>,
    }

    fn move_field<T>(output: &mut Vec<T>, input: Vec<T>) {
        if output.is_empty() {
            *output = input;
        } else {
            output.extend(input);
        }
    }

    unsafe extern "C" fn aggregate_action(
        context: *mut std::ffi::c_void, is_append: u32, index: usize, flag1: u32, flag2: u32,
    ) -> AggregateField {
        let context = unsafe { &mut *context.cast::<AggregateContext<'_, '_>>() };
        if is_append == 0 {
            let expected = if flag1 == 0 { context.ty.aggregate_part(index).1 } else { context.ty.array.as_deref().unwrap() };
            let value = &context.values[index];
            context.error = context.builder.require_same(expected, &value.ty, context.span).err();
            return AggregateField {
                accepted: u32::from(context.error.is_none()),
                uniform: u32::from(value.uniform), constant: u32::from(value.constant.is_some()),
            };
        }
        let value = &mut context.values[index];
        context.proof.append(value);
        if flag1 != 0 {
            move_field(&mut context.registers, std::mem::take(&mut value.regs));
            let source = value.constant.take();
            if flag2 != 0 {
                move_field(context.constant.as_mut().unwrap(), source.unwrap());
            }
        } else {
            context.registers.extend_from_slice(&value.regs);
            if flag2 != 0 {
                context.constant.as_mut().unwrap().extend_from_slice(value.constant.as_deref().unwrap());
            }
        }
        if flag2 == 0 {
            context.constant = None;
        }
        AggregateField { accepted: 0, uniform: 0, constant: 0 }
    }

    #[repr(u32)]enum DatasetProjectionUse {Reference,Field,Presence}
    #[derive(Clone,Copy)]#[repr(u32)]enum DatasetProjectionKind {Missing,Found,BadField,BadRoot}
    #[repr(u32)]#[allow(dead_code)]enum DatasetProjectionAction {Root,Declared,Selected,Append}
    #[repr(C)]struct DatasetProjection {kind:DatasetProjectionKind,offset:u32,binding:u64,fields:u64,span:crate::syntax::wire::Span}
    #[repr(C)]struct DatasetStep {kind:DatasetProjectionKind,offset:u32,binding:u64,fields:u64,name:Bytes}
    struct DatasetProjectionContext<'a,'b,'c> {builder:&'a Builder<'b>,source:crate::syntax::SourceView<'c>,view:Option<DatasetView>,ty:Option<&'a Ty>}
    struct DatasetLayoutContext<'a,'b> {ty:&'a Ty,view:&'b DatasetView}
    pub(in crate::check) fn element_at(ty:&Ty,binding:usize,index:Reg,offset:u32,access:Access,writable:bool)->Place {
        let mut words=vec![0u32;ty.components.len()];
        let writable=unsafe {dataset_element_words(offset,ty.components.as_ptr().cast(),ty.components.len()as u64,std::mem::size_of::<(Scalar,u32)>(),std::mem::offset_of!((Scalar,u32),1),words.as_mut_ptr(),access as u32,u32::from(writable))}!=0;
        Place::Element {ty:ty.clone(),binding,index,words,writable}
    }
    unsafe extern "C" fn dataset_projection_part(context:*mut std::ffi::c_void,index:u64)->u32 {
        let context=unsafe {&mut *context.cast::<DatasetLayoutContext<'_,'_>>()};let ty=context.ty;let (_,offset,field)=&ty.fields[context.view.projection[index as usize]];
        context.ty=field;*offset
    }
    unsafe extern "C" fn dataset_projection_step(context:*mut std::ffi::c_void,action:DatasetProjectionAction,name:crate::syntax::wire::Text,index:u64,collect:u32)->DatasetStep {
        let context=unsafe {&mut *context.cast::<DatasetProjectionContext<'_,'_,'_>>()};
        let empty=||Bytes::new("");
        let missing=DatasetStep {kind:DatasetProjectionKind::Missing,offset:0,binding:0,fields:0,name:empty()};
        match action {
            DatasetProjectionAction::Root=>match context.builder.env.get(context.source.text(name)) {
                Some(Binding::Data(view))=>{let (offset,ty)=context.builder.dataset_layout(view);context.ty=Some(ty);if collect!=0 {context.view=Some(view.clone());}DatasetStep {kind:DatasetProjectionKind::Found,offset,binding:view.binding as u64,fields:ty.fields.len()as u64,name:empty()}},
                _=>missing,
            },
            DatasetProjectionAction::Declared=>{
                let (name,offset,field)=&context.ty.unwrap().fields[index as usize];
                DatasetStep {kind:DatasetProjectionKind::Found,offset:*offset,binding:0,fields:field.fields.len()as u64,name:Bytes::new(name)}
            },
            DatasetProjectionAction::Selected=>{
                let ty=context.ty.unwrap();
                match ty.field(context.source.text(name)) {Some((offset,field))=>{context.ty=Some(field);DatasetStep {kind:DatasetProjectionKind::Found,offset,binding:0,fields:field.fields.len()as u64,name:empty()}},None=>missing}
            },
            DatasetProjectionAction::Append=>{
                let ty=context.ty.unwrap();context.ty=Some(&ty.fields[index as usize].2);
                if collect!=0 {context.view.as_mut().unwrap().projection.push(index as usize);}
                missing
            },
        }
    }
    unsafe extern "C" {
        #[link_name="bootstrap.function_body_values::impl_dataset_layout"]fn dataset_layout(count:u64,context:*mut std::ffi::c_void,part:unsafe extern "C" fn(*mut std::ffi::c_void,u64)->u32)->u32;
        #[link_name="bootstrap.function_body_values::impl_dataset_projection"]fn dataset_projection(source:crate::syntax::wire::SignatureNode,usage:DatasetProjectionUse,context:*mut std::ffi::c_void,step:unsafe extern "C" fn(*mut std::ffi::c_void,DatasetProjectionAction,crate::syntax::wire::Text,u64,u32)->DatasetStep)->DatasetProjection;
        #[link_name="bootstrap.function_body_values::impl_dataset_element_words"]fn dataset_element_words(base:u32,components:*const std::ffi::c_void,count:u64,stride:usize,byte_offset:usize,output:*mut u32,access:u32,requested:u32)->u32;
    }
}
