//! 纹理参数保留原图像身份、绑定类别与 texel 格式。
use super::*;
use crate::ast::TextureType;
#[derive(Clone)]
pub(super) struct TextureReference {
    pub source: TextureSource,
    pub uniform: bool,
}
impl TextureReference {
    pub fn binding(binding: usize) -> Self {
        Self {
            source: TextureSource {
                binding,
                element: None,
                parameter: None,
            },
            uniform: true,
        }
    }
    pub fn shape(&self, program: &Program) -> Option<u32> {
        if self.source.element.is_some() {
            None
        } else {
            program.textures[self.source.binding].count
        }
    }
}
#[derive(Default)]
#[repr(C)]
struct TextureParameterType { dimensions: u32, format: u32, array: u32 }

#[repr(C)]
struct TextureResourceType { dimensions: u32, format: u32, count: u32, access: Access }

#[allow(dead_code)] // Produced by B.
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum TextureBorrow { Access, Mismatch, Match, Length }

#[allow(dead_code)] // Produced by B.
#[repr(u32)]
enum TextureLength { Empty, Match, Mismatch }

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::texture_borrow"]
    fn texture_borrow(access: Access, parameter: TextureParameterType, resource: TextureResourceType) -> TextureBorrow;

    #[link_name = "bootstrap.function_inputs::texture_length"]
    fn texture_length(declared: u32, actual: u32, compare: u32) -> TextureLength;
}

// Zero means an unspecified format. Actual encoded formats start at zero.
fn wire_format(format: Option<TextureFormat>) -> u32 {
    format.map_or(0, |format| format as u32 + 1)
}

async fn array_length(
    world: &World,
    length: crate::ast::BorrowedShape<'_>,
    context: (&Source, &str, &crate::names::Imports),
    span: Span,
    actual: Option<u32>,
) -> Result<Option<u32>> {
    let (source, module, imports) = context;
    let count = unsafe {
        world.call(constant::borrowed_shape(world, Some(length), source, span, module, imports)).await
    }?.unwrap();
    match unsafe { texture_length(count, actual.unwrap_or(0), u32::from(actual.is_some())) } {
        TextureLength::Empty => source.fail(span, "B239", "纹理资源数组长度必须为正"),
        TextureLength::Match => Ok(Some(count)),
        TextureLength::Mismatch => Ok(None),
    }
}

pub(super) async fn shape(
    world: &World,
    texture: TextureType<'_>,
    context: (&Source,&str,&crate::names::Imports),
    span: Span,
) -> Result<Option<u32>> {
    let Some(length) = texture.length else { return Ok(None); };
    unsafe { world.call(array_length(world, length, context, span, None)).await }
}

pub(super) async fn binding(
    world: &World,
    param: &Param,
    texture: TextureType<'_>,
    target: Target,
    context: (&Source, &str, &crate::names::Imports),
) -> Result<TextureBinding> {
    let kind = match (param.access, texture.dimension, target) {
        (Access::Read, TextureDimension::D2, _) => TextureBindingKind::Sampled2D,
        (Access::Read, TextureDimension::D3, _) => TextureBindingKind::Sampled3D,
        (Access::Write, TextureDimension::D2, Target::Gpu) if texture.format.is_some() && texture.length.is_none() => {
            TextureBindingKind::Storage2D
        }
        _ => return context.0.fail(param.span, "B239",
            "纹理需要 read 权限，GPU 的 write 纹理需要明确格式的单张 texture2d"),
    };
    Ok(TextureBinding {
        name: param.name.clone(),
        count: unsafe { world.call(shape(world, texture, context, param.span)).await }?,
        kind,
        format: texture.format,
    })
}

