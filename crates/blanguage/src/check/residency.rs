//! 资源位置属于函数的静态访问合同；逻辑输入路径不成为运行期状态。
use super::*;
pub(super) use crate::codec::contracts::resources::{Input, OutputKind, Part};
use crate::codec::contracts::resources::{Requirements, TargetRequirements, residency as wire};

pub(super) type Output = wire::Output<bounds::Proof>;
pub(super) type Origin = wire::Origin<Output>;
pub(super) type Residency = wire::Residency<Output>;
pub(super) type Arguments = wire::Arguments<bounds::Proof>;
pub(super) type SharedArguments = wire::SharedArguments<bounds::Proof>;
pub(super) type Call = wire::Call<bounds::Proof>;
pub(super) type Contract = wire::Contract<bounds::Proof>;
use returns::Returned;
use std::{borrow::Cow, ffi::c_void, ptr, rc::Rc, sync::Arc};

impl Part {
    fn from_binding(index: bounds::Selector, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        if let bounds::Selector::Direct(bounds::Operand::Value(id)) = index
            && let Some(proof) = bindings.get(&id)
        {
            if let Some((value, _)) = proof.known_integer_component(Scalar::U32, 0) {
                return Self::Selected(Some(bounds::Selector::Direct(bounds::Operand::Constant(Scalar::U32, value))));
            }
            if matches!(id, ValueIdentity::ElementIndex(_))
                && let Some(index) = proof.domains(0).iter().find_map(|domain| match *domain {
                    IndexDomain::Computed(expression) => expression.selector(),
                    _ => None,
                })
            {
                return Self::Selected(Some(index));
            }
        }
        Self::Selected(index.at_call(bindings))
    }

    fn at_call(&self, bindings: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        match self {
            Self::Selected(Some(index)) => Self::from_binding(*index, bindings),
            other => other.clone(),
        }
    }

    fn output_bound(&self, bindings: &bounds::OutputBindings) -> Self {
        match self {
            Self::Selected(index) => Self::Selected(index.and_then(|index|
                index.map(|id| Some(bindings.get(&id).copied().unwrap_or(id))))),
            other => other.clone(),
        }
    }

    fn element_indices(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        match self {
            Self::Selected(Some(index)) if index.identity().is_some_and(|id| indices.contains_key(&id)) =>
                Self::from_binding(*index, indices),
            other => other.clone(),
        }
    }
}

#[repr(u32)]
enum InputPathMode { Family, Model, FamilyModel, ScopedModel }

#[repr(C)]
struct InputPath {
    parts: *const c_void,
    count: usize,
    stride: usize,
}

impl InputPath {
    fn borrow(fields: &[Part]) -> Self {
        Self { parts: fields.as_ptr().cast(), count: fields.len(), stride: std::mem::size_of::<Part>() }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::residency_input_depth"]
    fn input_depth(path: InputPath) -> usize;
    #[link_name = "bootstrap.residency_analysis::project_residency_input"]
    fn project_input_path(path: InputPath, mode: InputPathMode, base: usize, output: *mut c_void,
        emit_model: unsafe extern "C" fn(*mut c_void, usize, usize)) -> usize;
    #[link_name = "bootstrap.residency_analysis::select_residency_input"]
    fn select_input_path(path: InputPath, output: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, *const c_void, usize));
}

unsafe extern "C" fn write_input_part(output: *mut c_void, index: usize, ordinal: usize) {
    let part = Part::Selected(Some(bounds::Selector::Direct(bounds::Operand::Value(
        ValueIdentity::ElementIndex(ordinal),
    ))));
    unsafe { output.cast::<Part>().add(index).write(part) };
}

fn append_path(output: &mut Vec<Part>, fields: &[Part], mode: InputPathMode, base: usize) -> usize {
    let count = output.len();
    output.reserve(fields.len());
    // For a path, B initializes every original position once in the spare suffix.
    unsafe {
        let destination = output.as_mut_ptr().add(count).cast();
        let depth = project_input_path(InputPath::borrow(fields), mode, base, destination, write_input_part);
        output.set_len(count + fields.len());
        depth
    }
}

fn project_path(fields: &[Part], mode: InputPathMode, base: usize) -> (Vec<Part>, usize) {
    let mut output = Vec::new();
    let depth = append_path(&mut output, fields, mode, base);
    (output, depth)
}

fn path_depth(fields: &[Part]) -> usize {
    unsafe { input_depth(InputPath::borrow(fields)) }
}

unsafe extern "C" fn bind_input_part(
    output: *mut c_void, part: *const c_void, ordinal: usize,
) {
    let output = unsafe { &mut *output.cast::<BTreeMap<ValueIdentity, bounds::Proof>>() };
    let proof = match unsafe { &*part.cast::<Part>() } {
        Part::Selected(Some(bounds::Selector::Direct(index))) =>
            bounds::Proof::element_operand(*index, (0, u32::MAX)),
        Part::Selected(Some(index @ bounds::Selector::Affine { .. })) =>
            bounds::Proof::default()
                .with_domains(Domains::from([IndexDomain::Computed(bounds::IntegerExpression::selection(*index))])),
        _ => bounds::Proof::default(),
    };
    output.insert(ValueIdentity::ElementIndex(ordinal), proof);
}

fn path_selection(fields: &[Part]) -> BTreeMap<ValueIdentity, bounds::Proof> {
    let mut output = BTreeMap::new();
    unsafe {
        select_input_path(InputPath::borrow(fields), ptr::from_mut(&mut output).cast(), bind_input_part);
    }
    output
}
impl Input {
    pub(super) fn depth(&self)->usize{path_depth(&self.fields)}
    pub(super) fn family(&self)->Self{Self{parameter:self.parameter,fields:project_path(&self.fields, InputPathMode::Family, 0).0}}
    fn selection(&self)->BTreeMap<ValueIdentity,bounds::Proof>{path_selection(&self.fields)}
    pub(super) fn model(&self)->Self{Self{parameter:self.parameter,fields:project_path(&self.fields, InputPathMode::Model, 0).0}}
    fn at_call(&self,bindings:&BTreeMap<ValueIdentity,bounds::Proof>)->Self{
        Self{parameter:self.parameter,fields:self.fields.iter().map(|part|part.at_call(bindings)).collect()}
    }
    fn output_bound(&self,bindings:&bounds::OutputBindings)->Self{
        Self{parameter:self.parameter,fields:self.fields.iter().map(|part|part.output_bound(bindings)).collect()}
    }
    fn element_indices(&self,indices:&BTreeMap<ValueIdentity,bounds::Proof>)->Self{Self{parameter:self.parameter,fields:self.fields.iter().map(|part|part.element_indices(indices)).collect()}}
    pub fn new(parameter: usize) -> Self {
        Self {
            parameter,
            fields: Vec::new(),
        }
    }
}
fn scoped_indices<'a>(
    bindings: impl IntoIterator<Item = (&'a ValueIdentity, &'a bounds::Proof)>,
    depth: usize,
) -> BTreeMap<ValueIdentity,bounds::Proof> {
    let mut out=bindings.into_iter().map(|(id,value)|(match id{ValueIdentity::ElementIndex(index)=>ValueIdentity::ElementIndex(index+depth),other=>*other},value.scope_element_indices(depth))).collect::<BTreeMap<_,_>>();
    for index in 0..depth{let id=ValueIdentity::ElementIndex(index);out.insert(id,bounds::Proof::default().with_identity(id));}out
}
fn scoped_names(bindings:&bounds::OutputBindings,depth:usize)->bounds::OutputBindings{
    let shift=|id|match id{ValueIdentity::ElementIndex(index)=>ValueIdentity::ElementIndex(index+depth),other=>other};
    bindings.iter().map(|(a,b)|(shift(*a),shift(*b))).collect()
}
impl Residency {
    pub fn cpu()->Self{Self::Origins(BTreeSet::from([Origin::Cpu]))}
    pub fn gpu()->Self{Self::Origins(BTreeSet::from([Origin::Gpu]))}
    // Successful task transfer has visited and moved every live owned CPU allocation.
    pub(super) fn task_transfer() -> Self { Self::Origins(BTreeSet::from([Origin::TaskTransfer])) }
    pub fn parameter(parameter:usize)->Self{Self::input(Input::new(parameter))}
    pub(super) fn input(input:Input)->Self{Self::Origins(BTreeSet::from([Origin::Input(input)]))}
    fn absent(&self)->bool{matches!(self,Self::Absent)}
    pub(super) fn selected(when: owned_presence::Presence, yes: Self, no: Self) -> Self {
        Self::conditional(when.condition(), yes, no)
    }
    pub(super) fn conditional(when: bounds::Condition, yes: Self, no: Self) -> Self {
        let plan = unsafe {
            choose_residency(
                ptr::from_ref(&when).cast(), ptr::from_ref(&yes).cast(), ptr::from_ref(&no).cast(),
                compare_selected, algebra_equal, compare_possible,
            )
        };
        match plan.action {
            ChoiceAction::Absent => Self::Absent,
            ChoiceAction::Yes => yes.descend(plan.yes_depth, true),
            ChoiceAction::No => no.descend(plan.no_depth, false),
            ChoiceAction::Join => {
                let mut result = yes;
                result.join(&no);
                result
            }
            ChoiceAction::Select => {
                let yes = yes.descend(plan.yes_depth, true);
                let no = no.descend(plan.no_depth, false);
                match (yes, no) {
                    (Self::Selected(first, yy, yn), no) if plan.split_yes != 0 => {
                        let (ny, nn) = no.fork(plan.split_no != 0);
                        Self::reorder(when, *first, *yy, *yn, ny, nn)
                    }
                    (yes, Self::Selected(first, ny, nn)) if plan.split_no != 0 => {
                        let (yy, yn) = yes.fork(false);
                        Self::reorder(when, *first, yy, yn, *ny, *nn)
                    }
                    (yes, no) => Self::Selected(Box::new(when), Box::new(yes), Box::new(no)),
                }
            }
        }
    }
    fn descend(mut self, depth: usize, yes: bool) -> Self {
        for _ in 0..depth {
            self = match self {
                Self::Selected(_, left, right) => if yes { *left } else { *right },
                value => value,
            };
        }
        self
    }
    fn fork(self, split: bool) -> (Self, Self) {
        match self {
            Self::Selected(_, yes, no) if split => (*yes, *no),
            value => (value.clone(), value),
        }
    }
    fn reorder(when: bounds::Condition, first: bounds::Condition, yy: Self, yn: Self, ny: Self, nn: Self) -> Self {
        let yes = Self::conditional(when.clone(), yy, ny);
        let no = Self::conditional(when, yn, nn);
        Self::conditional(first, yes, no)
    }
    pub fn join(&mut self, other: &Self) {
        let plan = unsafe {
            join_residency(
                ptr::from_ref(self).cast(), ptr::from_ref(other).cast(),
                algebra_equal, compare_possible, algebra_empty,
            )
        };
        match plan.action {
            JoinAction::Keep => {}
            JoinAction::Copy => *self = other.clone(),
            JoinAction::Clear => *self = Self::default(),
            JoinAction::Extend => {
                if let (Self::Origins(left), Self::Origins(right)) = (self, other) {
                    left.extend(right.iter().cloned());
                }
            }
            JoinAction::Select => {
                // Borrowed right arms remain owned by other. The left pivot, when chosen,
                // moves with its two arms into the replacement.
                let (first, mut yes, mut no) = match std::mem::take(self) {
                    Self::Selected(first, yes, no) if plan.split_left != 0 => (*first, *yes, *no),
                    value => (
                        unsafe { &*plan.condition.cast::<bounds::Condition>() }.clone(),
                        value.clone(),
                        value,
                    ),
                };
                yes.join(unsafe { &*plan.right_yes.cast::<Self>() });
                no.join(unsafe { &*plan.right_no.cast::<Self>() });
                *self = Self::conditional(first, yes, no);
            }
        }
    }
    pub(super) fn under(&self,path:&bounds::Clause)->Self{match self{
        Self::Selected(when,a,b)=>match when.truth_in(path){Some(true)=>a.under(path),Some(false)=>b.under(path),None=>Self::conditional(when.as_ref().clone(),a.under(&when.assume(path,true)),b.under(&when.assume(path,false)))},
        _=>self.clone(),
    }}
    // A container's location does not determine the location of an owned child.
    // The original input/output resource path carries this projection.
    pub(super) fn project(&self,fields:&[Part],selection:&BTreeMap<ValueIdentity,bounds::Proof>)->Self{
        if fields.is_empty(){return self.clone();}
        match self{
            Self::Absent=>Self::Absent,
            Self::Selected(when,a,b)=>Self::conditional(when.as_ref().clone(),a.project(fields,selection),b.project(fields,selection)),
            Self::Origins(origins)=>{
                if origins.is_empty(){return Self::default();}
                let mut result=Self::Absent;
                for origin in origins{
                    let value=match origin{
                        Origin::Input(input)=>{let mut input=input.clone();input.fields.extend_from_slice(fields);Self::input(input)},
                        Origin::Output(output)=>{
                            let mut output=output.clone();let depth=fields.iter().filter(|part|!matches!(part,Part::Field(_))).count();
                            append_path(&mut output.fields, fields, InputPathMode::Family, 0);
                            output.bindings=output.bindings.into_iter().map(|(id,proof)|(match id{ValueIdentity::ElementIndex(index)=>ValueIdentity::ElementIndex(index+depth),other=>other},proof)).collect();
                            output.bindings.extend(selection.iter().filter(|(id,_)|matches!(id,ValueIdentity::ElementIndex(index)if *index<depth)).map(|(id,proof)|(*id,proof.clone())));
                            Self::Origins(BTreeSet::from([Origin::Output(output)]))
                        },
                        Origin::Cpu|Origin::Gpu=>Self::default(),
                        Origin::TaskTransfer=>Self::task_transfer(),
                    };result.join(&value);
                }
                result
            },
        }
    }
    pub(super) fn at_call(&self,bindings:&BTreeMap<ValueIdentity,bounds::Proof>)->Self{match self{
        Self::Selected(when,a,b)=>Self::conditional(when.at_call(bindings),a.at_call(bindings),b.at_call(bindings)),
        Self::Origins(origins)=>Self::Origins(origins.iter().map(|origin|match origin{Origin::Input(input)=>Origin::Input(input.at_call(bindings)),Origin::Output(output)=>Origin::Output(Output{function:output.function.clone(),kind:output.kind.clone(),fields:output.fields.clone(),arguments:Arc::new(output.arguments.iter().map(|(input,value)|(input.clone(),value.at_call(&scoped_indices(bindings,input.depth())))).collect()),bindings:output.bindings.iter().map(|(input,value)|(*input,value.at_call(bindings))).collect()}),_=>origin.clone()}).collect()),
        Self::Absent=>Self::Absent,
    }}
    pub(super) fn with_aliases(&self,aliases:&bounds::Clause)->Self{match self{
        Self::Selected(when,a,b)=>{
            let yes=when.assume(aliases,true);let no=when.assume(aliases,false);
            Self::conditional(when.with_aliases(aliases),a.with_aliases(&yes),b.with_aliases(&no))
        },_=>self.clone(),
    }}
    pub(super) fn output_bound(&self,bindings:&bounds::OutputBindings)->Self{match self{
        Self::Selected(when,a,b)=>Self::conditional(when.output_bound(bindings),a.output_bound(bindings),b.output_bound(bindings)),
        Self::Origins(origins)=>Self::Origins(origins.iter().map(|origin|match origin{Origin::Input(input)=>Origin::Input(input.output_bound(bindings)),Origin::Output(output)=>Origin::Output(Output{function:output.function.clone(),kind:output.kind.clone(),fields:output.fields.clone(),arguments:Arc::new(output.arguments.iter().map(|(input,value)|(input.clone(),value.output_bound(&scoped_names(bindings,input.depth())))).collect()),bindings:output.bindings.iter().map(|(input,value)|(*input,value.output_bound(bindings))).collect()}),_=>origin.clone()}).collect()),
        Self::Absent=>Self::Absent,
    }}
    pub(super) fn element_indices(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        let unnamed = |proof: &bounds::Proof| {
            proof.known_identity(0).is_none()
                && matches!(proof.index_expression().and_then(bounds::IntegerExpression::selector), Some(bounds::Selector::Affine { .. }))
        };
        if !indices.values().any(unnamed) {
            return self.rebind_elements(indices);
        }
        let mut next = self.index_names().into_iter()
            .chain(indices.keys().copied())
            .chain(indices.values().flat_map(bounds::Proof::scalar_identities))
            .filter_map(|id| match id { ValueIdentity::ElementIndex(index) => Some(index + 1), _ => None })
            .max().unwrap_or(0);

        // The selection expression names the outer path; its result binds one inner ordinal.
        let mut bindings = indices.clone();
        for proof in bindings.values_mut().filter(|proof| unnamed(proof)) {
            *proof = std::mem::take(proof).with_identity(ValueIdentity::ElementIndex(next));
            next += 1;
        }
        self.rebind_elements(&bindings)
    }

