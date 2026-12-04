//! 运算规则由B统一决定；这里借原Ty、形成原结果与诊断。
use super::*;
use std::ffi::c_void;

pub(super) use crate::codec::types::SourceMath as MathSignature;
#[repr(C)]
struct MathShape { status:u32, scalar:u32, width:usize }
#[repr(C)]
struct MathQueries {
    context:*const c_void,
    numeric:unsafe extern "C" fn(*const c_void,usize)->u32,
    scalar:unsafe extern "C" fn(*const c_void,usize)->u32,
    width:unsafe extern "C" fn(*const c_void,usize)->usize,
}
struct MathContext<'a> { values:&'a [Value] }
unsafe extern "C" fn math_numeric(context:*const c_void,index:usize)->u32 {
    let context=unsafe { &*context.cast::<MathContext<'_>>() };
    u32::from(context.values[index].ty.is_numeric())
}
unsafe extern "C" fn math_scalar(context:*const c_void,index:usize)->u32 {
    unsafe { &*context.cast::<MathContext<'_>>() }.values[index].ty.components[0].0 as u32
}
unsafe extern "C" fn math_width(context:*const c_void,index:usize)->usize {
    unsafe { &*context.cast::<MathContext<'_>>() }.values[index].regs.len()
}
impl MathContext<'_> {
    fn queries(&self)->MathQueries {
        MathQueries { context:std::ptr::from_ref(self).cast(),numeric:math_numeric,scalar:math_scalar,width:math_width }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Operand { components: u64, rows: u64, columns: u64, scalar: u32, flags: u32 }
#[repr(u32)]
#[derive(Clone, Copy)]
enum Status {
    Valid=0, Mismatch=124, NotNumeric=146, MixedNumeric=148, VectorShape=149,
    BooleanOperator=150, IntegerOperator=151, UnaryOperator=177, BinaryOperator=178,
    EnumOperator=268, VariantOperator=269,
    CFunctionOperator=1471, AddressOperator=1472, HandleOperator=1473, AggregateOperator=1474,
    MatrixRight=2371, MatrixLeft=2372, MatrixShape=2373,
}
#[repr(u32)]
#[derive(Clone, Copy)]
pub(super) enum Kind { Numeric, Identity, Handle, Elements, Product, MatrixScalar, ScalarMatrix, MatrixVector, VectorMatrix }
#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct Plan {
    status: Status, pub(super) kind: Kind, scalar: u32,
    pub(super) cast_left: u32, pub(super) cast_right: u32, comparison: u32, operation: u32,
    rows: u64, inner: u64, columns: u64, count: u64,
}
#[repr(C)]
struct Queries {
    context: *const c_void,
    same: unsafe extern "C" fn(*const c_void)->u32,
    builtin: unsafe extern "C" fn(*const c_void,u32,u32,u64)->u32,
    numeric: unsafe extern "C" fn(*const c_void,u32)->u32,
    views: unsafe extern "C" fn(*const c_void,u32)->u32,
}
struct Context<'a> { types: [&'a Ty;2] }
pub(super) const SCALARS: [Scalar;11] = [
    Scalar::F32,Scalar::U32,Scalar::I32,Scalar::Bool,Scalar::U64,Scalar::I64,
    Scalar::F64,Scalar::U8,Scalar::I8,Scalar::U16,Scalar::I16,
];
impl Operand {
    fn of(ty:&Ty)->Self {
        let matrix=ty.matrix_shape();
        Self {
            components:ty.components.len() as u64, rows:matrix.map_or(0,|shape|shape.0 as u64),
            columns:matrix.map_or(0,|shape|shape.1 as u64),
            scalar:ty.components.first().map_or(u32::MAX,|value|value.0 as u32),
            flags:u32::from(ty.is_c_function()) | (u32::from(ty.is_address())<<1)
                | (u32::from(ty.is_handle())<<2) | (u32::from(ty.has_variants())<<3)
                | (u32::from(ty.enumeration)<<4) | (u32::from(ty.array.is_some())<<5)
                | (u32::from(!ty.fields.is_empty())<<6) | (u32::from(matrix.is_some())<<7),
        }
    }
}
unsafe extern "C" fn same_type(context:*const c_void)->u32 {
    let context=unsafe { &*context.cast::<Context<'_>>() };
    u32::from(context.types[0]==context.types[1])
}
unsafe extern "C" fn builtin_type(context:*const c_void,side:u32,scalar:u32,count:u64)->u32 {
    let context=unsafe { &*context.cast::<Context<'_>>() };
    u32::from(context.types[side as usize]==&Ty::vector(SCALARS[scalar as usize],count as usize))
}
unsafe extern "C" fn numeric_type(context:*const c_void,side:u32)->u32 {
    let context=unsafe { &*context.cast::<Context<'_>>() };
    u32::from(context.types[side as usize].is_numeric())
}
unsafe extern "C" fn view_type(context:*const c_void,side:u32)->u32 {
    let context=unsafe { &*context.cast::<Context<'_>>() };
    u32::from(context.types[side as usize].contains_views())
}
impl Context<'_> {
    fn queries(&self)->Queries {
        Queries {context:std::ptr::from_ref(self).cast(),same:same_type,builtin:builtin_type,numeric:numeric_type,views:view_type}
    }
}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types::numeric"]
    fn source_numeric(a:Operand,a_literal:u32,b:Operand,b_literal:u32)->Plan;
    #[link_name="bootstrap.operator_types::binary"]
    fn source_binary(op:*const u8,length:u64,a:Operand,a_literal:u32,b:Operand,b_literal:u32,queries:Queries)->Plan;
    #[link_name="bootstrap.operator_types::unary"]
    fn source_unary(op:*const u8,length:u64,value:Operand,queries:Queries)->Plan;
}
fn finish<T>(plan:Plan,source:&Source,span:Span,op:&str,mismatch:impl FnOnce()->String,apply:impl FnOnce(Plan)->T)->Result<T> {
    let (code,message)=match plan.status {
        Status::Valid=>return Ok(apply(plan)),
        Status::Mismatch=>return source.fail(span,"B124",mismatch()),
        Status::NotNumeric=>("B146","数值一元运算需要数值类型"),
        Status::MixedNumeric=>("B148","不同数值类型必须显式转换"),
        Status::VectorShape=>("B149","向量维度不匹配"),
        Status::BooleanOperator=>("B150","bool 只支持逻辑或相等运算"),
        Status::IntegerOperator=>("B151","位运算与取余需要整数"),
        Status::UnaryOperator=>("B177","当前类型不支持该一元运算"),
        Status::BinaryOperator=>return source.fail(span,"B178",format!("未知二元运算 {op}")),
        Status::EnumOperator=>("B268","编号枚举只直接比较同类型值；数值运算先显式取得声明的整数表示"),
        Status::VariantOperator=>("B269","结果值的运算先通过 match 或 try 取得对应载荷"),
        Status::CFunctionOperator=>("B147","C函数地址只比较同签名的完整身份，不参与数值运算或次序比较"),
        Status::AddressOperator=>("B147","address只比较完整地址身份；数值运算须显式取得address_bits"),
        Status::HandleOperator=>("B147","不透明身份只支持完整身份的相等或不等比较"),
        Status::AggregateOperator=>("B147","结构体和资源视图不能作为数值进行运算"),
        Status::MatrixRight=>("B237","矩阵运算需要相容矩阵、f32 标量或匹配列数的 float 向量"),
        Status::MatrixLeft=>("B237","左侧需要 f32 标量或匹配行数的 float 向量，且只支持乘法"),
        Status::MatrixShape=>("B237","矩阵维度或运算不相容；乘法使用行列内积"),
    };
    source.fail(span,code,message)
}
pub(super) fn same(a:&Ty,b:&Ty,source:&Source,span:Span)->Result<()> {
    if a==b {Ok(())} else {source.fail(span,"B124",format!("类型不匹配：需要 {}，实际为 {}",a.name,b.name))}
}
pub(super) struct Numeric {pub scalar:Scalar,pub cast_left:bool,pub cast_right:bool}
fn numeric_result(plan:Plan)->Numeric {
    Numeric {scalar:SCALARS[plan.scalar as usize],cast_left:plan.cast_left!=0,cast_right:plan.cast_right!=0}
}
pub(super) fn numeric(a:&Ty,a_literal:bool,b:&Ty,b_literal:bool,source:&Source,span:Span)->Result<Numeric> {
    let plan=unsafe {source_numeric(Operand::of(a),u32::from(a_literal),Operand::of(b),u32::from(b_literal))};
    finish(plan,source,span,"",||format!("类型不匹配：需要 {}，实际为 {}",a.name,b.name),numeric_result)
}
pub(super) enum Binary {
    Identity,Handle,Matrix(Plan),Numeric {operands:Numeric,comparison:bool,operation:Option<BinaryOp>},
}
fn binary_plan(op:&str,a:&Ty,a_literal:bool,b:&Ty,b_literal:bool,source:&Source,span:Span)->Result<Plan> {
    let context=Context {types:[a,b]};
    let plan=unsafe {source_binary(op.as_ptr(),op.len() as u64,Operand::of(a),u32::from(a_literal),Operand::of(b),u32::from(b_literal),context.queries())};
    finish(plan,source,span,op,||format!("类型不匹配：需要 {}，实际为 {}",a.name,b.name),|plan|plan)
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
    let context=Context {types:[ty,ty]};
    let plan=unsafe {source_unary(op.as_ptr(),op.len() as u64,Operand::of(ty),context.queries())};
    finish(plan,source,span,op,||format!("类型不匹配：需要 bool，实际为 {}",ty.name),|plan|UnaryRule {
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
#[repr(u32)]
enum GeometryStatus { Valid,Arity,Same,DotType,LengthType,CrossType }
#[repr(C)]
struct GeometryOutcome { status:GeometryStatus, side:u32 }
#[repr(C)]
struct GeometryQueries {
    values:MathQueries,
    same:unsafe extern "C" fn(*const c_void)->u32,
    float3:unsafe extern "C" fn(*const c_void,usize)->u32,
}
unsafe extern "C" fn geometry_same(context:*const c_void)->u32 {
    let values=&unsafe { &*context.cast::<GeometryValues<'_,'_>>() }.args;
    u32::from(values[0].ty==values[1].ty)
}
unsafe extern "C" fn geometry_float3(context:*const c_void,side:usize)->u32 {
    let values=&unsafe { &*context.cast::<GeometryValues<'_,'_>>() }.args;
    u32::from(values[side].ty==Ty::vector(Scalar::F32,3))
}
unsafe extern "C" fn geometry_numeric(context:*const c_void,index:usize)->u32 {
    u32::from(unsafe { &*context.cast::<GeometryValues<'_,'_>>() }.args[index].ty.is_numeric())
}
unsafe extern "C" fn geometry_scalar(context:*const c_void,index:usize)->u32 {
    unsafe { &*context.cast::<GeometryValues<'_,'_>>() }.args[index].ty.components[0].0 as u32
}
unsafe extern "C" fn geometry_width(context:*const c_void,index:usize)->usize {
    unsafe { &*context.cast::<GeometryValues<'_,'_>>() }.args[index].regs.len()
}
unsafe extern "C" fn geometry_uniform(context:*const c_void,index:usize)->u32 {
    u32::from(unsafe { &*context.cast::<GeometryValues<'_,'_>>() }.args[index].uniform)
}
#[repr(u32)]
enum GeometryAction { Add,Subtract,Multiply,Divide,Sqrt }
#[repr(C)]
struct GeometryEmitter<'a,'w> {
    context:*mut GeometryValues<'a,'w>,
    copy_value:unsafe extern "C" fn(*mut GeometryValues<'a,'w>,u32,u32),
    move_value:unsafe extern "C" fn(*mut GeometryValues<'a,'w>,u32,u32),
    project_component:unsafe extern "C" fn(*mut GeometryValues<'a,'w>,u32,u32,usize),
    release_value:unsafe extern "C" fn(*mut GeometryValues<'a,'w>,u32),
    emit:unsafe extern "C" fn(*mut GeometryValues<'a,'w>,GeometryAction,u32,usize),
    output:unsafe extern "C" fn(*mut GeometryValues<'a,'w>,u32,u32),
}
#[repr(C)]
struct GeometryHost<'a,'w> {
    queries:GeometryQueries,
    emitter:GeometryEmitter<'a,'w>,
    uniform:unsafe extern "C" fn(*const c_void,usize)->u32,
    inputs:unsafe extern "C" fn(*mut GeometryValues<'a,'w>),
    cross:unsafe extern "C" fn(*mut GeometryValues<'a,'w>,usize,u32),
}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types::source_geometry"]
    fn source_geometry(bytes:*const u8,length:usize)->GeometryBuiltin;
    #[link_name="bootstrap.operator_types::geometry_value"]
    fn source_geometry_value(builtin:GeometryBuiltin,count:usize,host:GeometryHost<'_,'_>)->GeometryOutcome;
}
impl GeometryBuiltin {
    pub(super) fn recognize(name:&str)->Self { unsafe { source_geometry(name.as_ptr(),name.len()) } }
}
// B selects the live input, product and accumulator slots. Slots 5 and 6
// carry the current instruction's operands only until it consumes them.
struct GeometryValues<'a,'w> {
    builder:&'a mut Builder<'w>,args:Vec<Value>,slots:[Option<Value>;7],output:Option<Value>,
}
unsafe extern "C" fn geometry_inputs(context:*mut GeometryValues<'_,'_>) {
    let values=unsafe { &mut *context };
    let mut inputs=std::mem::take(&mut values.args).into_iter();
    values.slots[0]=inputs.next();values.slots[1]=inputs.next();
}
unsafe extern "C" fn geometry_cross(context:*mut GeometryValues<'_,'_>,width:usize,uniform:u32) {
    unsafe { &mut *context }.output=Some(Value {proof:bounds::Proof::default(),literal:false,
        ty:Ty::vector(Scalar::F32,width),regs:Vec::with_capacity(width),uniform:uniform!=0,constant:None});
}
unsafe extern "C" fn copy_geometry_value(context:*mut GeometryValues<'_,'_>,destination:u32,source:u32) {
    let values=unsafe { &mut *context };
    values.slots[destination as usize]=values.slots[source as usize].clone();
}
unsafe extern "C" fn move_geometry_value(context:*mut GeometryValues<'_,'_>,destination:u32,source:u32) {
    let values=unsafe { &mut *context };
    values.slots[destination as usize]=values.slots[source as usize].take();
}
unsafe extern "C" fn project_geometry_component(
    context:*mut GeometryValues<'_,'_>,destination:u32,source:u32,component:usize,
) {
    let values=unsafe { &mut *context };
    let input=values.slots[source as usize].as_ref().unwrap();
    let projected=values.builder.component_value(input,&Ty::scalar(Scalar::F32),&[component]);
    values.slots[destination as usize]=Some(projected);
}
unsafe extern "C" fn release_geometry_value(context:*mut GeometryValues<'_,'_>,source:u32) {
    unsafe { &mut *context }.slots[source as usize]=None;
}
unsafe extern "C" fn emit_geometry(
    context:*mut GeometryValues<'_,'_>,action:GeometryAction,destination:u32,width:usize,
) {
    let values=unsafe { &mut *context };
    let left=values.slots[5].take().unwrap();
    let (token,operation)=match action {
        GeometryAction::Add=>("+",BinaryOp::FAdd),
        GeometryAction::Subtract=>("-",BinaryOp::FSub),
        GeometryAction::Multiply=>("*",BinaryOp::FMul),
        GeometryAction::Divide=>("/",BinaryOp::FDiv),
        GeometryAction::Sqrt=>{
            values.slots[destination as usize]=Some(values.builder.lower_math(MathOp::Sqrt,vec![left],Scalar::F32,1));
            return;
        }
    };
    let right=values.slots[6].take().unwrap();
    values.slots[destination as usize]=Some(values.builder.lower_numeric_binary(
        token,Ty::vector(Scalar::F32,width),&left,&right,Scalar::F32,false,Some(operation),false,None,None,
    ));
}
unsafe extern "C" fn output_geometry(context:*mut GeometryValues<'_,'_>,slot:u32,components:u32) {
    let values=unsafe { &mut *context };
    let value=values.slots[slot as usize].take().unwrap();
    if components!=0 { values.output.as_mut().unwrap().regs.push(value.regs[0]); }
    else { values.output=Some(value); }
}
impl Builder<'_> {
    pub(super) fn geometry_value(&mut self,builtin:GeometryBuiltin,values:Vec<Value>,span:Span)->Result<Value> {
        let count=values.len();
        let mut context=GeometryValues {builder:self,args:values,slots:std::array::from_fn(|_|None),output:None};
        let pointer=std::ptr::from_mut(&mut context);
        let outcome=unsafe { source_geometry_value(builtin,count,GeometryHost {
            queries:GeometryQueries {values:MathQueries {context:pointer.cast(),numeric:geometry_numeric,
                scalar:geometry_scalar,width:geometry_width},same:geometry_same,float3:geometry_float3},
            emitter:GeometryEmitter {context:pointer,copy_value:copy_geometry_value,move_value:move_geometry_value,
                project_component:project_geometry_component,release_value:release_geometry_value,
                emit:emit_geometry,output:output_geometry},
            uniform:geometry_uniform,inputs:geometry_inputs,cross:geometry_cross,
        }) };
        match outcome.status {
            GeometryStatus::Valid=>{},
            GeometryStatus::Arity=>return context.builder.fail(span,"B153",match builtin {
                GeometryBuiltin::Dot=>"dot 需要两个向量",
                GeometryBuiltin::Cross=>"cross 需要两个 float3",
                _=>"length／normalize 需要一个向量",
            }),
            GeometryStatus::Same=>return context.builder.fail(span,"B124",format!("类型不匹配：需要 {}，实际为 {}",context.args[0].ty.name,context.args[1].ty.name)),
            GeometryStatus::DotType=>return context.builder.fail(span,"B154","dot 需要 float 向量"),
            GeometryStatus::LengthType=>return context.builder.fail(span,"B154","需要 float 向量"),
            GeometryStatus::CrossType=>return context.builder.fail(span,"B124",format!("类型不匹配：需要 {}，实际为 {}",Ty::vector(Scalar::F32,3).name,context.args[outcome.side as usize].ty.name)),
        }
        Ok(context.output.unwrap())
    }
}


#[repr(u32)]
enum ConstructFact { CFunction,Address,Handle,Variants,Enumeration,Array,Matrix,Views,Fields,Width }
#[repr(u32)]
#[derive(Clone,Copy)]
enum ConstructStatus { Valid,CFunctionTarget,CFunctionInput,AddressTarget,AddressInput,HandleTarget,HandleInput,Variants,Enumeration,Array,Matrix,Views,MatrixInput,Components,MatrixComponents }
#[repr(C)]
struct ConstructQueries {
    context:*const c_void,
    fact:unsafe extern "C" fn(*const c_void,usize,ConstructFact)->usize,
    same:unsafe extern "C" fn(*const c_void,usize)->u32,
    scalar_identity:unsafe extern "C" fn(*const c_void)->u32,
}
unsafe extern "C" fn construct_fact(context:*const c_void,index:usize,fact:ConstructFact)->usize {
    let value=&unsafe { &*context.cast::<ConstructValues<'_,'_>>() }.input.as_slice()[index];
    let ty=&value.ty;
    match fact {
        ConstructFact::CFunction=>usize::from(ty.is_c_function()),
        ConstructFact::Address=>usize::from(ty.is_address()),
        ConstructFact::Handle=>usize::from(ty.is_handle()),
        ConstructFact::Variants=>usize::from(ty.has_variants()),
        ConstructFact::Enumeration=>usize::from(ty.enumeration),
        ConstructFact::Array=>usize::from(ty.array.is_some()),
        ConstructFact::Matrix=>usize::from(ty.matrix_shape().is_some()),
        ConstructFact::Views=>usize::from(ty.contains_views()),
        ConstructFact::Fields=>usize::from(!ty.fields.is_empty()),
        ConstructFact::Width=>value.regs.len(),
    }
}
unsafe extern "C" fn construct_same(context:*const c_void,index:usize)->u32 {
    let context=unsafe { &*context.cast::<ConstructValues<'_,'_>>() };
    u32::from(context.target.as_ref().unwrap()==&context.input.as_slice()[index].ty)
}
unsafe extern "C" fn construct_scalar_identity(context:*const c_void)->u32 {
    let context=unsafe { &*context.cast::<ConstructValues<'_,'_>>() };
    u32::from(context.target.as_ref().unwrap()==&Ty::scalar(context.input.as_slice()[0].ty.components[0].0))
}
#[repr(u32)]
enum ConstructArgument { Append,ReplaceProof,Matrix,Diagonal }
#[repr(u32)]
enum ConstructComponent { Project,Diagonal,Zero }
#[repr(C)]
struct ConstructEmitter<'a,'w> {
    context:*mut ConstructValues<'a,'w>,
    argument:unsafe extern "C" fn(*mut ConstructValues<'a,'w>,u32,ConstructArgument)->usize,
    component:unsafe extern "C" fn(*mut ConstructValues<'a,'w>,ConstructComponent,usize,u32),
    splat:unsafe extern "C" fn(*mut ConstructValues<'a,'w>,usize),
}
#[repr(u32)]
enum ConstructControl { Zero,Identity,Enumeration,Begin }
#[repr(C)]
struct ConstructHost<'a,'w> {
    queries:ConstructQueries,
    emitter:ConstructEmitter<'a,'w>,
    uniform:unsafe extern "C" fn(*const c_void,usize)->u32,
    action:unsafe extern "C" fn(*mut ConstructValues<'a,'w>,ConstructControl,usize,u32),
}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types::construct_value"]
    fn source_construct_value(target:Operand,count:usize,host:ConstructHost<'_,'_>)->ConstructStatus;
}
struct ConstructValues<'a,'w> {
    builder:&'a mut Builder<'w>,target:Option<Ty>,input:std::vec::IntoIter<Value>,
    current:Option<Value>,zero:Option<Value>,output:Option<Value>,
}
unsafe extern "C" fn construct_uniform(context:*const c_void,index:usize)->u32 {
    u32::from(unsafe { &*context.cast::<ConstructValues<'_,'_>>() }.input.as_slice()[index].uniform)
}
unsafe extern "C" fn construct_action(context:*mut ConstructValues<'_,'_>,control:ConstructControl,width:usize,value:u32) {
    let values=unsafe { &mut *context };
    match control {
        ConstructControl::Zero=>values.output=Some(values.builder.constant_value(values.target.take().unwrap(),vec![0;width],None)),
        ConstructControl::Identity=>{
            let mut value=values.input.next().unwrap();value.literal=false;values.output=Some(value);
        },
        ConstructControl::Enumeration=>values.output=Some(values.builder.cast(values.input.next().unwrap(),SCALARS[value as usize])),
        ConstructControl::Begin=>values.output=Some(Value {proof:bounds::Proof::default(),literal:false,
            ty:values.target.take().unwrap(),regs:Vec::with_capacity(width),uniform:value!=0,
            constant:Some(Vec::with_capacity(width))}),
    }
}
unsafe extern "C" fn construct_argument(context:*mut ConstructValues<'_,'_>,scalar:u32,mode:ConstructArgument)->usize {
    let values=unsafe { &mut *context };
    let input=values.input.next().unwrap();
    let value=values.builder.cast(input,SCALARS[scalar as usize]);
    let width=value.regs.len();
    match mode {
        ConstructArgument::Append=>Builder::append_value(values.output.as_mut().unwrap(),value,false),
        ConstructArgument::ReplaceProof=>Builder::append_value(values.output.as_mut().unwrap(),value,true),
        ConstructArgument::Matrix=>values.current=Some(value),
        ConstructArgument::Diagonal=>{
            values.current=Some(value);values.zero=Some(values.builder.constant(Scalar::F32,0));
        },
    }
    width
}
unsafe extern "C" fn construct_component(context:*mut ConstructValues<'_,'_>,kind:ConstructComponent,index:usize,last:u32) {
    let values=unsafe { &mut *context };
    let value=match kind {
        ConstructComponent::Project=>{
            let value=Builder::matrix_component(values.current.as_ref().unwrap(),index);
            if last!=0 { values.current=None; }
            value
        },
        ConstructComponent::Diagonal=>if last!=0 {values.current.take().unwrap()}else{values.current.as_ref().unwrap().clone()},
        ConstructComponent::Zero=>if last!=0 {values.zero.take().unwrap()}else{values.zero.as_ref().unwrap().clone()},
    };
    Builder::append_value(values.output.as_mut().unwrap(),value,false);
}
unsafe extern "C" fn construct_splat(context:*mut ConstructValues<'_,'_>,width:usize) {
    let output=unsafe { &mut *context }.output.as_mut().unwrap();
    output.proof.splat(width);output.regs.resize(width,output.regs[0]);
    if let Some(bits)=&mut output.constant { bits.resize(width,bits[0]); }
}
impl Builder<'_> {
    pub(super) fn construct_value(&mut self,ty:Ty,values:Vec<Value>,span:Span)->Result<Value> {
        let target=Operand::of(&ty);let count=values.len();
        let mut context=ConstructValues {builder:self,target:Some(ty),input:values.into_iter(),current:None,zero:None,output:None};
        let pointer=std::ptr::from_mut(&mut context);
        let status=unsafe { source_construct_value(target,count,ConstructHost {
            queries:ConstructQueries {context:pointer.cast(),fact:construct_fact,same:construct_same,scalar_identity:construct_scalar_identity},
            emitter:ConstructEmitter {context:pointer,argument:construct_argument,component:construct_component,splat:construct_splat},
            uniform:construct_uniform,action:construct_action,
        }) };
        let error=match status {
            ConstructStatus::Valid=>None,
            ConstructStatus::CFunctionTarget=>Some(("B154","cfn构造只接受空值或同签名函数值；原生地址解释须显式unsafe_function")),
            ConstructStatus::CFunctionInput=>Some(("B154","C函数地址不能转换为数值或其他身份；地址解释须显式function_address")),
            ConstructStatus::AddressTarget=>Some(("B154","address构造只接受空值或同型地址；整数解释须显式unsafe_address")),
            ConstructStatus::AddressInput=>Some(("B154","address不能隐式转换为数值；位模式须显式address_bits")),
            ConstructStatus::HandleTarget=>Some(("B154","handle构造只接受空值或同类型身份；外部身份解释须显式unsafe_handle")),
            ConstructStatus::HandleInput=>Some(("B154","不透明handle不能转换为数值或公开其载荷")),
            ConstructStatus::Variants=>Some(("B269","结果值须先通过 match 或 try 取得对应载荷")),
            ConstructStatus::Enumeration=>Some(("B268","枚举值只直接取回其声明的整数表示；其他数值转换在该整数上显式进行")),
            ConstructStatus::Array=>Some(("B238","数组不能转换成数值标量／向量；先取得数组元素")),
            ConstructStatus::Matrix=>Some(("B237","矩阵不能转换成数值标量／向量；先取得行字段")),
            ConstructStatus::Views=>Some(("B185","view 不能转换成数值或重解释设备地址")),
            ConstructStatus::MatrixInput=>Some(("B237","矩阵构造接收数值分量或相同类型矩阵")),
            ConstructStatus::Components=>Some(("B157","类型构造的分量数不匹配")),
            ConstructStatus::MatrixComponents=>Some(("B157","矩阵构造需要全部行优先分量，或一个对角标量")),
        };
        if let Some((code,message))=error { return context.builder.fail(span,code,message); }
        Ok(context.output.unwrap())
    }
}


#[repr(C)]
#[derive(Clone,Copy)]
pub(super) struct BitcastSignature { present:u32,source:u32,target:u32,maximum:usize }
#[repr(u32)]
enum BitcastStatus { Valid,Arity,Type }
#[repr(C)]
struct BitcastPlan { status:BitcastStatus,source:u32,target:u32,width:usize }
unsafe extern "C" {
    #[link_name="bootstrap.operator_types::source_bitcast"]
    fn source_bitcast(bytes:*const u8,length:usize)->BitcastSignature;
    #[link_name="bootstrap.operator_types::bitcast_plan"]
    fn source_bitcast_plan(signature:BitcastSignature,count:usize,context:*const c_void,
        width:unsafe extern "C" fn(*const c_void)->usize,
        builtin:unsafe extern "C" fn(*const c_void,u32,usize)->u32)->BitcastPlan;
}
impl BitcastSignature {
    pub(super) fn recognize(name:&str)->Self { unsafe { source_bitcast(name.as_ptr(),name.len()) } }
    pub(super) fn is_present(self)->bool { self.present!=0 }
}
unsafe extern "C" fn bitcast_width(context:*const c_void)->usize {
    unsafe { &*context.cast::<MathContext<'_>>() }.values[0].regs.len()
}
unsafe extern "C" fn bitcast_builtin(context:*const c_void,scalar:u32,width:usize)->u32 {
    let value=&unsafe { &*context.cast::<MathContext<'_>>() }.values[0];
    u32::from(value.ty==Ty::vector(SCALARS[scalar as usize],width))
}
#[repr(u32)]
enum ConversionMode { Numeric,Bitcast }
#[repr(u32)]
enum ConversionSource { Type,Register }
#[repr(u32)]
enum ConversionAction { DiscardConstants,CastProof,BitcastProof,ConstantValue,CastOrigin,BitcastOrigin,Reuse,Cast,Bitcast,ConstantBitcast,BeginConstants }
#[repr(u32)]
enum ConversionOutcome { Registers,Constant }
#[repr(C)]
struct ConversionInput {
    mode:ConversionMode,target:u32,types:usize,registers:usize,
    constants:*const Bits,constant_count:usize,constant_present:u32,
}
#[repr(C)]
struct ConversionEmitter<'a,'w> {
    context:*mut ConversionValues<'a,'w>,
    source:unsafe extern "C" fn(*const ConversionValues<'a,'w>,usize,ConversionSource)->u32,
    constant:unsafe extern "C" fn(*mut ConversionValues<'a,'w>,Bits),
    action:unsafe extern "C" fn(*mut ConversionValues<'a,'w>,ConversionAction,usize)->usize,
}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types::convert_value"]
    fn source_convert_value(input:ConversionInput,emitter:ConversionEmitter<'_,'_>)->ConversionOutcome;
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
unsafe extern "C" fn conversion_source(context:*const ConversionValues<'_,'_>,index:usize,source:ConversionSource)->u32 {
    let values=unsafe { &*context };
    (match source {
        ConversionSource::Type=>values.input.ty.components[index].0,
        ConversionSource::Register=>values.builder.registers[values.input.regs[index]],
    }) as u32
}
unsafe extern "C" fn conversion_constant(context:*mut ConversionValues<'_,'_>,bits:Bits) {
    unsafe { &mut *context }.constant.as_mut().unwrap().push(bits);
}
unsafe extern "C" fn conversion_action(context:*mut ConversionValues<'_,'_>,action:ConversionAction,index:usize)->usize {
    let values=unsafe { &mut *context };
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
        ConversionAction::CastOrigin|ConversionAction::BitcastOrigin=>{
            let inst=&mut values.builder.code[values.first+index];
            let result_bits=values.output.as_ref().unwrap().constant.as_ref().unwrap()[index];
            let source=values.input.ty.components[index].0;
            let (reason,trigger)=match action {
                ConversionAction::CastOrigin=>(GenerationReason::CastConstantFold,GenerationAnchor::CastConstantFold {
                    expression:inst.source_site.clone(),source_scalar:source,target_scalar:values.target,
                    input_bits:values.input.constant.as_ref().unwrap()[index],result_bits,
                    component_index:index,component_count:values.input.regs.len(),
                }),
                _=>(GenerationReason::BitcastConstantFold,GenerationAnchor::BitcastConstantFold {
                    expression:inst.source_site.clone(),source_scalar:source,target_scalar:values.target,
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
        let fact=ConversionInput {
            mode,target:target as u32,types:input.ty.components.len(),registers:input.regs.len(),
            constants:constants.map_or(std::ptr::null(),|bits|bits.as_ptr()),
            constant_count:constants.map_or(0,|bits|bits.len()),constant_present:u32::from(constants.is_some()),
        };
        let ty=Some(Ty::vector(target,input.regs.len()));
        let mut context=ConversionValues { builder:self,input,target,ty,proof:None,constant:None,registers:Vec::new(),first:0,output:None };
        let outcome=unsafe { source_convert_value(fact,ConversionEmitter {
            context:&mut context,source:conversion_source,constant:conversion_constant,action:conversion_action,
        }) };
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
        let context=MathContext { values:&values };
        let plan=unsafe { source_bitcast_plan(signature,values.len(),std::ptr::from_ref(&context).cast(),bitcast_width,bitcast_builtin) };
        match plan.status {
            BitcastStatus::Valid=>{},
            BitcastStatus::Arity=>return self.fail(span,"B153",format!("{name} 需要一个参数")),
            BitcastStatus::Type=>return self.fail(span,"B154",format!("{name} 需要对应位宽的数值标量；32位也接受向量")),
        }
        Ok(self.convert_value(ConversionMode::Bitcast,values.into_iter().next().unwrap(),SCALARS[plan.target as usize]))
    }
}


#[repr(u32)]
#[derive(Clone,Copy,PartialEq,Eq)]
pub(super) enum MathPath { Floating,Minimum,Maximum }
#[repr(u32)]
enum MathPreparationStatus { Valid,Arity,Type }
#[repr(C)]
struct MathPreparation { status:MathPreparationStatus,path:MathPath,pair:u32 }
#[repr(u32)]
enum MathAction { IntegerProof,IntegerConstant,KnownOrigin,CompareMinimum,CompareMaximum,Select,FloatBegin,FloatInput,FloatEnd,FloatingProof,InputPreserve,ResultPreserve }
#[repr(C)]
struct MathValueFacts { width:usize,literal:u32,uniform:u32 }
#[repr(C)]
struct MathStep { action:MathAction,component:usize,left:usize,right:usize,float_preserve:u32 }
#[repr(C)]
struct MathEmitter<'a,'w> {
    context:*mut MathValues<'a,'w>,
    value:unsafe extern "C" fn(*const MathValues<'a,'w>,usize)->MathValueFacts,
    action:unsafe extern "C" fn(*mut MathValues<'a,'w>,MathStep)->usize,
}
#[repr(C)]
struct MathOutcome { constant:u32,literal:u32,uniform:u32 }
unsafe extern "C" {
    #[link_name="bootstrap.operator_types::prepare_math"]
    fn prepare_math(arity:usize,extremum:u32,count:usize,queries:MathQueries)->MathPreparation;
    #[link_name="bootstrap.operator_types::math_shape"]
    fn source_math_shape(path:MathPath,count:usize,queries:MathQueries)->MathShape;
    #[link_name="bootstrap.operator_types::expand_math"]
    fn expand_math(path:MathPath,operation:u32,count:usize,width:usize,emitter:MathEmitter<'_,'_>)->MathOutcome;
}
struct MathValues<'a,'w> {
    builder:&'a mut Builder<'w>,name:&'a str,args:Vec<Value>,operation:Option<MathOp>,scalar:Scalar,width:usize,
    ty:Option<Ty>,proof:Option<bounds::Proof>,known:Option<Vec<(Bits,IntegerKnownValueBasis)>>,
    comparison:Option<Value>,registers:Vec<Reg>,current:Vec<Reg>,pending:Option<Reg>,first:usize,output:Option<Value>,
}
unsafe extern "C" fn math_value_facts(context:*const MathValues<'_,'_>,index:usize)->MathValueFacts {
    let value=&unsafe { &*context }.args[index];
    MathValueFacts { width:value.regs.len(),literal:u32::from(value.literal),uniform:u32::from(value.uniform) }
}
unsafe extern "C" fn math_action(context:*mut MathValues<'_,'_>,step:MathStep)->usize {
    let values=unsafe { &mut *context };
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
                    expression:inst.source_site.clone(),operation:values.name.into(),scalar:values.scalar,
                    left_ranges:a.component_range_intervals(ai),right_ranges:b.component_range_intervals(bi),
                    left_constant_present:a.constant.is_some(),right_constant_present:b.constant.is_some(),
                    same_value:a.same_component(ai,b,bi),result_bits,basis,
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
            values.pending=Some(values.builder.reg(values.scalar));values.current=Vec::with_capacity(values.args.len());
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
        let context=MathContext { values:&args };
        let preparation=unsafe { prepare_math(signature.arity as usize,signature.extremum,args.len(),context.queries()) };
        match preparation.status {
            MathPreparationStatus::Valid=>{},
            MathPreparationStatus::Arity=>return self.fail(span,"B153",format!("{name} 需要 {} 个参数",signature.arity)),
            MathPreparationStatus::Type=>return self.fail(span,"B154",format!("{name} 需要相同浮点类型；f32 向量须维度相容")),
        }
        if preparation.pair!=0 {
            let b=args.pop().unwrap();let a=args.pop().unwrap();
            let (a,b)=self.numeric_operands(a,b,span)?;args.push(a);args.push(b);
        }
        let context=MathContext { values:&args };
        let shape=unsafe { source_math_shape(preparation.path,args.len(),context.queries()) };
        if shape.status!=0 { return self.fail(span,"B154",format!("{name} 需要相同浮点类型；f32 向量须维度相容")); }
        let operation=if preparation.path==MathPath::Floating {
            Some(signature.operation().ok_or_else(||Diagnostic {source:self.scope.source().clone(),span,code:"B179",message:format!("未知数学运算 {name}")})?)
        } else {None};
        Ok(self.expand_math_value(name,preparation.path,operation,args,SCALARS[shape.scalar as usize],shape.width))
    }
    pub(super) fn floating_math_value(&mut self,operation:MathOp,args:Vec<Value>,scalar:Scalar,width:usize)->Value {
        self.expand_math_value("",MathPath::Floating,Some(operation),args,scalar,width)
    }
    fn expand_math_value(&mut self,name:&str,path:MathPath,operation:Option<MathOp>,args:Vec<Value>,scalar:Scalar,width:usize)->Value {
        let count=args.len();
        let mut values=MathValues { builder:self,name,args,operation,scalar,width,ty:Some(Ty::vector(scalar,width)),proof:None,known:None,
            comparison:None,registers:Vec::new(),current:Vec::new(),pending:None,first:0,output:None };
        let outcome=unsafe { expand_math(path,operation.map_or(u32::MAX,|op|op as u32),count,width,MathEmitter {context:&mut values,value:math_value_facts,action:math_action}) };
        if outcome.constant!=0 {
            let mut value=values.output.unwrap();value.literal=outcome.literal!=0;value.uniform=outcome.uniform!=0;value
        } else { Value {proof:values.proof.unwrap(),literal:outcome.literal!=0,ty:values.ty.unwrap(),regs:values.registers,
            uniform:outcome.uniform!=0,constant:None} }
    }
}


#[repr(u32)]
enum ValueUnaryAction { BeginConstants,Proof,ConstantValue,Origin,Emit }
#[repr(u32)]
enum ValueUnaryOutcome { Registers,Constant }
#[repr(C)]
struct ValueUnaryInput { operation:u32,scalar:u32,registers:usize,constants:*const Bits,constant_count:usize,constant_present:u32 }
#[repr(C)]
struct ValueUnaryEmitter<'a,'w> {
    context:*mut UnaryValues<'a,'w>,
    constant:unsafe extern "C" fn(*mut UnaryValues<'a,'w>,Bits),
    action:unsafe extern "C" fn(*mut UnaryValues<'a,'w>,ValueUnaryAction,usize)->usize,
}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types::expand_unary_value"]
    fn expand_unary_value(input:ValueUnaryInput,emitter:ValueUnaryEmitter<'_,'_>)->ValueUnaryOutcome;
}
struct UnaryValues<'a,'w> {
    builder:&'a mut Builder<'w>,input:Option<Value>,operation:UnaryOp,scalar:Scalar,
    constant:Option<Vec<Bits>>,source_bits:Option<Vec<Bits>>,proof:Option<bounds::Proof>,
    registers:Vec<Reg>,first:usize,output:Option<Value>,
}
unsafe extern "C" fn unary_constant(context:*mut UnaryValues<'_,'_>,bits:Bits) {
    unsafe { &mut *context }.constant.as_mut().unwrap().push(bits);
}
unsafe extern "C" fn unary_action(context:*mut UnaryValues<'_,'_>,action:ValueUnaryAction,index:usize)->usize {
    let values=unsafe { &mut *context };
    match action {
        ValueUnaryAction::BeginConstants=>values.constant=Some(Vec::with_capacity(values.input.as_ref().unwrap().constant.as_ref().unwrap().len())),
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
                    expression:inst.source_site.clone(),operation:values.operation,scalar:values.scalar,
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
        let outcome=unsafe { expand_unary_value(facts,ValueUnaryEmitter {context:&mut values,constant:unary_constant,action:unary_action}) };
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
    left:BinaryWords,right:BinaryWords,divisor_count:usize,divisors_present:u32,
}
#[repr(C)]
struct ValueDivisor { constant:u32,bits:Bits }
#[repr(u32)]
#[derive(Clone,Copy)]
enum ValueBinaryAction {
    BeginConstants,DiscardConstants,ArithmeticProof,ComparisonProof,KnownComparison,FoldConstantValue,KnownConstantValue,
    ConstantOrigin,KnownOrigin,Binary,Quotient,Remainder,Negate,Zero,PreserveFloat,FinishRegisters,ObserveInteger,
}
#[repr(u32)]
enum ValueBinaryOutcome { Registers,Constant }
#[repr(C)]
struct ValueBinaryStep {action:ValueBinaryAction,component:usize,left:usize,right:usize,divisor:usize}
#[repr(C)]
struct ValueBinaryEmitter<'a,'w> {
    context:*mut BinaryValues<'a,'w>,
    divisor:unsafe extern "C" fn(*const BinaryValues<'a,'w>,usize)->ValueDivisor,
    constant:unsafe extern "C" fn(*mut BinaryValues<'a,'w>,Bits),
    action:unsafe extern "C" fn(*mut BinaryValues<'a,'w>,ValueBinaryStep)->usize,
}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types::expand_binary_value"]
    fn expand_binary_value(input:ValueBinaryInput,emitter:ValueBinaryEmitter<'_,'_>)->ValueBinaryOutcome;
}
struct BinaryValues<'a,'w> {
    builder:&'a mut Builder<'w>,name:&'a str,left:&'a Value,right:&'a Value,scalar:Scalar,
    comparison:bool,operation:Option<BinaryOp>,literal:bool,ty:Option<Ty>,
    divisors:Option<Vec<IntegerDivisor>>,generated_origin:Option<Arc<GeneratedOrigin>>,
    proof:Option<bounds::Proof>,known:Option<Vec<(Bits,[bool;2])>>,constant:Option<Vec<Bits>>,
    registers:Vec<Reg>,first:usize,origin_operation:Option<Arc<str>>,output:Option<Value>,
}
unsafe extern "C" fn binary_divisor(context:*const BinaryValues<'_,'_>,index:usize)->ValueDivisor {
    let values=unsafe { &*context };
    match &values.divisors.as_ref().unwrap()[index] {
        IntegerDivisor::Constant(divisor)=>ValueDivisor {constant:1,bits:divisor.get()},
        IntegerDivisor::Value(register)=>ValueDivisor {constant:0,bits:*register as Bits},
    }
}
unsafe extern "C" fn binary_constant(context:*mut BinaryValues<'_,'_>,bits:Bits) {
    unsafe { &mut *context }.constant.as_mut().unwrap().push(bits);
}
unsafe extern "C" fn binary_action(context:*mut BinaryValues<'_,'_>,step:ValueBinaryStep)->usize {
    let values=unsafe { &mut *context };
    let a=values.left;let b=values.right;let scalar=values.scalar;
    match step.action {
        ValueBinaryAction::BeginConstants=>values.constant=Some(Vec::with_capacity(values.ty.as_ref().unwrap().components.len())),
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
            value.literal=values.literal;value.proof=values.proof.take().unwrap();values.output=Some(value);values.origin_operation=Some(values.name.into());
            return values.builder.code.len()-values.first;
        },
        ValueBinaryAction::ConstantOrigin=>{
            let value=values.output.as_ref().unwrap();
            let left=a.constant.as_ref().unwrap();let right=b.constant.as_ref().unwrap();
            let inst=&mut values.builder.code[values.first+step.component];
            inst.generated_origin=Some(Arc::new(GeneratedOrigin {
                reason:GenerationReason::BinaryConstantFold,
                trigger:Some(GenerationAnchor::BinaryConstantFold {
                    expression:inst.source_site.clone(),operation:values.origin_operation.as_ref().unwrap().clone(),scalar,
                    result_scalar:value.ty.components[step.component].0,left_bits:left[step.left],right_bits:right[step.right],
                    result_bits:value.constant.as_ref().unwrap()[step.component],
                    left_component_index:step.left,left_component_count:left.len(),right_component_index:step.right,right_component_count:right.len(),
                    component_index:step.component,component_count:value.regs.len(),retained:inst.generated_origin.clone(),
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
                    expression:inst.source_site.clone(),operation:values.origin_operation.as_ref().unwrap().clone(),scalar,
                    left_ranges:numeric.then(||a.component_range_intervals(step.left)),right_ranges:numeric.then(||b.component_range_intervals(step.right)),
                    left_constant_present:a.constant.is_some(),right_constant_present:b.constant.is_some(),same_value:a.same_component(step.left,b,step.right),
                    result_bits,false_possible,true_possible,left_component_index:step.left,left_component_count:a.regs.len(),
                    right_component_index:step.right,right_component_count:b.regs.len(),component_index:step.component,
                    component_count:values.output.as_ref().unwrap().regs.len(),retained:inst.generated_origin.clone(),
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
            divisor_count:divisors.as_ref().map_or(0,|divisors|divisors.len()),divisors_present:u32::from(divisors.is_some())};
        let mut values=BinaryValues {builder:self,name,left:a,right:b,scalar,comparison,operation,literal,ty:Some(ty),divisors,generated_origin,
            proof:None,known:None,constant:None,registers:Vec::new(),first:0,origin_operation:None,output:None};
        unsafe {expand_binary_value(input,ValueBinaryEmitter {context:&mut values,divisor:binary_divisor,
            constant:binary_constant,action:binary_action})};
        values.output.unwrap()
    }
}


#[repr(u32)]
enum SourceBinaryAction {
    Identity,Handle,HandleLeft,HandleRight,DifferenceWithZero,Matrix,CastLeft,CastRight,
    IntegerDivisors,PendingDivisors,DeferredDivisors,MissingDivisors,Numeric,
}
#[repr(u32)]
enum SourceBinaryToken {Original,Xor,Or}
#[repr(C)]
struct SourceBinaryInput {plan:Plan,division:u32,left_literal:u32,right_literal:u32}
#[repr(C)]
struct SourceBinaryEmitter<'a,'w> {
    context:*mut SourceBinaryValues<'a,'w>,
    action:unsafe extern "C" fn(*mut SourceBinaryValues<'a,'w>,SourceBinaryAction,u32)->u32,
    reenter:unsafe extern "C" fn(*mut SourceBinaryValues<'a,'w>,SourceBinaryToken)->u32,
}
unsafe extern "C" {
    #[link_name="bootstrap.operator_types::lower_source_binary"]
    fn lower_source_binary(input:SourceBinaryInput,emitter:SourceBinaryEmitter<'_,'_>)->u32;
}
struct SourceBinaryValues<'a,'w> {
    builder:&'a mut Builder<'w>,name:&'a str,span:Span,plan:Plan,left:Option<Value>,right:Option<Value>,
    origin:Option<Arc<GeneratedOrigin>>,divisors:Option<Vec<IntegerDivisor>>,path:Option<bounds::Clause>,result:Option<Result<Value>>,
}
unsafe extern "C" fn source_binary_reenter(context:*mut SourceBinaryValues<'_,'_>,token:SourceBinaryToken)->u32 {
    let values=unsafe {&mut *context};
    let name=match token {SourceBinaryToken::Original=>values.name,SourceBinaryToken::Xor=>"^",SourceBinaryToken::Or=>"|"};
    let result=values.builder.binary(name,values.left.take().unwrap(),values.right.take().unwrap(),values.span,values.origin.clone());
    let ok=u32::from(result.is_ok());values.result=Some(result);ok
}
unsafe extern "C" fn source_binary_action(context:*mut SourceBinaryValues<'_,'_>,action:SourceBinaryAction,argument:u32)->u32 {
    let values=unsafe {&mut *context};let plan=values.plan;
    match action {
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
            values.result=Some(values.builder.fail(values.span,"B152",bounds::INTEGER_DIVISOR_MESSAGE));return 0;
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
        unsafe {lower_source_binary(input,SourceBinaryEmitter {context:&mut values,action:source_binary_action,reenter:source_binary_reenter})};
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
    enum Fact { Shape, Numeric, Integer }

    #[allow(dead_code)] // Produced by bootstrap.operator_types.
    #[repr(u32)]
    enum OutputShape { U32, Bool, PredicateU32, PredicateBool, Operand, BadShape, BadBits }

    #[allow(dead_code)] // Produced by bootstrap.operator_types.
    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum Input { None, Operand, Pair, BadTarget, BadArity }

    unsafe extern "C" {
        #[link_name="bootstrap.operator_types::source_subgroup_name"]
        fn source_subgroup_name(bytes: *const u8, length: usize) -> Builtin;
        #[link_name="bootstrap.operator_types::subgroup_input"]
        fn subgroup_input(builtin: Builtin, count: usize, gpu: u32) -> Input;
        #[link_name="bootstrap.operator_types::subgroup_result"]
        fn subgroup_result(rule: u32, ty: *const Ty, fact: unsafe extern "C" fn(*const Ty, Fact) -> u32) -> OutputShape;
        #[link_name="bootstrap.operator_types::subgroup_emit"]
        fn subgroup_emit(operands: *const Reg, count: usize, context: *mut c_void,
            emit: unsafe extern "C" fn(*mut c_void, usize, Reg, u32));
    }

    unsafe extern "C" fn subgroup_fact(ty: *const Ty, fact: Fact) -> u32 {
        let ty = unsafe { &*ty };
        u32::from(match fact {
            Fact::Shape => !ty.components.is_empty() && ty.fields.is_empty() && ty.view.is_none() && ty.array.is_none(),
            Fact::Numeric => ty.is_numeric(),
            Fact::Integer => ty.components[0].0.is_integer(),
        })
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
            dst, op: out.operation, value: (has_input != 0).then_some(input), argument: out.lane,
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
                    Input::BadTarget => return self.fail(span, "B195", "subgroup 协作需要显式 on gpu，不能作为 CPU／通用 compute 语义"),
                    Input::BadArity => return self.fail(span, "B196", "subgroup 操作参数数量不符"),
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
                let input_ty = value.as_ref().map_or(std::ptr::null(), |v| std::ptr::from_ref(&v.ty));
                let shape = subgroup_result(builtin.rule, input_ty, subgroup_fact);
                let fixed = match shape {
                    OutputShape::U32 | OutputShape::PredicateU32 => Some(Ty::scalar(Scalar::U32)),
                    OutputShape::Bool | OutputShape::PredicateBool => Some(Ty::scalar(Scalar::Bool)),
                    OutputShape::Operand => None,
                    OutputShape::BadShape => return self.fail(span, "B197", "subgroup 数值协作需要数值标量／向量，广播与 shuffle 也支持 bool；不能传记录或资源 view"),
                    OutputShape::BadBits => return self.fail(span, "B197", "subgroup 按位协作只接受整数标量或向量"),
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
    enum Arity { Valid, Store, Other }

    #[allow(dead_code)]
    #[repr(u32)]
    enum Inputs { Load, Store, Update, Compare }

    #[repr(C)]
    struct OperationPlan {
        arity: Arity,
        inputs: Inputs,
        proof_value: u32,
        result: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.operator_types::source_atomic_name"]
        fn source_atomic_name(bytes: *const u8, length: usize, statement: u32) -> AtomicBuiltin;
        #[link_name = "bootstrap.operator_types::atomic_target"]
        fn atomic_target(kind: u32, access: u32, indexed: u32) -> TargetPlan;
        #[link_name = "bootstrap.operator_types::atomic_scalar_supported"]
        fn atomic_scalar_supported(scalar: u32) -> u32;
        #[link_name = "bootstrap.function_body::atomic_argument_order"]
        fn argument_order(source: crate::syntax::wire::StorageView, arguments: crate::syntax::wire::Slice, index: usize) -> AtomicOrder;
        #[link_name = "bootstrap.operator_types::atomic_order_allowed"]
        fn order_allowed(kind: AtomicSourceKind, order: u32, failure: u32) -> u32;
        #[link_name = "bootstrap.operator_types::atomic_operation_plan"]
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
            if atomic_type(ty).is_some() {
                Ok(())
            } else {
                self.fail(span, "B215", "原子位置只支持 u32/i32/u64/i64 标量")
            }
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
            if self.atomic_storage(&place) {
                Ok(Some(place))
            } else {
                self.fail(span, "B214", "原子借用需要显式 atomic dataset／tile 字段或已有原子参数")
            }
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
                return self.fail(span, "B214", "原子借用需要显式 atomic dataset／tile 字段或已有原子参数");
            }
            let Some(scalar) = atomic_type(place.ty()) else {
                return self.fail(span, "B215", "原子目标只支持 u32/i32/u64/i64 标量字段");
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
                    self.fail(args.at(index).span(), "B216", "原子内存序需要显式 relaxed、acquire、release 或 acq_rel"),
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
                    return self.fail(args.at(order_index).span(), "B216", "atomic_store 的内存序只能是 relaxed 或 release");
                }
                return Ok(Some(AtomicOperands {
                    order, operation: AtomicOp::Store(value.regs[0]), written: Some(value),
                }));
            }
            let order = self.atomic_order(args, order_index)?;
            if matches!(plan.inputs, Inputs::Load) {
                if unsafe { order_allowed(builtin.kind, order as u32, 0) } == 0 {
                    return self.fail(args.at(order_index).span(), "B216", "atomic_load 的内存序只能是 relaxed 或 acquire");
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
                    return self.fail(args.at(4).span(), "B216", "比较交换失败序不得带 release，也不得强于成功序");
                }
                let operation = AtomicOp::CompareExchange { expected: register, desired: desired.regs[0], failure };
                return Ok(Some(AtomicOperands { order, operation, written: Some(desired) }));
            }

            let operation = match builtin.kind {
                AtomicSourceKind::Unknown | AtomicSourceKind::Load | AtomicSourceKind::Store | AtomicSourceKind::CompareExchange =>
                    return self.fail(span, "B158", format!("未知原子操作 {name}")),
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
            match plan.arity {
                Arity::Valid => {}
                Arity::Store => return self.fail(span, "B217", "atomic_store(目标, 值, 内存序) 需要三个参数"),
                Arity::Other => return self.fail(span, "B217",
                    format!("{name} 需要 {} 个参数，最后显式提供内存序；比较交换提供成功与失败两种序", builtin.arity)),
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
                    result, scalar, target, word, offset, op: operands.operation, order: operands.order,
                }));
            }

            Ok(result.map(|register| Value {
                proof: bounds::Proof::default(), literal: false, ty: Ty::scalar(scalar),
                regs: vec![register], uniform: false, constant: None,
            }))
        }
    }
}