async fn borrow_match(
    world: &World,
    param: &Param,
    binding: &TextureBinding,
    count: Option<u32>,
    context: (&Source, &str, &crate::names::Imports),
) -> Result<TextureBorrow> {
    let texture = param.ty.texture_type();
    let parameter = texture.map_or_else(TextureParameterType::default, |texture| TextureParameterType {
        dimensions: texture.dimension.components() as u32,
        format: wire_format(texture.format),
        array: u32::from(texture.length.is_some()),
    });
    let resource = TextureResourceType {
        dimensions: binding.dimension().components() as u32,
        format: wire_format(binding.format),
        count: count.unwrap_or(0),
        access: match binding.kind {
            TextureBindingKind::Sampled2D | TextureBindingKind::Sampled3D => Access::Read,
            TextureBindingKind::Storage2D => Access::Write,
        },
    };
    match unsafe { texture_borrow(param.access, parameter, resource) } {
        TextureBorrow::Length => {
            let length = texture.unwrap().length.unwrap();
            let matched = unsafe { world.call(array_length(world, length, context, param.span, Some(count.unwrap_or(0)))).await }?;
            Ok(if matched.is_some() { TextureBorrow::Match } else { TextureBorrow::Mismatch })
        }
        result => Ok(result),
    }
}

pub(super) async fn compatible(
    world: &World,
    param: &Param,
    binding: &TextureBinding,
    count: Option<u32>,
    context: (&Source, &str, &crate::names::Imports),
) -> Result<bool> {
    Ok(unsafe { world.call(borrow_match(world, param, binding, count, context)).await }? == TextureBorrow::Match)
}