    fn rebind_elements(&self, indices: &BTreeMap<ValueIdentity, bounds::Proof>) -> Self {
        if indices.is_empty(){return self.clone();}
        match self{
            Self::Absent=>Self::Absent,
            Self::Selected(when,a,b)=>Self::conditional(when.substitute_index_values(indices),a.rebind_elements(indices),b.rebind_elements(indices)),
            Self::Origins(origins)=>Self::Origins(origins.iter().map(|origin|match origin{
                Origin::Input(input)=>Origin::Input(input.element_indices(indices)),
                Origin::Output(output)=>{
                    Origin::Output(Output {
                        function: output.function.clone(), kind: output.kind.clone(), fields: output.fields.clone(),
                        arguments: Arc::new(output.arguments.iter().map(|(input,value)|(input.clone(),value.rebind_elements(&scoped_indices(indices,input.depth())))).collect()),
                        bindings: output.bindings.iter().map(|(id,proof)|(*id,proof.substitute_values(indices))).collect(),
                    })
                },
                other=>other.clone(),
            }).collect()),
        }
    }
    // 模型路径绑定自己的下标；嵌套实参的模型下标不属于外层作用域。
    fn index_names(&self)->BTreeSet<ValueIdentity>{
        let mut names=BTreeSet::new();
        match self{
            Self::Selected(when,a,b)=>{names.extend(when.scalar_identities());names.extend(a.index_names());names.extend(b.index_names());},
            Self::Origins(origins)=>for origin in origins{match origin{
                Origin::Input(input)=>names.extend(input.fields.iter().filter_map(|part| match part {
                    Part::Selected(Some(index)) => index.identity(),
                    _ => None,
                })),
                Origin::Output(output)=>{
                    for proof in output.bindings.values(){names.extend(proof.scalar_identities());}
                    for (input, value) in output.arguments.iter() {
                        let depth = input.depth();
                        names.extend(value.index_names().into_iter().filter_map(|id| match id {
                            ValueIdentity::ElementIndex(index) if index >= depth =>
                                Some(ValueIdentity::ElementIndex(index - depth)),
                            _ => None,
                        }));
                    }
                },
                _=>{},
            }},
            Self::Absent=>{},
        }
        names.retain(|id|matches!(id,ValueIdentity::ElementIndex(_)));names
    }
    pub(super) fn scope_indices(&self,depth:usize,bound:usize)->Self{
        let names=self.index_names().into_iter().filter_map(|id|match id{ValueIdentity::ElementIndex(index)if index>=bound=>Some((id,ValueIdentity::ElementIndex(index+depth))),_=>None}).collect();
        self.output_bound(&names)
    }
    fn bind_into(&self, arguments: &Arguments, result: &mut Self, materialize: bool) -> bool {
        let visit = ResidencyBinding {
            arguments: ptr::from_ref(arguments).cast(),
            result: ptr::from_mut(result).cast(),
            materialize: u32::from(materialize),
        };
        unsafe {
            bind_residency(
                visit, ptr::from_ref(self).cast(), bound_choice, visit_residency_origins,
                visit_next_origin, set_bound_unknown, bind_input_origin, bind_output_origin, bind_concrete_origin,
            ) != 0
        }
    }

    pub(super) fn bind(&self, arguments: &Arguments) -> Option<Self> {
        let mut result = Self::Absent;
        self.bind_into(arguments, &mut result, true).then_some(result)
    }
}

#[repr(C)]
struct ResidencyBinding {
    arguments: Borrowed,
    result: Context,
    materialize: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::bind_residency"]
    fn bind_residency(
        visit: ResidencyBinding, value: Borrowed,
        choice: unsafe extern "C" fn(ResidencyBinding, ResidencyBranch) -> u32,
        visit_origins: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Context, usize) -> u64) -> u64,
        next: unsafe extern "C" fn(Context) -> Borrowed,
        unknown: unsafe extern "C" fn(Context),
        input: unsafe extern "C" fn(ResidencyBinding, Borrowed) -> u32,
        output: unsafe extern "C" fn(ResidencyBinding, Borrowed),
        concrete: unsafe extern "C" fn(Context, Borrowed),
    ) -> u32;
}

unsafe extern "C" fn bound_choice(visit: ResidencyBinding, branch: ResidencyBranch) -> u32 {
    let arguments = unsafe { &*visit.arguments.cast::<Arguments>() };
    let when = unsafe { &*branch.condition.cast::<bounds::Condition>() };
    let yes = unsafe { &*branch.yes.cast::<Residency>() }.bind(arguments);
    let no = unsafe { &*branch.no.cast::<Residency>() }.bind(arguments);
    let value = Residency::conditional(
        when.clone(), yes.unwrap_or(Residency::Absent), no.unwrap_or(Residency::Absent),
    );
    let bound = u32::from(!value.absent());
    if visit.materialize != 0 {
        unsafe { *visit.result.cast::<Residency>() = value };
    }
    bound
}

unsafe extern "C" fn set_bound_unknown(result: Context) {
    unsafe { *result.cast::<Residency>() = Residency::default() };
}

fn merge_bound_source(result: &mut Residency, value: Residency) {
    if result.absent() {
        *result = value;
    } else {
        result.join(&value);
    }
}

unsafe extern "C" fn bind_input_origin(visit: ResidencyBinding, input: Borrowed) -> u32 {
    let arguments = unsafe { &*visit.arguments.cast::<Arguments>() };
    let input = unsafe { &*input.cast::<Input>() };
    let Some(value) = argument_value(arguments, input, || input.selection()) else { return 0; };
    let present = u32::from(!value.absent());
    merge_bound_source(unsafe { &mut *visit.result.cast::<Residency>() }, value);
    present
}