impl Builder<'_> {
    pub(super) async fn texture_parameter(&self, param: &Param, resource: &TextureReference, context:(&Source,&str,&crate::names::Imports), span: Span) -> Result<()> {
        let binding = &self.program.textures[resource.source.binding];
        match unsafe { self.world.call(borrow_match(self.world, param, binding, resource.shape(self.program), context)).await }? {
            TextureBorrow::Match => Ok(()),
            TextureBorrow::Access => self.fail(span, "B239", "纹理借用必须使用实际资源的访问权限"),
            TextureBorrow::Mismatch => self.fail(span, "B239", "纹理维度、格式或资源数组形状与借用参数不一致"),
            TextureBorrow::Length => unreachable!(),
        }
    }
    pub(super) async fn texture_argument(&mut self, expr: &Expr) -> Result<Option<TextureReference>> {
        let source=expr.source_view();let signature=expr.signature_node();
        let mut cursor=LexicalCursor{phase:0,flags:0,index:0,part:0};let mut facts=TextureArgumentFacts{present:0,array:0,bounded:0};
        let mut resource=None;let mut count=None;let mut value=None;
        loop{let step=unsafe{texture_argument_step(cursor,signature,TextureArgumentFacts{..facts})};cursor=step.cursor;match step.need{
            TextureArgumentNeed::Binding=>{resource=match self.env.get(source.text(step.name)){Some(Binding::Texture(resource))=>Some(resource.clone()),_=>None};facts.present=u32::from(resource.is_some());},
            TextureArgumentNeed::Resource=>return Ok(resource.take()),
            TextureArgumentNeed::Base=>{let base=expr.child(cursor.part);resource=unsafe{self.world.call(self.texture_argument(&base)).await}?;facts.present=u32::from(resource.is_some());},
            TextureArgumentNeed::Shape=>{count=resource.as_ref().unwrap().shape(self.program);facts.array=u32::from(count.is_some());},
            TextureArgumentNeed::BadShape=>return self.fail(expr.child::<crate::syntax::wire::ExprNode>(cursor.part).span(),"B239","纹理下标需要资源数组"),
            TextureArgumentNeed::Index=>{let index=expr.child(cursor.index);value=unsafe{self.world.call(self.expr(&index)).await}?;facts.present=u32::from(value.is_some());},
            TextureArgumentNeed::IndexType=>self.require_same(&Ty::scalar(Scalar::U32),&value.as_ref().unwrap().ty,expr.child::<crate::syntax::wire::ExprNode>(cursor.index).span())?,
            TextureArgumentNeed::Bounds=>facts.bounded=u32::from(self.index_in(value.as_ref().unwrap(),IndexDomain::Fixed(count.unwrap()),count.unwrap(),None)),
            TextureArgumentNeed::BadBounds=>return self.fail(expr.child::<crate::syntax::wire::ExprNode>(cursor.index).span(),"B137","纹理下标有效性无法静态证明；使用数组 length 或有界条件"),
            TextureArgumentNeed::Select=>{let mut resource=resource.take().unwrap();let value=value.take().unwrap();resource.source.element=Some(value.regs[0]);resource.uniform=value.uniform;return Ok(Some(resource));},
            TextureArgumentNeed::Empty=>return Ok(None),
            TextureArgumentNeed::BadArguments=>return self.fail(expr.span(),"B239","unsafe_read(纹理数组, u32 下标) 需要两个参数"),
            TextureArgumentNeed::BadSource=>return self.fail(expr.span(),"B239","需要已有的 texture2d／texture3d 资源名称"),
        }}
    }
    pub(super) async fn texture_store(&mut self, args: &Expressions, span: Span) -> Result<()> {
        if self.program.target != Target::Gpu || self.in_function {
            return self.fail(span, "B239", "texture_store 只能在 GPU program 的 parallel 内使用");
        }
        if args.len() != 2 {
            return self.fail(span, "B239", "texture_store(write texture2d, float4) 需要两个参数");
        }
        let target = args.at(0);
        let Some(texture) = (unsafe { self.world.call(self.texture_argument(&target)).await })? else {
            return Ok(());
        };
        let binding = texture.source.binding;
        if !self.program.textures[binding].writable() {
            return self.fail(target.span(), "B239", "texture_store 需要 write texture2d");
        }

        let source = args.at(1);
        let ty = Ty::vector(Scalar::F32, 4);
        let Some(value) = (unsafe { self.world.call(self.expr_expected(&source, Some(&ty))).await })? else {
            return Ok(());
        };
        self.require_same(&ty, &value.ty, source.span())?;

        let ordinal = self.program.textures[..binding].iter().filter(|texture| texture.writable()).count() as u32;
        let offset = self.program.texture_row_width_start() + 4 * ordinal;
        let row_width = self.reg(Scalar::U32);
        self.emit(InstKind::Uniform(row_width, offset));
        let x = self.reg(Scalar::U32);
        let y = self.reg(Scalar::U32);
        self.emit(InstKind::IntegerDivide {
            result: IntegerDivisionResult::Both { quotient: y, remainder: x },
            src: self.global_index,
            divisor: IntegerDivisor::Value(row_width),
        });
        self.emit(InstKind::TextureStore {
            texture: texture.source,
            coordinate: [x, y],
            value: std::array::from_fn(|component| value.regs[component]),
        });
        Ok(())
    }

    pub(super) async fn texture_sample(&mut self, args: &Expressions, span: Span) -> Result<Option<Value>> {
        let mut cursor=SourceValueCursor{phase:0};let mut facts=TextureSampleFacts{count:args.len()as u64,present:0,array:0,texture_uniform:0,coordinate_uniform:0,lod_uniform:0};
        let mut texture=None;let mut coordinate=None;let mut lod=None;let mut binding=None;let mut proof=None;let mut result:Option<[Reg;4]>=None;
        loop{let step=unsafe{texture_sample_step(cursor,TextureSampleFacts{..facts})};cursor=step.cursor;match step.need{
            TextureSampleNeed::BadArguments=>return self.fail(span,"B239","texture_sample(texture, float2／float3 坐标, f32 lod) 需要三个参数"),
            TextureSampleNeed::Texture=>{texture=unsafe{self.world.call(self.texture_argument(&args.at(0))).await}?;facts.present=u32::from(texture.is_some());},
            TextureSampleNeed::Shape=>{let texture=texture.as_ref().unwrap();facts.array=u32::from(texture.shape(self.program).is_some());facts.texture_uniform=u32::from(texture.uniform);},
            TextureSampleNeed::BadArray=>return self.fail(args.at(0).span(),"B239","采样需要单张纹理；用下标选择资源数组元素"),
            TextureSampleNeed::Coordinate=>{coordinate=unsafe{self.world.call(self.expr(&args.at(1))).await}?;facts.present=u32::from(coordinate.is_some());facts.coordinate_uniform=coordinate.as_ref().map_or(0,|value|u32::from(value.uniform));},
            TextureSampleNeed::Lod=>{lod=unsafe{self.world.call(self.expr(&args.at(2))).await}?;facts.present=u32::from(lod.is_some());facts.lod_uniform=lod.as_ref().map_or(0,|value|u32::from(value.uniform));},
            TextureSampleNeed::Binding => {
                let binding_index = texture.as_ref().unwrap().source.binding;
                let actual = &self.program.textures[binding_index];
                if actual.kind == TextureBindingKind::Storage2D {
                    return self.fail(args.at(0).span(), "B239", "texture_sample 需要 read 纹理");
                }
                binding = Some((actual.dimension(), actual.format));
            },
            TextureSampleNeed::CoordinateType=>self.require_same(&Ty::vector(Scalar::F32,binding.unwrap().0.components()),&coordinate.as_ref().unwrap().ty,args.at(1).span())?,
            TextureSampleNeed::LodType=>self.require_same(&Ty::scalar(Scalar::F32),&lod.as_ref().unwrap().ty,args.at(2).span())?,
            TextureSampleNeed::Proof=>proof=Some(bounds::Proof::texture_sample(binding.unwrap().1,coordinate.as_ref().unwrap(),lod.as_ref().unwrap())),
            TextureSampleNeed::Registers=>result=Some(std::array::from_fn(|_|self.reg(Scalar::F32))),
            TextureSampleNeed::Emit=>self.emit(InstKind::TextureSample{result:result.unwrap(),texture:texture.as_ref().unwrap().source,coordinate:coordinate.take().unwrap().regs,lod:lod.as_ref().unwrap().regs[0]}),
            TextureSampleNeed::Value=>return Ok(Some(Value{proof:proof.take().unwrap(),literal:false,ty:Ty::vector(Scalar::F32,4),regs:result.unwrap().to_vec(),uniform:step.uniform!=0,constant:None})),
            TextureSampleNeed::Empty=>return Ok(None),
        }}
    }
}