unsafe extern "C" fn bind_output_origin(visit: ResidencyBinding, output: Borrowed) {
    let arguments = unsafe { &*visit.arguments.cast::<Arguments>() };
    let output = unsafe { &*output.cast::<Output>() };
    let projected = Output {
        function: output.function.clone(),
        kind: output.kind.clone(),
        fields: output.fields.clone(),
        arguments: Arc::new(output.arguments.iter().filter_map(|(input, value)| {
            value.bind(arguments).map(|value| (input.clone(), value))
        }).collect()),
        bindings: output.bindings.clone(),
    };
    let value = Residency::Origins(BTreeSet::from([Origin::Output(projected)]));
    merge_bound_source(unsafe { &mut *visit.result.cast::<Residency>() }, value);
}

unsafe extern "C" fn bind_concrete_origin(result: Context, origin: Borrowed) {
    let origin = unsafe { &*origin.cast::<Origin>() };
    let value = Residency::Origins(BTreeSet::from([origin.clone()]));
    merge_bound_source(unsafe { &mut *result.cast::<Residency>() }, value);
}

struct ArgumentLookup<'a> {
    arguments: &'a Arguments,
    key: Input,
}

unsafe extern "C" fn lookup_argument_path(context: Context, fields: usize) -> Borrowed {
    let lookup = unsafe { &mut *context.cast::<ArgumentLookup<'_>>() };
    lookup.key.fields.truncate(fields);
    lookup.arguments.get(&lookup.key).map_or(ptr::null(), |value| ptr::from_ref(value).cast())
}

fn argument_value(
    arguments: &Arguments,
    input: &Input,
    selection: impl FnOnce() -> BTreeMap<ValueIdentity, bounds::Proof>,
) -> Option<Residency> {
    let mut lookup = ArgumentLookup { arguments, key: input.family() };
    let fields = lookup.key.fields.len();
    let prefix = unsafe {
        find_residency_prefix(ptr::from_mut(&mut lookup).cast(), fields, lookup_argument_path)
    };
    let value = unsafe { prefix.residency.cast::<Residency>().as_ref() }?;
    if value.absent() {
        return Some(Residency::Absent);
    }

    let selection = selection();
    let (mut selected, removed) = project_path(&input.fields[prefix.fields..], InputPathMode::FamilyModel, 0);
    let value = if removed == 0 {
        value.element_indices(&selection)
    } else {
        let prefix_selection = selection.iter().filter_map(|(id, proof)| match id {
            ValueIdentity::ElementIndex(index) if *index >= removed =>
                Some((ValueIdentity::ElementIndex(index - removed), proof.clone())),
            _ => None,
        }).collect();
        value.element_indices(&prefix_selection)
    };
    if selected.is_empty() {
        return Some(value);
    }

    // Model ordinals count from the end of the path. Only the selected suffix is needed here.
    for part in &mut selected {
        *part = part.element_indices(&selection);
    }
    Some(value.project(&selected, &selection))
}

pub(super) struct SourceCall {
    pub call: Call,
    pub source: Source,
    pub span: Span,
}
#[derive(Default)]
pub(super) struct Inputs{
    pub calls:Vec<SourceCall>,
    pub uses:Vec<Use>,
}
// 原使用点是局部检查与公共要求的共同来源，不维护另一份无条件输入状态。
impl Inputs{
    pub(super) fn known_at(&self,value:&Residency,target:Target,path:&bounds::Clause)->bool {
        let location=match target{Target::Cpu=>Residency::cpu(),Target::Gpu=>Residency::gpu(),Target::Compute=>return false};
        equal_under(value,&location,path,&mut|_,_,_|false)||self.uses.iter().any(|usage|matches!(usage,
            Use::At{value:used,target:actual,path:when,..}if *actual==target
                &&bounds::Condition::guard(when.clone()).truth_in(path)==Some(true)
                &&equal_under(value,used,path,&mut|_,_,_|false)))
    }

    pub fn require(&mut self,value:&Residency,target:Target,source:&Source,span:Span,path:&bounds::Clause)->bool{
        if target==Target::Compute||!known(value,target,path){return false;}
        self.uses.push(Use::At{value:value.clone(),target,path:path.clone(),source:source.clone(),span});true
    }
    pub fn same(&mut self,a:&Residency,b:&Residency,source:&Source,span:Span,path:&bounds::Clause){
        if a != b {
            self.uses.push(Use::Same(LoopBackedge { before: a.clone(), after: b.clone(), path: path.clone(), source: source.clone(), span }));
        }
    }
}
fn known(value: &Residency, target: Target, path: &bounds::Clause) -> bool {
    let visit = ResidencyVisit::new(value, target, path, ResidencyCheckMode::Known);
    unsafe { visit.run(ptr::null_mut()) }.accepted != 0
}
#[allow(dead_code)] // Returned by the B requirement owner.
#[repr(u32)]
enum RequirementAdmission { Inactive, Accept, Conflict }

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::admit_residency_requirement"]
    fn admit_requirement(
        path: Borrowed, target: Target, cursor: Context,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        next_guard: unsafe extern "C" fn(Context) -> ResidencyGuard,
        overlaps: unsafe extern "C" fn(Borrowed) -> u32,
    ) -> RequirementAdmission;
}

fn insert(required: &mut Requirements, input: &Input, target: Target, path: Cow<'_, bounds::Clause>) -> bool {
    let existing = required.get_mut(input);
    let admission = {
        let mut guards = existing.iter().flat_map(|targets| guard_entries(targets));
        let mut cursor = ResidencyGuardCursor(&mut guards);
        unsafe {
            admit_requirement(
                ptr::from_ref(path.as_ref()).cast(), target, ptr::from_mut(&mut cursor).cast(),
                compare_possible, next_residency_guard, visit_path_overlaps,
            )
        }
    };
    match admission {
        RequirementAdmission::Inactive => true,
        RequirementAdmission::Conflict => false,
        RequirementAdmission::Accept => {
            let targets = match existing {
                Some(targets) => targets,
                None => required.entry(input.clone()).or_default(),
            };
            targets.entry(target).or_default().insert(bounds::Condition::guard(path.into_owned()));
            true
        }
    }
}

pub(super) fn input_parameters(parameters:&bounds::OutputBindings,width:usize)->BTreeMap<ValueIdentity,bounds::Proof>{
    parameters.iter().filter(|(_,target)|match target{ValueIdentity::Register(n)=>*n<width,ValueIdentity::ParameterContent(..)|ValueIdentity::ResourceParameter(..)=>true,_=>false}).map(|(source,target)|(*source,bounds::Proof::default().with_identity(*target))).collect()
}
fn canonical(
    required: &Requirements,
    parameters: &BTreeMap<ValueIdentity, bounds::Proof>,
    source: &Source,
    span: Span,
) -> Result<Requirements> {
    let mut result = Requirements::new();
    for (input, targets) in required {
        let bindings = scoped_indices(parameters, input.depth());
        let input = input.at_call(&bindings);
        for (&target, guards) in targets {
            for guard in guards {
                let projected = guard.projected_case(true, &bindings);
                if !insert(&mut result, &input, target, Cow::Owned(projected)) {
                    return source.fail(span, "B266", "输入资源在同一接口条件下同时要求CPU和GPU存储");
                }
            }
        }
    }
    Ok(result)
}

fn loop_input_bindings(
    parameters: &BTreeMap<ValueIdentity, bounds::Proof>,
) -> BTreeMap<ValueIdentity, bounds::Proof> {
    let mut inverse = BTreeMap::new();
    for (source, target) in parameters {
        let target = target.known_identity(0).unwrap();
        let entry = inverse.entry(target).or_insert_with(|| bounds::Proof::default().with_identity(*source));
        if !matches!(target, ValueIdentity::Register(_)) && *source == target {
            *entry = bounds::Proof::default().with_identity(*source);
        }
    }
    inverse
}

fn project_loop_requirements(
    local: &mut Requirements,
    required: &Requirements,
    inverse: &BTreeMap<ValueIdentity, bounds::Proof>,
) {
    for (input, targets) in required {
        let bindings = scoped_indices(inverse, input.depth());
        let local_targets = local.entry(input.at_call(&bindings)).or_default();
        for (&target, guards) in targets {
            local_targets.entry(target).or_default()
                .extend(guards.iter().map(|guard| guard.guard_at_call(&bindings)));
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::infer_residency_uses"]
    fn infer_residency_uses(
        outputs: Borrowed, required: Context, evaluated0: Context, evaluated1: Context,
        uses: Borrowed, count: usize, stride: usize,
        at_value_offset: usize, at_path_offset: usize, at_target_offset: usize,
        same_before_offset: usize, same_after_offset: usize, same_path_offset: usize,
        evaluate: unsafe extern "C" fn(Borrowed, Borrowed, Borrowed, Context) -> u32,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        equal: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
        visit_origins: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Context, usize) -> u64) -> u64,
        next_origin: unsafe extern "C" fn(Context) -> Borrowed,
        overlaps: unsafe extern "C" fn(Borrowed) -> u32,
        same_input: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
        insert: unsafe extern "C" fn(Context, Borrowed, Target, Borrowed) -> u32,
    ) -> *const Use;
}

unsafe extern "C" fn inference_evaluate(
    outputs: Borrowed, value: Borrowed, path: Borrowed, slot: Context,
) -> u32 {
    let evaluated = unsafe { &mut *slot.cast::<Residency>() };
    *evaluated = evaluate(unsafe { &*value.cast() }, unsafe { &*outputs.cast() }, unsafe { &*path.cast() });
    u32::from(!evaluated.absent())
}

pub(super) fn infer(inputs:&Inputs,parameters:&BTreeMap<ValueIdentity,bounds::Proof>,outputs:&Outputs,source:&Source,span:Span)->Result<Contract>{
    let mut evaluated = [Residency::Absent, Residency::Absent];
    let mut required = Requirements::new();
    let payload = std::mem::align_of::<Use>();
    let rejected = unsafe {
        infer_residency_uses(
            ptr::from_ref(outputs).cast(), ptr::from_mut(&mut required).cast(),
            ptr::from_mut(&mut evaluated[0]).cast(), ptr::from_mut(&mut evaluated[1]).cast(),
            inputs.uses.as_ptr().cast(), inputs.uses.len(), std::mem::size_of::<Use>(),
            payload, payload + std::mem::size_of::<Residency>(),
            payload + std::mem::size_of::<Residency>() + std::mem::size_of::<bounds::Clause>(),
            payload + std::mem::offset_of!(LoopBackedge, before),
            payload + std::mem::offset_of!(LoopBackedge, after),
            payload + std::mem::offset_of!(LoopBackedge, path),
            inference_evaluate, compare_possible, algebra_equal, visit_residency_origins,
            visit_next_origin, visit_path_overlaps, visit_same_input, visit_insert_requirement,
        ).as_ref()
    };
    if let Some(rejected) = rejected {
        return match rejected {
            Use::At { source, span, .. } => source.fail(*span, "B266", "实际资源来源不满足本次条件CPU／GPU位置要求"),
            Use::Same(edge) => edge.source.fail(edge.span, "B266", "循环实际相等位置要求与资源存储位置不一致"),
        };
    }
    let required=canonical(&required,parameters,source,span)?;
    let calls=inputs.calls.iter().map(|source|&source.call).map(|call|Call{
        function:call.function.clone(),
        arguments:Arc::new(call.arguments.iter().map(|(input,value)|(input.clone(),value.at_call(&scoped_indices(parameters,input.depth())))).collect()),
        bindings:call.bindings.iter().map(|(id,proof)|(*id,proof.at_call(parameters))).collect(),
        path:bounds::Condition::guard(call.path.clone()).projected_case(true, parameters),
    }).collect();
    Ok(Contract{required,calls})
}

// The active key groups equivalent sources at their original paths. It keeps
// the wanted input prefix and follows direct output links without changing storage.
struct QueryValueKey<'a> {
    wanted: Option<&'a Input>,
    outputs: &'a Outputs,
    terms: BTreeMap<BTreeSet<Vec<u8>>, bounds::Clause>,
}

#[repr(u32)]
enum KeyOriginProjection { Concrete, Output, Input }

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::collect_query_value_key"]
    fn collect_query_value_key(
        context: Context, value: Borrowed, path: Borrowed,
        collect: unsafe extern "C" fn(Context, Borrowed, Borrowed),
    );
    #[link_name = "bootstrap.residency_analysis::collect_query_origin_keys"]
    fn collect_query_origin_keys(
        context: Context, cursor: Context, wanted: Borrowed,
        next: unsafe extern "C" fn(Context) -> Borrowed,
        matches: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
        append: unsafe extern "C" fn(Context, KeyOriginProjection, Borrowed),
    );
}

struct QueryOriginKey<'a> {
    outputs: &'a Outputs,
    encoded: BTreeSet<Vec<u8>>,
}

unsafe extern "C" fn query_value_key_group(context: Context, origins: Borrowed, path: Borrowed) {
    use std::collections::btree_map::Entry;
    let context = unsafe { &mut *context.cast::<QueryValueKey<'_>>() };
    let path = unsafe { &*path.cast::<bounds::Clause>() };
    let mut origins = unsafe { &*origins.cast::<BTreeSet<Origin>>() }.iter();
    let mut key = QueryOriginKey { outputs: context.outputs, encoded: BTreeSet::new() };
    let wanted = context.wanted.map_or(ptr::null(), |input| ptr::from_ref(input).cast());
    unsafe {
        collect_query_origin_keys(
            ptr::from_mut(&mut key).cast(), ptr::from_mut(&mut origins).cast(), wanted,
            visit_next_origin, query_input_prefix, append_query_origin_key,
        );
    }
    match context.terms.entry(key.encoded) {
        Entry::Occupied(mut group) => {
            *group.get_mut() = bounds::Clause::either(group.get(), path);
        }
        Entry::Vacant(group) => {
            group.insert(path.clone());
        }
    }
}

unsafe extern "C" fn query_input_prefix(wanted: Borrowed, input: Borrowed) -> u32 {
    let wanted = unsafe { &*wanted.cast::<Input>() };
    let input = unsafe { &*input.cast::<Input>() };
    u32::from(wanted.parameter == input.parameter && wanted.fields.starts_with(&input.fields))
}

unsafe extern "C" fn append_query_origin_key(context: Context, projection: KeyOriginProjection, value: Borrowed) {
    use crate::module::codec::{Encode, Writer};
    let context = unsafe { &mut *context.cast::<QueryOriginKey<'_>>() };
    let mut writer = Writer::default();
    match projection {
        KeyOriginProjection::Concrete => unsafe { &*value.cast::<Origin>() }.encode(&mut writer),
        KeyOriginProjection::Output => {
            let output = unsafe { &*value.cast::<Output>() };
            context.encoded.insert(canonical_output_key(output, context.outputs));
            return;
        }
        KeyOriginProjection::Input => {
            2u8.encode(&mut writer);
            unsafe { value.cast::<Input>().as_ref() }.encode(&mut writer);
        }
    }
    context.encoded.insert(writer.0);
}

fn query_value(value: &Residency, wanted: Option<&Input>, outputs: &Outputs, writer: &mut crate::module::codec::Writer) {
    use crate::module::codec::Encode;
    let mut key = QueryValueKey { wanted, outputs, terms: BTreeMap::new() };
    let path = bounds::Clause::default();
    unsafe {
        collect_query_value_key(
            ptr::from_mut(&mut key).cast(), ptr::from_ref(value).cast(), ptr::from_ref(&path).cast(),
            query_value_key_group,
        );
    }
    key.terms.len().encode(writer);
    for (origins, path) in key.terms {
        origins.encode(writer);
        bounds::Condition::guard(path).encode(writer);
    }
}
fn query_bindings(bindings: &BTreeMap<ValueIdentity, bounds::Proof>, w: &mut crate::module::codec::Writer) {
    use crate::module::codec::Encode;

    bindings.len().encode(w);
    for (id, proof) in bindings {
        id.encode(w);
        let identity = proof.known_identity(0).filter(|_| proof.origins.len() == 1);
        identity.encode(w);
        if identity.is_none() {
            proof.encode(w);
        }
    }
}

fn query_key(call:&Call,wanted:Option<&Input>,outputs:&Outputs)->Vec<u8>{
    use crate::module::codec::Encode;
    let mut w=crate::module::codec::Writer::default();call.function.encode(&mut w);
    query_bindings(&call.bindings, &mut w);
    call.arguments.len().encode(&mut w);
    for(input,value)in call.arguments.iter(){input.encode(&mut w);query_value(value,wanted,outputs,&mut w);}
    w.0
}
fn query_consume(
    required: &mut Requirements, deferred: &mut bool, wanted: Option<&Input>,
    value: &Residency, target: Target, path: &bounds::Clause,
) -> bool {
    let mut visit = ResidencyVisit::new(value, target, path, ResidencyCheckMode::Query);
    visit.wanted = wanted.map_or(ptr::null(), |input| ptr::from_ref(input).cast());
    visit.deferred = u32::from(*deferred);
    let result = unsafe { visit.run(ptr::from_mut(required).cast()) };
    *deferred = result.deferred != 0;
    result.accepted != 0
}
// 声明中的Input映射还引用实参已有的后代模型，不把父位置当作完整子树。
fn visit_inputs(value: &Residency, visit: &mut impl FnMut(&Input)) {
    match value {
        Residency::Selected(_, yes, no) => {
            visit_inputs(yes, visit);
            visit_inputs(no, visit);
        }
        Residency::Origins(origins) => {
            for origin in origins {
                if let Origin::Input(input) = origin {
                    visit(input);
                }
            }
        }
        Residency::Absent => {}
    }
}

pub(super) fn inputs(value: &Residency, out: &mut BTreeSet<Input>) {
    visit_inputs(value, &mut |input| { out.insert(input.clone()); });
}

fn model_families(value: &Residency, depth: usize) -> Residency {
    match value {
        Residency::Selected(when, yes, no) => Residency::conditional(
            when.as_ref().clone(), model_families(yes, depth), model_families(no, depth),
        ),
        Residency::Origins(origins) => Residency::Origins(origins.iter().map(|origin| {
            let Origin::Input(input) = origin else { return origin.clone(); };
            let (fields, _) = project_path(&input.fields, InputPathMode::ScopedModel, depth);
            Origin::Input(Input { parameter: input.parameter, fields })
        }).collect()),
        Residency::Absent => Residency::Absent,
    }
}

struct ArgumentBinding<'a, 'iter> {
    prefix: &'a Input,
    value: &'a Residency,
    declared: &'a Arguments,
    actual: &'a Arguments,
    outputs: &'a Outputs,
    result: &'a mut Arguments,
    descendants: &'iter mut dyn Iterator<Item = &'a [Part]>,
    child: Input,
    suffix: &'a [Part],
}

impl ArgumentBinding<'_, '_> {
    fn resolve(&self, value: &Residency) -> Residency {
        let Some(bound) = value.bind(self.actual) else { return Residency::Absent; };
        if present(&bound, self.outputs) {
            bound
        } else {
            Residency::Absent
        }
    }

    fn child_from_suffix(&mut self) {
        self.child.fields.truncate(self.prefix.fields.len());
        self.child.fields.extend_from_slice(self.suffix);
    }
}

#[repr(C)]
struct ArgumentDescendant {
    fields: u64,
    bound: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::bind_argument"]
    fn bind_argument(
        context: Context, prefix: u64,
        bind_root: unsafe extern "C" fn(Context),
        next_descendant: unsafe extern "C" fn(Context) -> ArgumentDescendant,
        declared_at: unsafe extern "C" fn(Context, u64) -> u32,
        bind_child: unsafe extern "C" fn(Context),
    );
}

unsafe extern "C" fn bind_root(context: Context) {
    let binding = unsafe { &mut *context.cast::<ArgumentBinding<'_, '_>>() };
    let value = binding.resolve(binding.value);
    binding.result.insert(binding.prefix.clone(), value);
}

unsafe extern "C" fn next_descendant(context: Context) -> ArgumentDescendant {
    let binding = unsafe { &mut *context.cast::<ArgumentBinding<'_, '_>>() };
    let Some(suffix) = binding.descendants.next() else {
        return ArgumentDescendant { fields: 0, bound: 0 };
    };
    binding.suffix = suffix;
    binding.child_from_suffix();
    ArgumentDescendant {
        fields: binding.child.fields.len() as u64,
        bound: u32::from(binding.result.contains_key(&binding.child)),
    }
}

unsafe extern "C" fn declared_at(context: Context, fields: u64) -> u32 {
    let binding = unsafe { &mut *context.cast::<ArgumentBinding<'_, '_>>() };
    binding.child.fields.truncate(fields as usize);
    u32::from(binding.declared.contains_key(&binding.child))
}

unsafe extern "C" fn bind_child(context: Context) {
    let binding = unsafe { &mut *context.cast::<ArgumentBinding<'_, '_>>() };
    binding.child_from_suffix();
    let prefix_depth = binding.prefix.depth();
    let (model, model_depth) = project_path(&binding.child.fields, InputPathMode::Model, 0);
    let depth = model_depth - prefix_depth;
    let shift = (0..prefix_depth).map(|index| (
        ValueIdentity::ElementIndex(index),
        bounds::Proof::default().with_identity(ValueIdentity::ElementIndex(index + depth)),
    )).collect();
    let value = model_families(&binding.value.element_indices(&shift), depth).project(
        &model[binding.prefix.fields.len()..], &path_selection(&model),
    );
    let value = binding.resolve(&value);
    binding.result.insert(binding.child.clone(), value);
}

fn bind_arguments(declared: &Arguments, actual: &Arguments, bindings: &BTreeMap<ValueIdentity, bounds::Proof>, outputs: &Outputs) -> Arguments {
    use std::ops::Bound::{Excluded, Unbounded};
    let mut result = Arguments::new();
    for (prefix, source) in declared {
        let value = source.at_call(&scoped_indices(bindings, prefix.depth()));
        let mut families = BTreeSet::new();
        visit_inputs(&value, &mut |input| { families.insert(input.family()); });
        let mut descendants = families.into_iter().flat_map(|family| {
            actual.range((Excluded(&family), Unbounded)).map_while(move |(input, _)| {
                if input.parameter != family.parameter {
                    return None;
                }
                input.fields.strip_prefix(family.fields.as_slice())
            })
        });
        let mut binding = ArgumentBinding {
            prefix, value: &value, declared, actual, outputs, result: &mut result,
            descendants: &mut descendants, child: prefix.clone(), suffix: &[],
        };
        // The host borrows the original maps and current projected source for this synchronous call.
        unsafe {
            bind_argument(
                ptr::from_mut(&mut binding).cast(), prefix.fields.len() as u64,
                bind_root, next_descendant, declared_at, bind_child,
            );
        }
    }
    result
}
struct QueryFrame<'a> {
    call: Cow<'a, Call>,
    key: Rc<Vec<u8>>,
    required: &'a Requirements,
    children: std::slice::Iter<'a, Call>,
}

impl<'a> QueryFrame<'a> {
    fn new(call: Cow<'a, Call>, key: Rc<Vec<u8>>, known: &'a super::native_function::ResidencyContracts<'a>) -> Self {
        let contract = known.get(&call.function);
        Self { call, key, required: &contract.required, children: contract.calls.iter() }
    }
}

struct ResidencyQuery<'a> {
    known: &'a super::native_function::ResidencyContracts<'a>,
    outputs: &'a Outputs,
    wanted: Option<&'a Input>,
    source: &'a Source,
    span: Span,
    current: QueryFrame<'a>,
    parents: Vec<QueryFrame<'a>>,
    active: BTreeSet<Rc<Vec<u8>>>,
    required: Requirements,
    deferred: bool,
    error: Option<Diagnostic>,
}