#[repr(C)]struct TextureArgumentFacts{present:u32,array:u32,bounded:u32}
#[repr(u32)]enum TextureArgumentNeed{Binding,Resource,Base,Shape,BadShape,Index,IndexType,Bounds,BadBounds,Select,Empty,BadArguments,BadSource}
#[repr(C)]struct TextureArgumentStep{cursor:LexicalCursor,need:TextureArgumentNeed,name:crate::syntax::wire::Text}
#[repr(C)]struct TextureSampleFacts{count:u64,present:u32,array:u32,texture_uniform:u32,coordinate_uniform:u32,lod_uniform:u32}
#[repr(u32)]enum TextureSampleNeed{BadArguments,Texture,Shape,BadArray,Coordinate,Lod,Binding,CoordinateType,LodType,Proof,Registers,Emit,Value,Empty}
#[repr(C)]struct TextureSampleStep{cursor:SourceValueCursor,need:TextureSampleNeed,uniform:u32}
unsafe extern "C"{
 #[link_name="bootstrap.function_body::texture_argument_step"]fn texture_argument_step(cursor:LexicalCursor,source:crate::syntax::wire::SignatureNode,facts:TextureArgumentFacts)->TextureArgumentStep;
 #[link_name="bootstrap.function_body::texture_sample_step"]fn texture_sample_step(cursor:SourceValueCursor,facts:TextureSampleFacts)->TextureSampleStep;
}