impl ResidencyQuery<'_> {
    fn consume(&mut self) -> bool {
        for (input, targets) in self.current.required {
            let mut guards = guard_entries(targets);
            let mut cursor = ResidencyGuardCursor(&mut guards);
            let first = cursor.next();
            if first.condition.is_null() {
                continue;
            }
            let call = &self.current.call;
            let bindings = scoped_indices(&call.bindings, input.depth());
            let Some(value) = argument_value(&call.arguments, input, || {
                input.selection().into_iter().map(|(index, proof)| {
                    (index, proof.at_call(&bindings))
                }).collect()
            }) else { continue; };
            let mut bound = BoundQueryInput { query: self, input, bindings, value };
            let accepted = unsafe {
                check_residency_query_guards(
                    ptr::from_mut(&mut bound).cast(), ptr::from_mut(&mut cursor).cast(), first,
                    next_residency_guard, consume_query_guard,
                )
            };
            if accepted == 0 {
                return false;
            }
        }
        true
    }
}

struct BoundQueryInput<'a, 'q> {
    query: &'q mut ResidencyQuery<'a>,
    input: &'a Input,
    bindings: BTreeMap<ValueIdentity, bounds::Proof>,
    value: Residency,
}

unsafe extern "C" fn consume_query_guard(context: Context, guard: ResidencyGuard) -> u32 {
    let bound = unsafe { &mut *context.cast::<BoundQueryInput<'_, '_>>() };
    let query = &mut *bound.query;
    let call = &query.current.call;
    let target = guard.target;
    let condition = unsafe { &*guard.condition.cast::<bounds::Condition>() };
    let path = bounds::Clause::both(&call.path, &condition.projected_case(true, &bound.bindings));
    let value = evaluate(&bound.value, query.outputs, &path);
    if query_consume(&mut query.required, &mut query.deferred, query.wanted, &value, target, &path) {
        return 1;
    }
    let place = if target == Target::Cpu { "CPU" } else { "GPU" };
    query.error = query.source.fail::<()>(query.span, "B266", format!(
        "函数 {} 的第 {} 个资源参数（资源路径 {:?}）不满足实际生效条件下的{}存储要求",
        call.function, bound.input.parameter + 1, bound.input.fields, place,
    )).err();
    0
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::check_residency_query_guards"]
    fn check_residency_query_guards(
        context: Context, cursor: Context, first: ResidencyGuard,
        next: unsafe extern "C" fn(Context) -> ResidencyGuard,
        check: unsafe extern "C" fn(Context, ResidencyGuard) -> u32,
    ) -> u32;
    #[link_name = "bootstrap.residency_analysis::traverse_residency_query"]
    fn traverse_residency_query(
        context: Context,
        consume: unsafe extern "C" fn(Context) -> u32,
        next_child: unsafe extern "C" fn(Context) -> Borrowed,
        leave: unsafe extern "C" fn(Context) -> u32,
        project: unsafe extern "C" fn(Context, Borrowed) -> Context,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        enter: unsafe extern "C" fn(Context, Borrowed, Context) -> u32,
    );
}

unsafe extern "C" fn consume_query_frame(context: Context) -> u32 {
    let query = unsafe { &mut *context.cast::<ResidencyQuery<'_>>() };
    u32::from(query.consume())
}

unsafe extern "C" fn next_query_child(context: Context) -> Borrowed {
    let query = unsafe { &mut *context.cast::<ResidencyQuery<'_>>() };
    query.current.children.next().map_or(ptr::null(), |child| ptr::from_ref(child).cast())
}

unsafe extern "C" fn leave_query_frame(context: Context) -> u32 {
    let query = unsafe { &mut *context.cast::<ResidencyQuery<'_>>() };
    query.active.remove(&query.current.key);
    let Some(parent) = query.parents.pop() else { return 0; };
    query.current = parent;
    1
}

unsafe extern "C" fn project_query_child(context: Context, child: Borrowed) -> Context {
    let query = unsafe { &*context.cast::<ResidencyQuery<'_>>() };
    let child = unsafe { &*child.cast::<Call>() };
    let call = &query.current.call;
    let condition = bounds::Condition::guard(child.path.clone());
    bounds::Clause::both(&call.path, &condition.projected_case(true, &call.bindings)).into_raw()
}

unsafe extern "C" fn store_query_child(context: Context, child: Borrowed, path: Context) -> u32 {
    let query = unsafe { &mut *context.cast::<ResidencyQuery<'_>>() };
    let declared = unsafe { &*child.cast::<Call>() };
    let parent = &query.current.call;
    let arguments = bind_arguments(&declared.arguments, &parent.arguments, &parent.bindings, query.outputs);
    let bindings = declared.bindings.iter().map(|(id, proof)| (*id, proof.at_call(&parent.bindings))).collect();
    let path = unsafe { path.cast::<bounds::Clause>().read() };
    let child = Call {
        function: declared.function.clone(), arguments: Arc::new(arguments), bindings, path,
    };
    let key = Rc::new(query_key(&child, query.wanted, query.outputs));
    if !query.active.insert(Rc::clone(&key)) {
        return 0;
    }
    let frame = QueryFrame::new(Cow::Owned(child), key, query.known);
    query.parents.push(std::mem::replace(&mut query.current, frame));
    1
}

fn query(call: &Call, known: &super::native_function::ResidencyContracts<'_>, outputs: &Outputs, wanted: Option<&Input>,
    source: &Source, span: Span, deferred: bool) -> Result<(Requirements, bool)> {
    let required = Requirements::new();
    if !call.path.possible() {
        return Ok((required, deferred));
    }
    let key = Rc::new(query_key(call, wanted, outputs));
    let current = QueryFrame::new(Cow::Borrowed(call), Rc::clone(&key), known);
    let mut query = ResidencyQuery {
        known, outputs, wanted, source, span, current, parents: Vec::new(),
        active: BTreeSet::from([key]), required, deferred, error: None,
    };
    // All frames and the original contract borrows stay with this synchronous traversal.
    unsafe {
        traverse_residency_query(
            ptr::from_mut(&mut query).cast(),
            consume_query_frame, next_query_child, leave_query_frame,
            project_query_child, compare_possible, store_query_child,
        );
    }
    match query.error {
        Some(error) => Err(error),
        None => Ok((query.required, query.deferred)),
    }
}
pub(super) fn check_calls<'a>(calls:impl Iterator<Item=&'a SourceCall>,known:&super::native_function::ResidencyContracts<'_>,outputs:&Outputs)->Result<bool>{
    let mut deferred=false;
    for call in calls{
        deferred=query(&call.call,known,outputs,None,&call.source,call.span,deferred)?.1;
    }
    Ok(deferred)
}

#[repr(C)]
struct ResidencyGuard {
    condition: Borrowed,
    target: Target,
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::refine_loop_residency"]
    fn refine_loop_residency(
        required: Borrowed, value: Context, result: Context,
        branch: unsafe extern "C" fn(Borrowed, Context, ResidencyBranch),
        visit_origins: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Context, usize) -> u64) -> u64,
        next_origin: unsafe extern "C" fn(Context) -> Borrowed,
        unknown: unsafe extern "C" fn(Context),
        apply_input: unsafe extern "C" fn(Borrowed, Borrowed, Context),
        concrete: unsafe extern "C" fn(Context, Borrowed),
    );
    #[link_name = "bootstrap.residency_analysis::refine_loop_guards"]
    fn refine_loop_guards(
        value: Context, cursor: Context,
        next: unsafe extern "C" fn(Context) -> ResidencyGuard,
        select: unsafe extern "C" fn(Context, ResidencyGuard),
    );
}

fn refine(mut value: Residency, required: &Requirements) -> Residency {
    let mut result = Residency::Absent;
    unsafe {
        refine_loop_residency(
            ptr::from_ref(required).cast(), ptr::from_mut(&mut value).cast(), ptr::from_mut(&mut result).cast(),
            refine_loop_branch, visit_residency_origins, visit_next_origin,
            set_bound_unknown, apply_origin_requirements, bind_concrete_origin,
        );
    }
    result
}

unsafe extern "C" fn refine_loop_branch(required: Borrowed, result: Context, node: ResidencyBranch) {
    let required = unsafe { &*required.cast::<Requirements>() };
    let condition = std::mem::take(unsafe { &mut *node.condition.cast_mut().cast::<bounds::Condition>() });
    let yes = std::mem::replace(unsafe { &mut *node.yes.cast_mut().cast::<Residency>() }, Residency::Absent);
    let no = std::mem::replace(unsafe { &mut *node.no.cast_mut().cast::<Residency>() }, Residency::Absent);
    unsafe { *result.cast::<Residency>() = Residency::conditional(condition, refine(yes, required), refine(no, required)) };
}

fn guard_entries(targets: &TargetRequirements) -> impl Iterator<Item = (&Target, &bounds::Condition)> {
    targets.iter().flat_map(|(target, entries)| entries.iter().map(move |guard| (target, guard)))
}

struct ResidencyGuardCursor<'a, 'cursor>(&'cursor mut dyn Iterator<Item = (&'a Target, &'a bounds::Condition)>);

unsafe extern "C" fn apply_origin_requirements(required: Borrowed, input: Borrowed, result: Context) {
    let required = unsafe { &*required.cast::<Requirements>() };
    let input = unsafe { &*input.cast::<Input>() };
    let mut current = Residency::input(input.clone());
    let mut guards = required.get(input).into_iter().flat_map(guard_entries);
    let mut cursor = ResidencyGuardCursor(&mut guards);
    unsafe {
        refine_loop_guards(
            ptr::from_mut(&mut current).cast(), ptr::from_mut(&mut cursor).cast(),
            next_residency_guard, apply_refinement_guard,
        );
    }
    merge_bound_source(unsafe { &mut *result.cast::<Residency>() }, current);
}

impl ResidencyGuardCursor<'_, '_> {
    fn next(&mut self) -> ResidencyGuard {
        self.0.next().map_or(ResidencyGuard { condition: ptr::null(), target: Target::Cpu }, |(&target, condition)| {
            ResidencyGuard { condition: ptr::from_ref(condition).cast(), target }
        })
    }
}

unsafe extern "C" fn next_residency_guard(cursor: Context) -> ResidencyGuard {
    unsafe { &mut *cursor.cast::<ResidencyGuardCursor<'_, '_>>() }.next()
}

unsafe extern "C" fn apply_refinement_guard(value: Context, guard: ResidencyGuard) {
    let value = unsafe { &mut *value.cast::<Residency>() };
    let condition = unsafe { &*guard.condition.cast::<bounds::Condition>() };
    let physical = if guard.target == Target::Cpu { Residency::cpu() } else { Residency::gpu() };
    *value = Residency::conditional(condition.clone(), physical, std::mem::take(value));
}

type Borrowed = *const c_void;
type Context = *mut c_void;

#[repr(u32)]
#[derive(Clone, Copy)]
enum ResidencyCheckMode { Known, Require, Query }

#[repr(C)]
#[derive(Clone, Copy)]
struct ResidencyVisit {
    value: Borrowed,
    path: Borrowed,
    wanted: Borrowed,
    target: Target,
    mode: ResidencyCheckMode,
    deferred: u32,
}

#[repr(C)]
struct ResidencyVisitResult { accepted: u32, deferred: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::check_residency"]
    fn check_residency(
        context: Context, visit: ResidencyVisit,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        visit_origins: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Context, usize) -> u64) -> u64,
        next: unsafe extern "C" fn(Context) -> Borrowed,
        overlaps: unsafe extern "C" fn(Borrowed) -> u32,
        same_input: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
        insert: unsafe extern "C" fn(Context, Borrowed, Target, Borrowed) -> u32,
    ) -> ResidencyVisitResult;
}

unsafe extern "C" fn visit_next_origin(iterator: Context) -> Borrowed {
    unsafe { &mut *iterator.cast::<std::collections::btree_set::Iter<'_, Origin>>() }
        .next().map_or(ptr::null(), |origin| ptr::from_ref(origin).cast())
}

unsafe extern "C" fn visit_path_overlaps(path: Borrowed) -> u32 {
    u32::from(unsafe { &*path.cast::<bounds::Clause>() }.overlaps(&bounds::Clause::default()))
}

unsafe extern "C" fn visit_same_input(left: Borrowed, right: Borrowed) -> u32 {
    u32::from(unsafe { &*left.cast::<Input>() == &*right.cast::<Input>() })
}

unsafe extern "C" fn visit_insert_requirement(context: Context, input: Borrowed, target: Target, path: Borrowed) -> u32 {
    let required = unsafe { &mut *context.cast::<Requirements>() };
    let input = unsafe { &*input.cast::<Input>() };
    let path = unsafe { &*path.cast::<bounds::Clause>() };
    u32::from(insert(required, input, target, Cow::Borrowed(path)))
}

unsafe extern "C" fn visit_residency_origins(
    origins: Borrowed, context: Context,
    body: unsafe extern "C" fn(Context, Context, usize) -> u64,
) -> u64 {
    let origins = unsafe { &*origins.cast::<BTreeSet<Origin>>() };
    let mut iterator = origins.iter();
    unsafe { body(context, ptr::from_mut(&mut iterator).cast(), origins.len()) }
}

impl ResidencyVisit {
    fn new(value: &Residency, target: Target, path: &bounds::Clause, mode: ResidencyCheckMode) -> Self {
        Self {
            value: ptr::from_ref(value).cast(),
            path: ptr::from_ref(path).cast(),
            wanted: ptr::null(),
            target,
            mode,
            deferred: 0,
        }
    }

    unsafe fn run(self, context: Context) -> ResidencyVisitResult {
        unsafe {
            check_residency(
                context, self, compare_possible, visit_residency_origins,
                visit_next_origin, visit_path_overlaps, visit_same_input, visit_insert_requirement,
            )
        }
    }
}

#[repr(C)]
struct ResidencyBranch {
    condition: Borrowed,
    yes: Borrowed,
    no: Borrowed,
}

#[repr(u32)]
enum ChoiceAction { Absent, Yes, No, Join, Select }
#[repr(u32)]
enum JoinAction { Keep, Copy, Clear, Extend, Select }

#[repr(C)]
struct ChoicePlan {
    action: ChoiceAction,
    yes_depth: usize,
    no_depth: usize,
    split_yes: u32,
    split_no: u32,
}

#[repr(C)]
struct JoinPlan {
    action: JoinAction,
    split_left: u32,
    condition: Borrowed,
    right_yes: Borrowed,
    right_no: Borrowed,
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::choose_residency"]
    fn choose_residency(
        when: Borrowed, yes: Borrowed, no: Borrowed,
        selected: unsafe extern "C" fn(Borrowed) -> ResidencyBranch,
        equal: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
    ) -> ChoicePlan;
    #[link_name = "bootstrap.residency_analysis::join_residency"]
    fn join_residency(
        left: Borrowed, right: Borrowed,
        equal: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        empty: unsafe extern "C" fn(Borrowed) -> u32,
    ) -> JoinPlan;
}

unsafe extern "C" fn algebra_equal(left: Borrowed, right: Borrowed) -> u32 {
    u32::from(unsafe { *left.cast::<Residency>() == *right.cast::<Residency>() })
}

unsafe extern "C" fn algebra_empty(origins: Borrowed) -> u32 {
    u32::from(unsafe { &*origins.cast::<BTreeSet<Origin>>() }.is_empty())
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::compare_residency"]
    fn compare_residency(
        context: Context, left: Borrowed, right: Borrowed, path: Borrowed,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        equal: unsafe extern "C" fn(Borrowed, Borrowed) -> u32,
        visit_origins: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Context, usize) -> u64) -> u64,
        next_origin: unsafe extern "C" fn(Context) -> Borrowed,
        leaf: unsafe extern "C" fn(Context, Borrowed, Borrowed, Borrowed) -> u32,
    ) -> u32;
}

unsafe extern "C" fn compare_possible(path: Borrowed) -> u32 {
    u32::from(unsafe { &*path.cast::<bounds::Clause>() }.possible())
}

unsafe extern "C" fn compare_selected(value: Borrowed) -> ResidencyBranch {
    match unsafe { &*value.cast::<Residency>() } {
        Residency::Selected(condition, yes, no) => ResidencyBranch {
            condition: ptr::from_ref(condition.as_ref()).cast(),
            yes: ptr::from_ref(yes.as_ref()).cast(),
            no: ptr::from_ref(no.as_ref()).cast(),
        },
        _ => ResidencyBranch { condition: ptr::null(), yes: ptr::null(), no: ptr::null() },
    }
}

unsafe extern "C" fn compare_leaf<F>(context: Context, left: Borrowed, right: Borrowed, path: Borrowed) -> u32
where
    F: FnMut(&Residency, &Residency, &bounds::Clause) -> bool,
{
    let leaf = unsafe { &mut *context.cast::<F>() };
    u32::from(leaf(unsafe { &*left.cast() }, unsafe { &*right.cast() }, unsafe { &*path.cast() }))
}

fn equal_under<F>(left: &Residency, right: &Residency, path: &bounds::Clause, leaf: &mut F) -> bool
where
    F: FnMut(&Residency, &Residency, &bounds::Clause) -> bool,
{
    unsafe {
        compare_residency(
            ptr::from_mut(leaf).cast(),
            ptr::from_ref(left).cast(), ptr::from_ref(right).cast(), ptr::from_ref(path).cast(),
            compare_possible, algebra_equal, visit_residency_origins, visit_next_origin, compare_leaf::<F>,
        ) != 0
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::check_loop_residency"]
    fn check_loop_residency(
        context: Context, uses: Borrowed, count: usize, stride: usize, payload_offset: usize,
        begin: unsafe extern "C" fn(Context),
        collect: unsafe extern "C" fn(Context, Borrowed) -> u32,
        compare: unsafe extern "C" fn(Context, Borrowed) -> u32,
    );
}

struct LoopCheck<'a> {
    name: &'a str,
    required: &'a Requirements,
    parameters: &'a BTreeMap<ValueIdentity, bounds::Proof>,
    outputs: &'a Outputs,
    known: &'a super::native_function::ResidencyContracts<'a>,
    parameter_count: usize,
    local: Requirements,
    inverse: BTreeMap<ValueIdentity, bounds::Proof>,
    root: Option<Call>,
    result: Result<()>,
}

impl LoopCheck<'_> {
    fn collect(&mut self, edge: &LoopBackedge) -> Result<()> {
        let mut wanted = BTreeSet::new();
        let empty = bounds::Clause::default();
        inputs(&evaluate(&edge.before, self.outputs, &empty), &mut wanted);
        inputs(&evaluate(&edge.after, self.outputs, &empty), &mut wanted);
        for input in wanted {
            let input = input.at_call(self.parameters);
            let call = self.root.get_or_insert_with(|| Call {
                function: self.name.into(),
                arguments: Arc::new((0..self.parameter_count).map(|parameter| {
                    (Input::new(parameter), Residency::parameter(parameter))
                }).collect()),
                bindings: self.parameters.values().filter_map(|proof| proof.known_identity(0))
                    .map(|id| (id, bounds::Proof::default().with_identity(id))).collect(),
                path: bounds::Clause::default(),
            });
            let (queried, _) = query(call, self.known, self.outputs, Some(&input), &edge.source, edge.span, false)?;
            project_loop_requirements(&mut self.local, &queried, &self.inverse);
        }
        Ok(())
    }
}

unsafe extern "C" fn begin_loop_check(context: Context) {
    let check = unsafe { &mut *context.cast::<LoopCheck<'_>>() };
    check.inverse = loop_input_bindings(check.parameters);
    project_loop_requirements(&mut check.local, check.required, &check.inverse);
}

unsafe extern "C" fn collect_loop_backedge(context: Context, edge: Borrowed) -> u32 {
    let check = unsafe { &mut *context.cast::<LoopCheck<'_>>() };
    let edge = unsafe { &*edge.cast::<LoopBackedge>() };
    check.result = check.collect(edge);
    u32::from(check.result.is_ok())
}

unsafe extern "C" fn compare_loop_backedge(context: Context, edge: Borrowed) -> u32 {
    let check = unsafe { &mut *context.cast::<LoopCheck<'_>>() };
    let edge = unsafe { &*edge.cast::<LoopBackedge>() };
    let before = evaluate(&edge.before, check.outputs, &edge.path);
    let after = evaluate(&edge.after, check.outputs, &edge.path);
    if before.absent() || after.absent() {
        return 1;
    }
    if equal_under(&refine(before, &check.local), &refine(after, &check.local), &edge.path,
        &mut |_, _, path| !path.overlaps(&bounds::Clause::default()))
    {
        return 1;
    }
    check.result = edge.source.fail(edge.span, "B266", "循环真实回边没有在该路径归还入口相同的CPU／GPU存储位置");
    0
}

pub(super) fn check_loops(
    name: &str,
    inputs: &Inputs,
    contract: &Contract,
    parameters: &BTreeMap<ValueIdentity, bounds::Proof>,
    outputs: &Outputs,
    known: &super::native_function::ResidencyContracts<'_>,
    parameter_count: usize,
) -> Result<()> {
    let mut check = LoopCheck {
        name, required: &contract.required,
        parameters, outputs, known, parameter_count,
        local: Requirements::new(), inverse: BTreeMap::new(), root: None, result: Ok(()),
    };
    // The backedge slice and projected requirements belong to this invocation.
    unsafe {
        check_loop_residency(
            ptr::from_mut(&mut check).cast(),
            inputs.uses.as_ptr().cast(), inputs.uses.len(),
            std::mem::size_of::<Use>(), std::mem::align_of::<Use>(),
            begin_loop_check, collect_loop_backedge, compare_loop_backedge,
        );
    }
    check.result
}
pub(super) fn visit(
    value: &mut Returned,
    input: &mut Input,
    apply: &mut impl FnMut(&mut application::Data, &Input),
) {
    visit_path(ptr::from_mut(value).cast(), 0, input, apply);
}

struct PathVisit<'a> {
    input: &'a mut Input,
    apply: &'a mut dyn FnMut(&mut application::Data, &Input),
}

fn visit_path(
    root: Context,
    is_owned: u32,
    input: &mut Input,
    apply: &mut dyn FnMut(&mut application::Data, &Input),
) {
    let mut visit = PathVisit { input, apply };
    unsafe {
        walk_resource_paths(
            ptr::from_mut(&mut visit).cast(), root, is_owned,
            std::mem::offset_of!(application::DataPayload, residency),
            std::mem::offset_of!(application::DataPayload, elements),
            std::mem::size_of::<Part>(), std::mem::align_of::<Part>(),
            EmptyElements::Skip,
            visit_path_dataset, dataset_maximum, owned_availability, availability_field,
        );
    }
}

unsafe extern "C" fn visit_path_dataset(context: Context, model: Context, parts: Borrowed, count: usize) {
    let visit = unsafe { &mut *context.cast::<PathVisit<'_>>() };
    let base = visit.input.fields.len();
    visit.input.fields.extend_from_slice(unsafe { std::slice::from_raw_parts(parts.cast::<Part>(), count) });
    (visit.apply)(unsafe { &mut *model.cast::<application::Data>() }, visit.input);
    visit.input.fields.truncate(base);
}

// Only location facts are selected here; ordinary value and borrow joins remain owned by Returned.
pub(super) fn model_location<'a>(mut model:&'a Returned,path:&[Part])->Option<&'a application::Data>{
    for part in path{model=match(part,model){
        (Part::Field(field),Returned::OwnedValue(value))=>value.payloads[*field].as_deref()?,
        (Part::Elements,Returned::Dataset(data))=>data.elements.known()?,
        _=>return None,
    };}
    if let Returned::Dataset(data)=model{Some(data)}else{None}
}
pub(super) fn select_elements(target:&mut Returned,incoming:&Returned,previous:&Returned,choice:&bounds::Condition,indices:usize){
    visit(target,&mut Input::new(0),&mut|data,input|{
        let depth=input.fields.iter().filter(|part|matches!(part,Part::Elements)).count();
        let shifts=(0..indices).map(|i|(ValueIdentity::ElementIndex(i),ValueIdentity::ElementIndex(i+depth))).collect();
        let choice=choice.output_bound(&shifts);
        data.residency=match(model_location(incoming,&input.fields),model_location(previous,&input.fields)){
            (Some(a),Some(b))=>Residency::conditional(choice,a.residency.clone(),b.residency.clone()),
            (Some(a),None)=>Residency::conditional(choice,a.residency.clone(),Residency::Absent),
            (None,Some(b))=>Residency::conditional(choice,Residency::Absent,b.residency.clone()),
            (None,None)=>Residency::Absent,
        };
    });
}
pub(super) fn parameter(value: &mut owned_values::OwnedValue, parameter: usize) {
    for (resource,path) in view::resource_paths(&value.value.ty).into_iter().enumerate() {
        if let Some(data)=view::owned_data_at_mut(value,&path) {
            data.root.proof.set_view_borrow(0,view::Borrow::source(view::Source::Data(ValueIdentity::ResourceParameter(parameter,resource))));
            data.residency=Residency::input(Input{parameter,fields:path.into_iter().map(Part::Field).collect()});
        }
    }
}
// An empty dataset still has its own location, but has no element resource.
fn argument_data(arguments:&mut Arguments,input:&Input,data:&application::Data){
    arguments.insert(input.clone(),data.residency.clone());
    if data.length.maximum()==0{
        let mut contents=input.clone();contents.fields.push(Part::Elements);
        arguments.insert(contents,Residency::Absent);
    }
}
pub(super) fn argument(arguments: &mut Arguments, parameter: usize, value: &mut application::Data, projection: &[usize]) {
    argument_data(arguments, &Input::new(parameter), value);
    if value.length.maximum() == 0 {
        return;
    }
    let mut elements = value.elements.known_mut();
    for &field in projection {
        elements = match elements {
            Some(Returned::OwnedValue(value)) => value.payloads[field].as_deref_mut(),
            _ => None,
        };
    }
    if let Some(elements) = elements {
        visit(elements, &mut Input { parameter, fields: vec![Part::Elements] }, &mut |data, input| {
            argument_data(arguments, input, data);
        });
    }
}
pub(super) fn owned_argument(
    arguments: &mut Arguments,
    parameter: usize,
    value: &mut owned_values::OwnedValue,
) {
    visit_path(ptr::from_mut(value).cast(), 1, &mut Input::new(parameter), &mut |data, input| {
        argument_data(arguments, input, data);
    });
}
// 这里只交接载荷存在性。位置继续由同一调用的输出路径消费，不能先折成父位置。
unsafe extern "C" fn bound_dataset_available(arguments: Borrowed, model: Context) -> u32 {
    let arguments = unsafe { &*arguments.cast::<Arguments>() };
    let data = unsafe { &mut *model.cast::<application::Data>() };
    let mut scratch = Residency::Absent;
    if data.residency.bind_into(arguments, &mut scratch, false) {
        1
    } else {
        data.residency = Residency::default();
        0
    }
}

pub(super) fn returned(value: &mut Returned, arguments: Option<&Arguments>) {
    let empty = Arguments::new();
    let arguments = arguments.unwrap_or(&empty);
    unsafe {
        resolve_output_availability(
            ptr::from_ref(arguments).cast(), ptr::from_mut(value).cast(),
            std::mem::offset_of!(application::DataPayload, elements),
            owned_availability, bound_dataset_available, dataset_maximum, availability_field, discard_field,
        );
    }
}

#[repr(C, u32)]
pub(super) enum Use {
    At {
        value: Residency,
        path: bounds::Clause,
        target: Target,
        source: Source,
        span: Span,
    } = 0,
    Same(LoopBackedge) = 1,
}

#[repr(C)]
pub(super) struct LoopBackedge {
    before: Residency,
    after: Residency,
    path: bounds::Clause,
    source: Source,
    span: Span,
}

type OutputPaths = BTreeMap<Vec<Part>, Residency>;
pub(super) type Outputs = BTreeMap<String, BTreeMap<OutputKind, OutputPaths>>;
#[repr(u32)]
enum DependencyItemKind { End, Model, Residency }

#[repr(C)]
struct DependencyItem {
    kind: DependencyItemKind,
    value: Borrowed,
}

impl DependencyItem {
    fn node<T>(kind: DependencyItemKind, value: &T) -> Self {
        Self { kind, value: ptr::from_ref(value).cast() }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::collect_residency_dependencies"]
    fn collect_residency_dependencies(
        names: Context, cursor: Context,
        calls: Borrowed, call_count: usize, call_stride: usize, call_fn_offset: usize, call_args_offset: usize,
        residency_offset: usize, elements_offset: usize, output_fn_offset: usize, output_args_offset: usize,
        next: unsafe extern "C" fn(Context) -> DependencyItem,
        insert: unsafe extern "C" fn(Context, Borrowed),
        maximum: unsafe extern "C" fn(Context) -> u32,
        owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        field: unsafe extern "C" fn(Context, usize) -> Context,
        visit_origins: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Context, usize) -> u64) -> u64,
        next_origin: unsafe extern "C" fn(Context) -> Borrowed,
        walk_arguments: unsafe extern "C" fn(Context, Borrowed),
    );
}

type DependencyCursor<'a> = &'a mut dyn Iterator<Item = DependencyItem>;

unsafe extern "C" fn next_dependency(cursor: Context) -> DependencyItem {
    let cursor = unsafe { &mut *cursor.cast::<DependencyCursor<'_>>() };
    cursor.next().unwrap_or(DependencyItem { kind: DependencyItemKind::End, value: ptr::null() })
}

unsafe extern "C" fn insert_dependency(names: Context, name: Borrowed) {
    let names = unsafe { &mut *names.cast::<BTreeSet<String>>() };
    names.insert(unsafe { &*name.cast::<String>() }.clone());
}

unsafe extern "C" fn walk_dependency_list(names: Context, value: Borrowed) {
    let arguments = unsafe { &*value.cast::<SharedArguments>() };
    walk_dependencies(names, &[], arguments.values().map(|value| DependencyItem::node(DependencyItemKind::Residency, value)));
}

fn walk_dependencies(names: Context, calls: &[Call], mut items: impl Iterator<Item = DependencyItem>) {
    let mut cursor: DependencyCursor<'_> = &mut items;
    // The B walk completes while the typed iterators and original contracts are borrowed.
    unsafe {
        collect_residency_dependencies(
            names, ptr::from_mut(&mut cursor).cast(),
            calls.as_ptr().cast(), calls.len(), std::mem::size_of::<Call>(),
            std::mem::offset_of!(Call, function), std::mem::offset_of!(Call, arguments),
            std::mem::offset_of!(application::DataPayload, residency),
            std::mem::offset_of!(application::DataPayload, elements),
            std::mem::offset_of!(Output, function), std::mem::offset_of!(Output, arguments),
            next_dependency, insert_dependency, dataset_maximum, owned_availability, availability_field,
            visit_residency_origins, visit_next_origin, walk_dependency_list,
        );
    }
}

pub(super) fn argument_dependencies(arguments: &Arguments) -> BTreeSet<String> {
    let mut names = BTreeSet::new();
    let actual = arguments.values().map(|value| DependencyItem::node(DependencyItemKind::Residency, value));
    walk_dependencies(ptr::from_mut(&mut names).cast(), &[], actual);
    names
}

pub(super) fn dependencies<'a>(contract: &Contract, models: impl Iterator<Item = &'a Returned>) -> BTreeSet<String> {
    let mut names = BTreeSet::new();
    let models = models.map(|model| DependencyItem::node(DependencyItemKind::Model, model));
    walk_dependencies(ptr::from_mut(&mut names).cast(), &contract.calls, models);
    names
}
#[repr(C)]
struct ResidencyPrefix {
    residency: Borrowed,
    fields: usize,
}

struct OutputLookup<'a> {
    paths: &'a OutputPaths,
    fields: &'a [Part],
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::find_residency_prefix"]
    fn find_residency_prefix(
        context: Context,
        fields: usize,
        lookup: unsafe extern "C" fn(Context, usize) -> Borrowed,
    ) -> ResidencyPrefix;
}

unsafe extern "C" fn lookup_output_path(context: Context, fields: usize) -> Borrowed {
    let lookup = unsafe { &*context.cast::<OutputLookup<'_>>() };
    lookup.paths.get(&lookup.fields[..fields]).map_or(ptr::null(), |value| ptr::from_ref(value).cast())
}

fn output_source(output: &Output, outputs: &Outputs) -> Option<Residency> {
    let paths = outputs[&output.function].get(&output.kind)?;
    let mut lookup = OutputLookup { paths, fields: &output.fields };
    let fields = lookup.fields.len();
    let prefix = unsafe {
        find_residency_prefix(ptr::from_mut(&mut lookup).cast(), fields, lookup_output_path)
    };
    let value = unsafe { prefix.residency.cast::<Residency>().as_ref() }?;
    if value.absent() {
        return None;
    }
    let (fields, depth) = project_path(&output.fields, InputPathMode::Model, 0);
    let selection = path_selection(&fields);
    let bindings = scoped_indices(
        output.bindings.iter().filter(|(id, _)| !matches!(id, ValueIdentity::ElementIndex(_))),
        depth,
    );
    let arguments = output.arguments.iter().map(|(input, value)| {
        (input.clone(), value.scope_indices(depth, input.depth()))
    }).collect();
    let fields = &fields[prefix.fields..];
    let removed = path_depth(fields);
    let value = value.scope_indices(removed, 0).project(fields, &selection).at_call(&bindings);
    let selected = output.bindings.iter()
        .filter(|(id, _)| matches!(id, ValueIdentity::ElementIndex(index) if *index < depth))
        .map(|(id, proof)| (*id, proof.clone())).collect();
    value.element_indices(&selected).bind(&arguments).map(|value| {
        let outer = value.index_names().into_iter().filter_map(|id| match id {
            ValueIdentity::ElementIndex(index) if index >= depth => Some((
                id, bounds::Proof::default().with_identity(ValueIdentity::ElementIndex(index - depth)),
            )),
            _ => None,
        }).collect();
        value.element_indices(&outer)
    })
}
// An active output refers to the actual bound resource and value snapshots.
fn output_source_key(output: &Output) -> Vec<u8> {
    use crate::module::codec::{Encode, Writer};

    let mut w = Writer::new(vec![3]);
    output.function.encode(&mut w);
    output.kind.encode(&mut w);
    output.fields.encode(&mut w);
    output.arguments.as_ref().encode(&mut w);
    query_bindings(&output.bindings, &mut w);
    w.0
}

// Follow a single output source without replacing its identity with its storage.
fn canonical_output_key(output: &Output, outputs: &Outputs) -> Vec<u8> {
    use std::collections::btree_map::Entry;
    let mut output = Cow::Borrowed(output);
    let mut visited = BTreeMap::new();
    loop {
        let entry = match visited.entry(output_source_key(&output)) {
            Entry::Occupied(entry) => return entry.remove_entry().0,
            Entry::Vacant(entry) => entry,
        };
        let Some(Residency::Origins(mut origins)) = output_source(&output, outputs) else {
            return entry.into_key();
        };
        if origins.len() != 1 {
            return entry.into_key();
        }
        let Some(Origin::Output(next)) = origins.pop_first() else {
            return entry.into_key();
        };
        entry.insert(());
        output = Cow::Owned(next);
    }
}

struct SourceResolution<'a> {
    outputs: &'a Outputs,
    active: BTreeSet<Vec<u8>>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::resolve_residency_source"]
    fn resolve_residency_source(
        context: Context, value: Borrowed, path: Borrowed, result: *mut Residency, check_root: u32,
        possible: unsafe extern "C" fn(Borrowed) -> u32,
        both: unsafe extern "C" fn(Context, Borrowed, *mut Residency, ResidencyBranch),
        visit_origins: unsafe extern "C" fn(Borrowed, Context, unsafe extern "C" fn(Context, Context, usize) -> u64) -> u64,
        next: unsafe extern "C" fn(Context) -> Borrowed,
        unknown: unsafe extern "C" fn(Context),
        append: unsafe extern "C" fn(Context, Borrowed),
        output: unsafe extern "C" fn(Context, Borrowed, *mut Residency, Borrowed) -> u32,
    ) -> u32;
}

unsafe extern "C" fn source_choice(context: Context, path: Borrowed, result: *mut Residency, branch: ResidencyBranch) {
    let mut yes = Residency::Absent;
    let mut no = Residency::Absent;
    let condition = unsafe { &*branch.condition.cast::<bounds::Condition>() };
    let path = unsafe { &*path.cast::<bounds::Clause>() };
    let (yes_path, no_path) = (condition.assume(path, true), condition.assume(path, false));
    unsafe {
        resolve_residency_source(
            context, branch.yes, ptr::from_ref(&yes_path).cast(), &mut yes, 1,
            compare_possible, source_choice, visit_residency_origins,
            visit_next_origin, set_bound_unknown, bind_concrete_origin, resolve_output_origin,
        );
        resolve_residency_source(
            context, branch.no, ptr::from_ref(&no_path).cast(), &mut no, 1,
            compare_possible, source_choice, visit_residency_origins,
            visit_next_origin, set_bound_unknown, bind_concrete_origin, resolve_output_origin,
        );
        *result = Residency::conditional(condition.clone(), yes, no);
    }
}

unsafe extern "C" fn resolve_output_origin(
    context: Context, path: Borrowed, target: *mut Residency, output: Borrowed,
) -> u32 {
    let output = unsafe { &*output.cast::<Output>() };
    let resolution = unsafe { &mut *context.cast::<SourceResolution<'_>>() };
    let key = output_source_key(output);
    if !resolution.active.insert(key.clone()) {
        return 0;
    }
    let value = output_source(output, resolution.outputs);
    let mut found = 0;
    if let Some(value) = value {
        let mut projected = Residency::Absent;
        let result = if target.is_null() { ptr::null_mut() } else { ptr::from_mut(&mut projected) };
        found = unsafe {
            resolve_residency_source(
                context, ptr::from_ref(&value).cast(), path, result, 0,
                compare_possible, source_choice, visit_residency_origins,
                visit_next_origin, set_bound_unknown, bind_concrete_origin, resolve_output_origin,
            )
        };
        if let Some(result) = unsafe { target.as_mut() } {
            result.join(&projected);
        }
    }
    unsafe { &mut *context.cast::<SourceResolution<'_>>() }.active.remove(&key);
    found
}

fn present(value: &Residency, outputs: &Outputs) -> bool {
    let mut resolution = SourceResolution { outputs, active: BTreeSet::new() };
    let path = bounds::Clause::default();
    // The empty path is viable; borrowed nodes, branches and active outputs live for this call.
    unsafe {
        resolve_residency_source(
            ptr::from_mut(&mut resolution).cast(),
            ptr::from_ref(value).cast(), ptr::from_ref(&path).cast(), ptr::null_mut(), 0,
            compare_possible, source_choice, visit_residency_origins,
            visit_next_origin, set_bound_unknown, bind_concrete_origin, resolve_output_origin,
        ) != 0
    }
}

fn evaluate(value: &Residency, outputs: &Outputs, path: &bounds::Clause) -> Residency {
    let mut resolution = SourceResolution { outputs, active: BTreeSet::new() };
    let mut result = Residency::Absent;
    unsafe {
        resolve_residency_source(
            ptr::from_mut(&mut resolution).cast(),
            ptr::from_ref(value).cast(), ptr::from_ref(path).cast(), &mut result, 1,
            compare_possible, source_choice, visit_residency_origins,
            visit_next_origin, set_bound_unknown, bind_concrete_origin, resolve_output_origin,
        );
    }
    result
}

pub(super) fn output(
    value: &mut Returned,
    function: &str,
    kind: OutputKind,
    arguments: &mut Option<SharedArguments>,
    bindings: &BTreeMap<ValueIdentity, bounds::Proof>,
) {
    visit(value, &mut Input::new(0), &mut |data, path| {
        let mut bindings=bindings.iter().map(|(id,proof)|(*id,proof.numeric_facts())).collect::<BTreeMap<_,_>>();
        for index in 0..path.depth(){let id=ValueIdentity::ElementIndex(index);bindings.insert(id,bounds::Proof::default().with_identity(id));}
        data.residency = Residency::Origins(BTreeSet::from([Origin::Output(Output {
                function: function.into(),
                kind:kind.clone(),
                fields: path.fields.clone(),
                arguments: Arc::clone(arguments.get_or_insert_with(Arc::default)),
                bindings,
            })]));
    });
}

#[repr(u32)]
enum EmptyElements { Skip, Record }

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::walk_resource_paths"]
    fn walk_resource_paths(
        context: Context, value: Context, is_owned: u32,
        residency_offset: usize, elements_offset: usize, part_stride: usize, part_payload_offset: usize,
        empty: EmptyElements,
        dataset: unsafe extern "C" fn(Context, Context, Borrowed, usize),
        maximum: unsafe extern "C" fn(Context) -> u32,
        owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        field: unsafe extern "C" fn(Context, usize) -> Context,
    );
}

unsafe extern "C" fn snapshot_dataset(context: Context, residency: Context, parts: Borrowed, count: usize) {
    let paths = unsafe { &mut *context.cast::<OutputPaths>() };
    let fields = unsafe { std::slice::from_raw_parts(parts.cast::<Part>(), count) }.to_vec();
    paths.insert(fields, unsafe { &*residency.cast::<Residency>() }.clone());
}

pub(super) fn output_paths(returned: Option<&Returned>, written: &[Option<Returned>])
    -> BTreeMap<OutputKind, OutputPaths>
{
    let returned = returned.into_iter().map(|value| (OutputKind::Returned, value));
    let written = written.iter().enumerate().filter_map(|(index, value)| {
        value.as_ref().map(|value| (OutputKind::Written(index), value))
    });
    returned.chain(written).filter_map(|(kind, value)| {
        let mut paths = OutputPaths::new();
        // Snapshot addresses are borrowed. Only the snapshot host reads through them.
        unsafe {
            walk_resource_paths(
                ptr::from_mut(&mut paths).cast(), ptr::from_ref(value).cast_mut().cast(), 0,
                std::mem::offset_of!(application::DataPayload, residency),
                std::mem::offset_of!(application::DataPayload, elements),
                std::mem::size_of::<Part>(), std::mem::align_of::<Part>(),
                EmptyElements::Record,
                snapshot_dataset, dataset_maximum, owned_availability, availability_field,
            );
        }
        (!paths.is_empty()).then_some((kind, paths))
    }).collect()
}

#[repr(u32)]
enum AvailabilityKind { Aggregate, Variant }

#[repr(C)]
struct AvailabilityNode {
    kind: AvailabilityKind,
    fields: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.residency_analysis::resolve_output_availability"]
    fn resolve_output_availability(
        source: Borrowed, value: Context, elements_offset: usize,
        owned: unsafe extern "C" fn(Borrowed) -> AvailabilityNode,
        present: unsafe extern "C" fn(Borrowed, Context) -> u32,
        maximum: unsafe extern "C" fn(Context) -> u32,
        field: unsafe extern "C" fn(Context, usize) -> Context,
        discard: unsafe extern "C" fn(Context, usize),
    ) -> u32;
}

unsafe extern "C" fn owned_availability(value: Borrowed) -> AvailabilityNode {
    let value = unsafe { &*value.cast::<owned_values::OwnedValue>() };
    AvailabilityNode {
        kind: if value.value.ty.has_variants() { AvailabilityKind::Variant } else { AvailabilityKind::Aggregate },
        fields: value.payloads.len(),
    }
}

unsafe extern "C" fn dataset_available(outputs: Borrowed, model: Context) -> u32 {
    let data = unsafe { &*model.cast::<application::Data>() };
    let outputs = unsafe { &*outputs.cast::<Outputs>() };
    u32::from(present(&data.residency, outputs))
}

unsafe extern "C" fn dataset_maximum(model: Context) -> u32 {
    unsafe { &*model.cast::<application::Data>() }.length.maximum()
}

unsafe extern "C" fn availability_field(model: Context, index: usize) -> Context {
    let value = unsafe { &mut *model.cast::<owned_values::OwnedValue>() };
    value.payloads[index].as_deref_mut().map_or(ptr::null_mut(), |value| ptr::from_mut(value).cast())
}

unsafe extern "C" fn discard_field(model: Context, index: usize) {
    let value = unsafe { &mut *model.cast::<owned_values::OwnedValue>() };
    value.payloads[index] = None;
}

pub(super) fn resolve_returned(value: &mut Option<Returned>, outputs: &Outputs) {
    let Some(model) = value.as_mut() else { return; };
    let available = unsafe {
        resolve_output_availability(
            ptr::from_ref(outputs).cast(), ptr::from_mut(model).cast(),
            std::mem::offset_of!(application::DataPayload, elements),
            owned_availability, dataset_available, dataset_maximum, availability_field, discard_field,
        )
    };
    if available == 0 {
        *value = None;
    }
}
