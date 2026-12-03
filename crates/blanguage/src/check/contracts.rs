//! 函数约束精化原参数与真实资源模型；调用点证明真实前提，不生成运行期检查。
use super::*;

#[allow(dead_code)]
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum PathKind { Field=1, Elements, Invalid }

#[repr(C)]
struct PathPart {
    begin: usize,
    end: usize,
    kind: PathKind,
}

#[repr(C)]
struct ContractPathInfo {
    parts: *mut PathPart,
    count: usize,
    root_end: usize,
    first_member: usize,
}

impl ContractPathInfo {
    fn parts(&self) -> &[PathPart] {
        if self.count == 0 { return &[]; }
        unsafe { std::slice::from_raw_parts(self.parts,self.count) }
    }

    fn first_member(&self) -> Option<usize> {
        (self.first_member != usize::MAX).then_some(self.first_member)
    }
}

// Parsing finishes before publication, and the owner frees the immutable array once.
unsafe impl Send for ContractPathInfo {}
unsafe impl Sync for ContractPathInfo {}

impl Drop for ContractPathInfo {
    fn drop(&mut self) { unsafe { release_contract_path(self.parts); } }
}

#[repr(C)]
struct ContractPathRange { next: usize, begin: usize, end: usize, present: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::read_contract_path"]
    fn read_contract_path(text: *const u8, length: usize) -> ContractPathInfo;
    #[link_name = "bootstrap.function_inputs::release_contract_path"]
    fn release_contract_path(parts: *mut PathPart);
    #[link_name = "bootstrap.function_inputs::next_contract_member"]
    fn next_contract_member(parts: *const PathPart, count: usize, start: usize, length: usize) -> ContractPathRange;
    #[link_name = "bootstrap.function_inputs::next_contract_level"]
    fn next_contract_level(parts: *const PathPart, count: usize, start: usize) -> ContractPathRange;
    #[link_name = "bootstrap.function_inputs::contract_path_is_length"]
    fn contract_path_is_length(text: *const u8, parts: *const PathPart, count: usize) -> u32;
    #[link_name = "bootstrap.function_inputs::skip_initial_contract_elements"]
    fn skip_initial_contract_elements(parts: *const PathPart, count: usize) -> usize;
}

struct ContractPath<S> {
    text: S,
    storage: ContractPathInfo,
}

#[derive(Clone, Copy)]
struct PathTail<'a> {
    text: &'a str,
    parts: &'a [PathPart],
}

impl<S: AsRef<str>> ContractPath<S> {
    fn new(text: S) -> Self {
        let input = text.as_ref();
        let storage = unsafe { read_contract_path(input.as_ptr(),input.len()) };
        Self { text, storage }
    }

    fn root(&self) -> &str { &self.text.as_ref()[..self.storage.root_end] }

    fn member_root(&self) -> &str {
        let text = self.text.as_ref();
        let end = self.storage.first_member().map_or(text.len(), |start| start - 1);
        &text[..end]
    }

    fn member_suffix(&self) -> Option<&str> {
        self.storage.first_member().map(|start| &self.text.as_ref()[start..])
    }

    // An ordinary field extends to the next dot, including any element marker.
    // Common-element selection consumes the same parts as explicit levels.
    fn members(&self) -> impl Iterator<Item = &str> + '_ {
        let text = self.text.as_ref();
        let mut next = 0;
        let parts = self.storage.parts();
        std::iter::from_fn(move || {
            let range = unsafe { next_contract_member(parts.as_ptr(),parts.len(),next,text.len()) };
            next = range.next;
            (range.present != 0).then(|| &text[range.begin..range.end])
        })
    }

    fn tail(&self) -> PathTail<'_> {
        PathTail { text: self.text.as_ref(), parts: self.storage.parts() }
    }
}

impl<'a> PathTail<'a> {
    fn text(self, part: &PathPart) -> &'a str { &self.text[part.begin..part.end] }

    fn fields(self) -> impl Iterator<Item = &'a str> + 'a {
        self.parts.iter().map(move |part| self.text(part))
    }

    fn next(self) -> Option<(&'a PathPart, Self)> {
        let (part, rest) = self.parts.split_first()?;
        Some((part, Self { parts: rest, ..self }))
    }

    fn levels(self) -> impl Iterator<Item = Self> + 'a {
        let mut next = 0;
        std::iter::from_fn(move || {
            let range = unsafe { next_contract_level(self.parts.as_ptr(),self.parts.len(),next) };
            next = range.next;
            (range.present != 0).then(|| Self { parts:&self.parts[range.begin..range.end], ..self })
        })
    }

    fn has_elements(self) -> bool {
        let first = unsafe { next_contract_level(self.parts.as_ptr(),self.parts.len(),0) };
        first.end < self.parts.len()
    }

    fn is_length(self) -> bool {
        unsafe { contract_path_is_length(self.text.as_ptr(),self.parts.as_ptr(),self.parts.len()) != 0 }
    }

    fn without_elements(self) -> Self {
        let skip = unsafe { skip_initial_contract_elements(self.parts.as_ptr(),self.parts.len()) };
        Self { parts:&self.parts[skip..], ..self }
    }
}

fn projection_fields<'a>(mut ty: &'a Ty, path: &'a [usize]) -> impl Iterator<Item = &'a str> {
    path.iter().map(move |index| {
        let (name, _, next) = &ty.fields[*index];
        ty = next;
        name.as_str()
    })
}


pub(super) fn root_lengths(
    env: &BTreeMap<String, Root>,
    definition: &Definition,
    contracts: &[FunctionContract],
) -> Result<Vec<(usize, usize)>> {
    #[repr(u32)]
    enum State { Other, Pair, InvalidKind, InvalidRoot }
    #[repr(C)]
    struct Input {
        left: usize,
        right: usize,
        state: State,
    }
    #[repr(C)]
    struct Failure {
        index: usize,
        state: State,
    }
    struct Context<'a> {
        env: &'a BTreeMap<String, Root>,
        contracts: &'a [FunctionContract],
        relations: Vec<(usize, usize)>,
    }
    unsafe extern "C" fn read(context: *mut std::ffi::c_void, index: usize) -> Input {
        let context = unsafe { &*context.cast::<Context<'_>>() };
        let contract = &context.contracts[index];
        let state = |state| Input { left: 0, right: 0, state };
        let ContractPredicate::SameLength { left, right } = &contract.predicate else {
            return state(State::Other);
        };
        if contract.kind != ContractKind::Requires {
            return state(State::InvalidKind);
        }
        let (Some(Root::Data(a, _)), Some(Root::Data(b, _))) = (context.env.get(left), context.env.get(right)) else {
            return state(State::InvalidRoot);
        };
        Input { left: *a, right: *b, state: State::Pair }
    }
    unsafe extern "C" fn publish(context: *mut std::ffi::c_void, left: usize, right: usize) {
        let context = unsafe { &mut *context.cast::<Context<'_>>() };
        context.relations.push((left, right));
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.function_inputs::collect_root_lengths"]
        fn collect_root_lengths(
            count: usize, context: *mut std::ffi::c_void,
            read: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> Input,
            publish: unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize),
        ) -> Failure;
    }
    let mut context = Context { env, contracts, relations: Vec::new() };
    let result = unsafe { collect_root_lengths(contracts.len(), std::ptr::from_mut(&mut context).cast(), read, publish) };
    let message = match result.state {
        State::InvalidKind => "same_length声明输入dataset的requires前提",
        State::InvalidRoot => "same_length需要两个dataset形参",
        State::Other | State::Pair => return Ok(context.relations),
    };
    definition.source.fail(contracts[result.index].span, "B225", message)
}
struct Length {
    root: String,
    proof: bounds::Proof,
}
fn length(
    definition: outputs::Contract<'_>,
    env: &BTreeMap<String, Binding>,
    name: &str,
    span: Span,
) -> Result<Length> {
    let proof = match env.get(name) {
        Some(Binding::ApplicationData(data)) => bounds::Proof::capture(&data.length),
        Some(Binding::DataReference(data)) => bounds::Proof::capture(&data.length),
        Some(Binding::Data(data)) => data.length.clone(),
        _ => return definition.source.fail(span, "B225", "same_length需要两个dataset形参"),
    };
    Ok(Length { root: name.into(), proof })
}
fn assume_length(name: &str, binding: &mut Binding, selected: &Length, other: &Length) {
    if name != selected.root { return; }
    match binding {
        Binding::ApplicationData(data) => data.length.proof.assume_same_length(&other.proof),
        Binding::DataReference(data) => data.data.length.proof.assume_same_length(&other.proof),
        Binding::Data(data) => data.length.assume_same_length(&other.proof),
        _ => {}
    }
}
struct Selection {
    root: String,
    components: Vec<usize>,
    value: Value,
    element_paths: Vec<Vec<usize>>,
    scope: Option<bounds::Condition>,
}
enum Resource {
    Application {
        root: String,
        handle: ValueIdentity,
        minimum: u32,
    },
    Array(u32),
    Data {
        root: String,
        binding: usize,
        minimum: u32,
    },
    Tile {
        root: String,
        minimum: u32,
    },
    Value(Selection),
}
impl Resource {
    fn domain(&self) -> IndexDomain {
        match self {
            Self::Application { handle, .. } => IndexDomain::ApplicationData(*handle),
            Self::Array(count) => IndexDomain::Fixed(*count),
            Self::Data { binding, .. } => IndexDomain::Data(*binding),
            Self::Tile { .. } => IndexDomain::Tile,
            Self::Value(value) if value.value.ty.array.is_some() => IndexDomain::Fixed(value.value.ty.values[0]),
            Self::Value(value) if value.value.ty.dataset.is_some() =>
                IndexDomain::ApplicationData(value.value.identity()),
            Self::Value(value) => IndexDomain::View(value.value.view_identity()),
        }
    }
    fn minimum(&self) -> u32 {
        match self {
            Self::Application { minimum, .. } => *minimum,
            Self::Array(count) => *count,
            Self::Data { minimum, .. } | Self::Tile { minimum, .. } => *minimum,
            Self::Value(value) if value.value.ty.array.is_some() => value.value.ty.values[0],
            Self::Value(value) if value.value.ty.dataset.is_some() => value.value.ty.values
                .first().copied().unwrap_or_else(||bounds::Proof::capture(&value.value).unsigned_minimum(1)),
            Self::Value(value) => Builder::view_length(&value.value).minimum(),
        }
    }
    fn empty(&self)->bool {
        match self {Self::Value(value)=>value.empty(),_=>false}
    }
    fn assume_nonempty(&self, name: &str, binding: &mut Binding) {
        match (self, binding) {
            (Self::Application { root, .. }, Binding::ApplicationData(data)) if root == name => {
                data.length.proof.mark_nonzero(0);
            }
            (Self::Application { root, .. }, Binding::DataReference(data)) if root == name => {
                data.data.length.proof.mark_nonzero(0);
            }
            (Self::Data { root, .. }, Binding::Data(view)) if root == name => {
                view.length.mark_nonzero(0);
            }
            (Self::Tile { root, .. }, Binding::Tile(view)) if root == name => {
                view.length.mark_nonzero(0);
            }
            (Self::Value(selection), binding) if selection.root == name => {
                selection.assume_nonempty(binding);
            }
            _ => {}
        }
    }
}
enum Predicate {
    SameLength(Length, Length),
    Prefix(Prefix),
    Contiguous(Place),
    Nonzero(Selection),
    Range(Selection, Scalar, Vec<(Bits, Bits)>),
    Nonempty(Resource),
    Index(Selection, Resource, Option<(bounds::Condition, bounds::Condition)>),
    Cleanup { value: ContractPath<String>, when: bounds::Condition, required: bounds::Condition },
}
pub(super) struct Requirement {
    predicate: Predicate,
    description: String,
}

async fn select(
    builder: &mut Builder<'_>, definition: outputs::Contract<'_>, env: &BTreeMap<String, Binding>,
    path: &ContractPath<&str>, span: Span,
) -> Result<Selection> {
    if path.tail().has_elements() {
        return unsafe { builder.world.call(select_elements(builder, definition, env, path, span)).await };
    }
    let root = path.member_root();
    let value = match env.get(root) {
        Some(Binding::Value(value)) => value,
        Some(Binding::OwnedValue(value))
            if definition.parameters().any(|parameter|
                parameter.name() == root && parameter.access() == Access::Value) => &value.value,
        _ => return definition.source.fail(span, "B225", "值约束需要按值参数或其字段；不能读取原子位置或数据集元素"),
    };
    select_value(value, path, path.members(), &definition.source, span)
}
fn select_value<'a>(
    value: &Value, path: &ContractPath<&str>, fields: impl Iterator<Item = &'a str>,
    source: &Source, span: Span,
) -> Result<Selection> {
    let mut value = value.clone();
    let mut components: Vec<_> = (0..value.regs.len()).collect();
    for field in fields {
        let (ty, indices) = member_type(&value.ty, field, source, span)
            .map_err(|error| Diagnostic {
                source: source.clone(),
                span,
                code: "B225",
                message: format!("约束字段 {}：{}", path.text, error.message),
            })?;
        let (projected,original) = value.project_components(ty,&indices,Some(&components));
        components = original.unwrap();
        value = projected;
    }
    Ok(Selection {
        root: path.root().into(),components,value,element_paths:Vec::new(),scope:None,
    })
}

pub(super) fn selected_data<'a>(binding:&'a Binding,paths:&[Vec<usize>])->Option<&'a application::Data> {
    let(first,rest)=paths.split_first()?;
    let mut data=match binding {
        Binding::ApplicationData(data) if first.is_empty()=>data,
        Binding::DataReference(data) if first.is_empty()=>&data.data,
        Binding::OwnedValue(value)=>view::owned_data_at(value,first)?,
        _=>return None,
    };
    for path in rest {data=application::model_data(data.elements.known(),path)?;}
    Some(data)
}
fn selected_data_mut<'a>(binding:&'a mut Binding,paths:&[Vec<usize>])->Option<&'a mut application::Data> {
    let(first,rest)=paths.split_first()?;
    let mut data=match binding {
        Binding::ApplicationData(data) if first.is_empty()=>data,
        Binding::DataReference(data) if first.is_empty()=>&mut data.data,
        Binding::OwnedValue(value)=>view::owned_data_at_mut(value,first)?,
        _=>return None,
    };
    for path in rest {data=application::model_data_mut(data.elements.known_mut(),path)?;}
    Some(data)
}
impl Selection {
    fn empty(&self) -> bool {
        self.scope.as_ref().is_some_and(|scope| scope.boolean_constant() == Some(false))
    }

    fn assume_empty_scope(&self,binding:&mut Binding) {
        fn empty(data:&mut application::Data)->bounds::Proof {
            let mut zero=data.length.clone();zero.constant=Some(vec![0]);
            let proof=bounds::Proof::capture(&zero);
            data.length.proof.assume_same_length(&proof);proof
        }
        fn owned(value:&mut owned_values::OwnedValue,path:&[usize]) {
            if let Some(data)=view::owned_data_at_mut(value,path) {
                let proof=empty(data);
                let mut ty=&value.value.ty;let mut offset=0;
                for field in path {let(_,at,next)=&ty.fields[*field];offset+=*at;ty=next;}
                offset+=ty.components[1].1;
                let component=value.value.ty.components.iter().position(|(_,at)|*at==offset).unwrap();
                let mut length=value.value.projected_proof(&[component]);length.assume_same_length(&proof);
                value.value.proof.assign(&[component],value.value.regs.len(),length);
            }
        }
        let Some((last,parents))=self.element_paths.split_last()else{return;};
        if parents.is_empty() {
            if let Binding::OwnedValue(value)=binding {owned(value,last);}
            else if let Some(data)=selected_data_mut(binding,&self.element_paths){empty(data);}
        }else if let Some(data)=selected_data_mut(binding,parents)
            && let Some(returns::Returned::OwnedValue(value))=data.elements.known_mut() {owned(value,last);}
    }
    fn assume_owned_nonempty(&self,value:&mut owned_values::OwnedValue,component:usize) {
        value.value.proof.mark_nonzero(component);
        if self.value.ty.dataset.is_some() {
            let identity=self.value.identity();
            value.resources_mut(&mut |data| {
                if data.root.identity()==identity {data.length.proof.mark_nonzero(0);}
            });
        }
    }
    fn assume_nonempty(&self,binding:&mut Binding) {
        if self.value.ty.array.is_some() {
            if self.value.ty.values[0]==0 {self.assume_empty_scope(binding);}
            return;
        }
        let component=self.components[if self.value.ty.dataset.is_some(){1}else{2}];
        if !self.element_paths.is_empty() {
            if let Some(data)=selected_data_mut(binding,&self.element_paths) {
                if let Some(model)=data.elements.known_mut(){match model {
                    returns::Returned::OwnedValue(value)=>self.assume_owned_nonempty(value,component),
                    model=>{if let Some(value)=model.view_value_mut(){value.proof.mark_nonzero(component);}},
                }}
            }
            return;
        }
        match binding {
            Binding::Value(value)=>value.proof.mark_nonzero(component),
            Binding::OwnedValue(value)=>{
                value.value.proof=bounds::Proof::capture(&value.value);
                self.assume_owned_nonempty(value,component);
            },
            _=>{},
        }
    }
    fn assumed_value<'a>(&self,binding:&'a mut Binding)->Option<&'a mut Value> {
        if !self.element_paths.is_empty(){return selected_data_mut(binding,&self.element_paths)?.elements.known_mut()?.view_value_mut();}
        match binding {
            Binding::Value(value)=>Some(value),
            Binding::OwnedValue(value)=>{value.value.proof=bounds::Proof::capture(&value.value);Some(&mut value.value)},
            _=>None,
        }
    }
}
fn field_path(mut ty: &Ty, path: PathTail<'_>, source: &Source, span: Span) -> Result<Vec<usize>> {
    let mut result = Vec::new();
    for field in path.fields().filter(|field| !field.is_empty()) {
        let Some(index) = ty.fields.iter().position(|(name, ..)| name == field) else {
            return source.fail(span, "B225", format!("共同元素资源路径需要实际dataset字段：{}", path.text));
        };
        result.push(index);
        ty = &ty.fields[index].2;
    }
    Ok(result)
}
// The source contract names the finite common-element input paths.
// Materialize only those physical values in the original argument model;
// caller-only descendant facts do not add or renumber formal input slots.
pub(super) async fn element_input_paths(builder:&mut Builder<'_>,definition:outputs::Contract<'_>,env:&mut BTreeMap<String,Binding>,declared:Option<&BTreeMap<residency::Input,(usize,usize)>>)->Result<BTreeSet<residency::Input>> {
    let mut inputs=BTreeSet::new();
    for(parameter,p)in definition.parameters().enumerate(){
        let Some(binding)=env.get_mut(p.name())else{continue;};
        let roots=match &*binding{
            Binding::ApplicationData(_)|Binding::DataReference(_)=>vec![Vec::new()],
            Binding::OwnedValue(value)=>view::resource_paths(&value.value.ty),
            _=>Vec::new(),
        };
        for fields in roots{
            if let Some(data)=selected_data_mut(binding,std::slice::from_ref(&fields)){
                if data.elements.known().is_none(){data.elements=application::ElementFacts::Known(unsafe { builder.world.call(builder.element_model(&data.ty,&data.elements,(&data.residency,&[]),definition.span())).await }?);}
                inputs.insert(residency::Input{parameter,fields:fields.into_iter().map(residency::Part::Field).chain([residency::Part::Elements]).collect()});
            }
        }
    }
    for contract in definition.contracts(){
        let paths:Vec<&str>=match &contract.predicate {
            ContractPredicate::Nonzero(path)|ContractPredicate::Nonempty(path)|ContractPredicate::Contiguous(path)=>vec![path],
            ContractPredicate::Index{value,resource}=>vec![value,resource],
            ContractPredicate::SameLength{left,right}=>vec![left,right],
            ContractPredicate::Initialized{value,..}|ContractPredicate::Cleanup{value,..}|ContractPredicate::Range{value,..}=>vec![value],
            ContractPredicate::Prefix{data,count,field}=>vec![data,count,field],
            ContractPredicate::Memory(_)=>Vec::new(),
        };
        for path in paths{
            let path = ContractPath::new(path);
            if !path.tail().has_elements() { continue; }
            let root = path.root();
            let mut levels = path.tail().levels();
            let fields = levels.next().unwrap();
            let mut descendants = levels.enumerate().peekable();
            let parameter=definition.parameters().position(|p|p.name()==root).ok_or_else(||Diagnostic{source:definition.source.clone(),span:contract.span,code:"B225",message:"共同元素合同需要实际输入参数".into()})?;
            let binding=env.get_mut(root).unwrap();
            let first=match &*binding{
                Binding::OwnedValue(value)=>field_path(&value.value.ty,fields,&definition.source,contract.span)?,
                Binding::ApplicationData(_)|Binding::DataReference(_)if fields.parts.is_empty()=>Vec::new(),
                _=>return definition.source.fail(contract.span,"B225","[*]需要实际CPU dataset输入及其共同元素模型"),
            };
            let (projection,projected_ty)=match &*binding{Binding::DataReference(reference)=>(reference.projection.clone(),Some(reference.element_layout().1.clone())),_=>(Vec::new(),None)};
            let Some(mut data)=selected_data_mut(binding,std::slice::from_ref(&first))else{return definition.source.fail(contract.span,"B225","[*]需要实际dataset字段");};
            let mut input=residency::Input{parameter,fields:first.into_iter().map(residency::Part::Field).chain([residency::Part::Elements]).collect()};
            while let Some((level, fields)) = descendants.next() {
                if data.elements.known().is_none(){data.elements=application::ElementFacts::Known(unsafe { builder.world.call(builder.element_model(&data.ty,&data.elements,(&data.residency,&[]),definition.span())).await }?);}
                inputs.insert(input.clone());
                if descendants.peek().is_none() { break; }
                let logical=if level==0{projected_ty.as_ref().unwrap_or(&data.ty)}else{&data.ty};
                let fields=field_path(logical,fields,&definition.source,contract.span)?;
                let actual=if level==0{projection.iter().chain(&fields).copied().collect::<Vec<_>>()}else{fields.clone()};
                input.fields.extend(fields.into_iter().map(residency::Part::Field));input.fields.push(residency::Part::Elements);
                let Some(next)=application::model_data_mut(data.elements.known_mut(),&actual)else{return definition.source.fail(contract.span,"B225","[*]需要所选共同元素中的实际dataset字段");};data=next;
            }
        }
    }
    for input in declared.into_iter().flat_map(BTreeMap::keys){
        let Some(binding)=env.get_mut(&definition.parameter_name(input.parameter))else{continue;};
        let depth=input.depth();
        let mut paths=input.fields.split(|part|matches!(part,residency::Part::Elements)).take(depth)
            .map(|fields|fields.iter().filter_map(|part|match part{residency::Part::Field(field)=>Some(*field),_=>None}).collect::<Vec<_>>()).collect::<Vec<_>>();
        if let Binding::DataReference(reference)=&*binding && let Some(path)=paths.get_mut(1){path.splice(0..0,reference.projection.iter().copied());}
        for end in 1..=paths.len(){if let Some(data)=selected_data_mut(binding,&paths[..end]) && data.elements.known().is_none(){
            data.elements=application::ElementFacts::Known(unsafe { builder.world.call(builder.element_model(&data.ty,&data.elements,(&data.residency,&[]),definition.span())).await }?);
        }}
        inputs.insert(input.clone());
    }
    Ok(inputs)
}
async fn select_elements(builder:&mut Builder<'_>,definition:outputs::Contract<'_>,env:&BTreeMap<String,Binding>,path:&ContractPath<&str>,span:Span)->Result<Selection> {
    let root = path.root();
    let source = &definition.source;
    let mut levels = path.tail().levels().peekable();
    let fields = levels.next().unwrap();
    if !definition.parameters().any(|p|p.name()==root&&matches!(p.access(),Access::Value|Access::Read|Access::InOut)) {
        return source.fail(span,"B225","共同元素约束需要读取实际普通CPU dataset输入");
    }
    let Some(binding)=env.get(root)else{return source.fail(span,"B225","共同元素约束需要实际dataset参数");};
    let(mut model,mut ty,mut paths,mut scope,projection)=match binding {
        Binding::Data(view)if fields.parts.is_empty()=>{
            let ty=&builder.program.buffers[view.binding].ty;
            let mut model=unsafe { builder.world.call(builder.unknown_element_model(ty,(&residency::Residency::default(),&[]))).await }?;
            let words=ty.components.iter().map(|(_,at)|*at).collect::<Vec<_>>();
            if let Some(common)=builder.common_element_proof((view.binding,0),&words,builder.memory_regions.get(&view.binding).map(|(_,writes)|writes))&&let Some(value)=model.view_value_mut(){value.proof.constrain_common_ranges(&common,ty.components.len());}
            let scope=if view.length.unsigned_maximum(0)==0{bounds::Condition::constant(false)}else if view.length.unsigned_minimum(0)!=0{bounds::Condition::constant(true)}else{bounds::Condition::nonzero_proof(&view.length,0)};
            (model,ty.clone(),vec![Vec::new()],scope,view.projection.clone())
        },
        _=>{
            let first_path=match binding {
                Binding::OwnedValue(value)=>field_path(&value.value.ty,fields,source,span)?,
                Binding::ApplicationData(_)|Binding::DataReference(_)if fields.parts.is_empty()=>Vec::new(),
                _=>return source.fail(span,"B225","[*]需要实际CPU dataset存储及其共同元素模型"),
            };
            let paths=vec![first_path];let Some(data)=selected_data(binding,&paths)else{return source.fail(span,"B225","[*]需要实际dataset字段");};
            let projection=match binding{Binding::DataReference(reference)=>reference.projection.clone(),_=>Vec::new()};
            (unsafe { builder.world.call(builder.element_model(&data.ty,&data.elements,(&data.residency,&[]),span)).await }?,data.ty.clone(),paths,bounds::Condition::nonzero_value(&data.length),projection)
        },
    };
    let mut projection = projection.as_slice();
    let final_fields = loop {
        let fields = levels.next().unwrap();
        if levels.peek().is_none() { break fields; }

        let projected = projection.iter().fold(&ty, |ty, i| &ty.fields[*i].2);
        let mut selected = projection.to_vec();
        selected.extend(field_path(projected, fields, source, span)?);
        let Some(next)=application::model_data(Some(&model),&selected)else{return source.fail(span,"B225","[*]需要所选共同元素中的实际dataset字段");};
        paths.push(selected);
        scope=scope.logical(bounds::Condition::nonzero_value(&next.length),false);
        let next_ty=next.ty.clone();
        model=unsafe { builder.world.call(builder.element_model(&next.ty,&next.elements,(&next.residency,&[]),span)).await }?;
        ty=next_ty;
        projection=&[];
    };
    let Some(value)=model.view_value()else{return source.fail(span,"B225","约束需要所选共同元素的实际值或字段");};
    let fields = projection_fields(&ty, projection).chain(final_fields.fields());
    let mut selection = select_value(value, path, fields, source, span)?;
    selection.element_paths=paths;selection.scope=Some(scope);Ok(selection)
}

pub(super) fn validate_nonzero_type(ty: &Ty, source: &Source, span: Span) -> Result<()> {
    if !(ty.is_numeric() || ty.is_c_function())
        || !ty.components.first().is_some_and(|(scalar, _)| scalar.is_integer()) {
        return source.fail(span, "B225", "nonzero 需要整数标量／向量或cfn函数地址的按值参数／字段");
    }
    Ok(())
}
pub(super) fn validate_nonzero_input<'a>(path: &str,
    input: &impl Fn(&str) -> Option<(Access, &'a Ty)>, source: &Source, span: Span,
) -> Result<()> {
    let path = ContractPath::new(path);
    let Some((Access::Value, ty)) = input(path.member_root()) else {
        return source.fail(span, "B225", "nonzero需要实际按值输入或其字段");
    };
    let ty = path.members().try_fold(Cow::Borrowed(ty), |ty, field| member_type_only(ty, field, source, span))?;
    validate_nonzero_type(&ty, source, span)
}
pub(super) async fn prove_c_inputs(builder: &Builder<'_>, contract: outputs::Contract<'_>,
    inputs: &BTreeMap<String, Value>, span: Span,
) -> Result<()> {
    let requirements = contract.nonzero_inputs().map(|(path, at)| {
        let selected = ContractPath::new(path.as_str());
        let value = inputs.get(selected.member_root()).ok_or_else(|| Diagnostic {
            source: contract.source.clone(), span: at, code: "B225",
            message: "nonzero需要实际按值输入或其字段".into(),
        })?;
        let selection = select_value(value, &selected, selected.members(), contract.source, at)?;
        validate_nonzero_type(&selection.value.ty, contract.source, at)?;
        Ok(Requirement { predicate: Predicate::Nonzero(selection),
            description: format!("requires nonzero({path})") })
    }).collect::<Result<Vec<_>>>()?;
    unsafe { builder.world.call(prove(builder, &requirements, span)).await }
}

async fn resource(
    builder: &mut Builder<'_>,
    definition: outputs::Contract<'_>,
    env: &BTreeMap<String, Binding>,
    path: &str,
    span: Span,
) -> Result<Resource> {
    match env.get(path) {
        Some(Binding::DataReference(data))=>{
            return Ok(Resource::Application{root:path.into(),handle:data.root.identity(),minimum:data.length.minimum()});
        }
        Some(Binding::ApplicationData(data)) => {
            return Ok(Resource::Application {
                root: path.into(),
                handle: data.root.identity(),
                minimum: data.length.minimum(),
            });
        }
        Some(Binding::Texture(reference)) => {
            if let Some(count) = reference.shape(builder.program) {
                return Ok(Resource::Array(count));
            }
        }
        Some(Binding::Data(view)) => {
            return Ok(Resource::Data {
                root: path.into(),
                binding: view.binding,
                minimum: view.length.unsigned_minimum(0),
            });
        }
        Some(Binding::Tile(view)) => {
            return Ok(Resource::Tile {
                root: path.into(),
                minimum: view.length.unsigned_minimum(0),
            });
        }
        _ => {}
    }
    // 固定长度只来自类型；原子／独占借用的数组约束不读取其内容。
    let path = ContractPath::new(path);
    let field = path.member_suffix();
    let ty = match env.get(path.member_root()) {
        Some(Binding::AtomicBorrow(place)) => Some(place.ty()),
        Some(Binding::Owned(owner)) => Some(owner.place.ty()),
        Some(Binding::OwnedValue(owner)) => Some(&owner.value.ty),
        _ => None,
    };
    if let Some(ty) = ty {
        let selected = if let Some(field) = field {
            ty.field(field).map(|(_, ty)| ty)
        } else {
            Some(ty)
        };
        if let Some(ty) = selected
            && ty.array.is_some()
        {
            return Ok(Resource::Array(ty.values[0]));
        }
    }
    let selection = unsafe { builder.world.call(select(builder, definition, env, &path, span)).await }?;
    if selection.value.ty.array.is_some() && selection.element_paths.is_empty() {
        return Ok(Resource::Array(selection.value.ty.values[0]));
    }
    if selection.value.ty.array.is_none() && selection.value.ty.dataset.is_none() && selection.value.ty.view.is_none() {
        return definition.source.fail(
            span,
            "B225",
            "资源约束需要 dataset、tile 或不可变 view 参数／字段",
        );
    }
    Ok(Resource::Value(selection))
}

enum Prefix {
    Application { count:String, word:u32, known:view::Borrow, required:view::Borrow },
    Domain(PrefixRelation),
}
#[repr(u32)]
enum CallBindingKind { Missing, Domain, Application }

#[repr(C)]
struct CallLayout {
    kind: CallBindingKind,
    value: *const Ty,
    application: *const application::Data,
    binding: u64,
    offset: u32,
    bytes: u32,
    readable_count: u32,
}

#[repr(u32)]
enum CounterProjection { Length, Swizzle }

#[repr(u32)]
enum CallPrefixKind { Missing, Alias, InvalidCounter, Member, Domain, Application }

#[repr(C)]
struct CallPrefix {
    row: prefix::PrefixRow,
    application: *const application::Data,
    member_type: *const Ty,
    member_name: prefix::ContractText,
    kind: CallPrefixKind,
    issue: crate::ir::MemberIssue,
}

#[repr(C)]
struct CallPrefixHost {
    members: crate::ir::MemberHost,
    layout: unsafe extern "C" fn(*const std::ffi::c_void, prefix::ContractText) -> CallLayout,
    component_offset: unsafe extern "C" fn(*const Ty, u32) -> u32,
    materialize: unsafe extern "C" fn(*mut std::ffi::c_void, *const Ty, CounterProjection, u32) -> *const Ty,
    counter_type: unsafe extern "C" fn(*const Ty) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::bind_call_prefix"]
    fn bind_call_prefix(data: prefix::ContractText, count: prefix::ContractText, field: prefix::ContractText,
        context: *mut std::ffi::c_void, host: CallPrefixHost) -> CallPrefix;
}

struct CallPrefixInput<'a, 'w> {
    builder: &'a Builder<'w>,
    bindings: &'a BTreeMap<String, Binding>,
    projected: Option<Ty>,
}

unsafe extern "C" fn call_prefix_layout(context: *const std::ffi::c_void, name: prefix::ContractText) -> CallLayout {
    let input = unsafe { &*context.cast::<CallPrefixInput<'_, '_>>() };
    let (data, offset, value) = match input.bindings.get(unsafe { name.as_str() }) {
        Some(Binding::Data(view)) => {
            let (offset, value) = input.builder.dataset_layout(view);
            let single = input.builder.program.buffers[view.binding].count == Some(1);
            return CallLayout { kind: CallBindingKind::Domain, value, application: std::ptr::null(),
                binding: view.binding as u64, offset, bytes: value.size,
                readable_count: u32::from(single && view.access.reads()) };
        }
        Some(Binding::DataReference(reference)) => {
            let (offset, value) = reference.element_layout();
            (&reference.data, offset, value)
        }
        Some(Binding::ApplicationData(data)) => (data, 0, &data.ty),
        _ => return CallLayout { kind: CallBindingKind::Missing, value: std::ptr::null(), application: std::ptr::null(),
            binding: 0, offset: 0, bytes: 0, readable_count: 0 },
    };
    CallLayout { kind: CallBindingKind::Application, value, application: data, binding: 0, offset, bytes: value.size,
        readable_count: u32::from(data.count == Some(1) && data.access.reads()) }
}

unsafe extern "C" fn call_prefix_component(value: *const Ty, lane: u32) -> u32 {
    unsafe { &*value }.components[lane as usize].1
}

unsafe extern "C" fn call_prefix_materialize(context: *mut std::ffi::c_void, value: *const Ty,
    projection: CounterProjection, count: u32) -> *const Ty {
    let ty = match projection {
        CounterProjection::Length => Ty::scalar(Scalar::U32),
        CounterProjection::Swizzle => Ty::vector(unsafe { &*value }.components[0].0, count as usize),
    };
    unsafe { &mut *context.cast::<CallPrefixInput<'_, '_>>() }.projected.insert(ty)
}

fn prefix_requirement(builder: &Builder<'_>, definition: outputs::Contract<'_>, env: &BTreeMap<String, Binding>,
    resources: &BTreeMap<ValueIdentity, bounds::Proof>, data: &str, count: &str, field: &str, span: Span) -> Result<Prefix> {
    let mut input = CallPrefixInput { builder, bindings: env, projected: None };
    let host = CallPrefixHost { members: crate::ir::member_host(), layout: call_prefix_layout,
        component_offset: call_prefix_component, materialize: call_prefix_materialize, counter_type: prefix::counter_type };
    let result = unsafe {
        bind_call_prefix(data.into(), count.into(), field.into(), std::ptr::from_mut(&mut input).cast(), host)
    };
    match result.kind {
        CallPrefixKind::Missing => definition.source.fail(span, "B192", "前缀域约束需要命名dataset参数"),
        CallPrefixKind::Alias => definition.source.fail(span, "B192", "前缀域约束需要独立形状1资源中的u32计数字段"),
        CallPrefixKind::InvalidCounter => definition.source.fail(span, "B192", "requires prefix需要可读独立形状1资源中的u32计数字段"),
        CallPrefixKind::Member => member_issue(result.issue, unsafe { &*result.member_type },
            unsafe { result.member_name.as_str() }, &definition.source, span),
        CallPrefixKind::Domain => Ok(Prefix::Domain(result.row.into())),
        CallPrefixKind::Application => {
            let word = PrefixRelation::from(result.row).count.word;
            let counter = unsafe { &*result.application };
            let parameter = definition.parameters().position(|p| p.name() == data).unwrap();
            let required = resources[&ValueIdentity::ResourceParameter(parameter, 0)].view_borrow(0);
            Ok(Prefix::Application { count: count.into(), word,
                known: counter.prefixes.get(&word).cloned().unwrap_or_default(), required })
        }
    }
}

pub(super) async fn resolve(
    builder: &mut Builder<'_>,
    definition: outputs::Contract<'_>,
    lexical: &LexicalScope,
    env: &BTreeMap<String, Binding>,
    resources: &BTreeMap<ValueIdentity,bounds::Proof>,
) -> Result<Vec<Requirement>> {
    unsafe { builder.world.call(definition.validate_source(builder.world)).await }?;
    let mut result = Vec::new();
    for contract in definition.contracts() {
        if matches!(contract.predicate, ContractPredicate::Initialized { .. }) {
            continue;
        }
        if contract.kind != ContractKind::Requires {
            return definition.source.fail(
                contract.span,
                "B225",
                "普通／cooperative 函数当前只接受 requires 值约束，不接受 ensures",
            );
        }
        let (predicate, description) = match &contract.predicate {
            ContractPredicate::SameLength { left, right } => (
                Predicate::SameLength(length(definition, env, left, contract.span)?, length(definition, env, right, contract.span)?),
                format!("same_length({left},{right})"),
            ),
            ContractPredicate::Memory(_)=>return definition.source.fail(contract.span,"B225","memory只用于外部C声明或cfn，普通B正文沿实际访问推导"),
            ContractPredicate::Contiguous(path) => (
                Predicate::Contiguous(unsafe { builder.world.call(reference(builder, definition, env, path, contract.span)).await }?),
                format!("contiguous({path})"),
            ),
            ContractPredicate::Cleanup { value, condition } => {
                let inputs=unsafe { builder.world.call(outputs::condition_inputs(builder,definition,env,condition)).await }?;
                let when=unsafe { builder.world.call(outputs::expression(builder,definition,condition,&inputs,None,contract.span,Some(&Ty::scalar(Scalar::Bool)))).await }?;
                let path = ContractPath::new(value.clone());
                let(model,active)=unsafe { builder.world.call(cleanup_selection(builder,definition,env,&path,contract.span)).await }?;
                let required=unsafe { builder.world.call(cleanup_condition(builder,model,active,contract.span)).await }?;
                (Predicate::Cleanup{value:path,when:bounds::Condition::of(&when),required},format!("cleanup({value})"))
            },
            ContractPredicate::Nonzero(path) => {
                let selected = ContractPath::new(path.as_str());
                let selection = unsafe { builder.world.call(select(builder, definition, env, &selected, contract.span)).await }?;
                validate_nonzero_type(&selection.value.ty, &definition.source, contract.span)?;
                (Predicate::Nonzero(selection), format!("nonzero({path})"))
            }
            ContractPredicate::Range { value, intervals } => {
                let selected = ContractPath::new(value.as_str());
                let selection = unsafe { builder.world.call(select(builder, definition, env, &selected, contract.span)).await }?;
                let scalar = bounds::range_scalar(&selection.value.ty, &definition.source, contract.span)?;
                let constants = unsafe { builder.world.call(outputs::range_constants(builder.world,definition,lexical,Some(scalar),intervals,contract.span)).await }?;
                let intervals = bounds::numeric_intervals(scalar, constants.iter().map(|(a,b)| (a.bits[0],b.bits[0])), &definition.source, contract.span)?;
                (Predicate::Range(selection, scalar, intervals), format!("range({value})"))
            }
            ContractPredicate::Nonempty(path) => (
                Predicate::Nonempty(unsafe { builder.world.call(resource(builder, definition, env, path, contract.span)).await }?),
                format!("nonempty({path})"),
            ),
            ContractPredicate::Index {
                value,
                resource: path,
            } => {
                let selected = ContractPath::new(value.as_str());
                let selection = unsafe { builder.world.call(select(builder, definition, env, &selected, contract.span)).await }?;
                if !selection.value.ty.is_numeric()
                    || !matches!(
                        selection.value.ty.components.first(),
                        Some((Scalar::U32, _))
                    )
                {
                    return definition.source.fail(
                        contract.span,
                        "B225",
                        "index 需要 u32 标量或向量的按值参数／字段",
                    );
                }
                let resource = unsafe { builder.world.call(resource(builder, definition, env, path, contract.span)).await }?;
                let target = match &resource { Resource::Value(value) => Some(value), _ => None };
                if target.is_some_and(|value| !value.element_paths.is_empty())
                    && !target.is_some_and(|value| selection.root == value.root && selection.element_paths == value.element_paths)
                {
                    return definition.source.fail(contract.span, "B225", "共同元素index的值与资源需要同一dataset元素作用域");
                }
                let scope = if !selection.element_paths.is_empty()
                    && target.is_none_or(|value| value.element_paths.is_empty()) {
                    Some((selection.scope.as_ref().unwrap().clone(), unsafe { builder.world.call(nonempty_condition(builder, definition, env, &resource, contract.span)).await }?))
                } else { None };
                (
                    Predicate::Index(selection, resource, scope),
                    format!("index({value},{path})"),
                )
            }
            ContractPredicate::Prefix { data,count,field } => (
                Predicate::Prefix(prefix_requirement(builder,definition,env,resources,data,count,field,contract.span)?),
                format!("prefix({data},{count}.{field})"),
            ),
            ContractPredicate::Initialized { .. } => unreachable!(),
        };
        result.push(Requirement {
            predicate,
            description: match definition.name(){Some(name)=>format!("{name} 的 requires {description}"),None=>format!("requires {description}")},
        });
    }
    Ok(result)
}

async fn holds(builder:&Builder<'_>,requirement:&Requirement,span:Span)->Result<bool>{
    Ok(match &requirement.predicate {
            Predicate::Prefix(Prefix::Application{known,required,..})=>prefix::covers(known,required,&builder.path),
            Predicate::Prefix(Prefix::Domain(relation))=>prefix::holds_domain(builder,*relation),
            Predicate::Cleanup{when,required,..}=>builder.condition_truth(&when.clone().negate().logical(required.clone(),true),None)==Some(true),
            Predicate::SameLength(left, right) => builder.length_proofs_equal(&left.proof, &right.proof),
            Predicate::Contiguous(place) => unsafe { builder.world.call(builder.reference_is_contiguous(place, span)).await }?,
            Predicate::Nonzero(selection) => selection.empty() || builder.condition_truth(&bounds::Condition::nonzero_value(&selection.value),None)==Some(true),
            Predicate::Range(selection, scalar, intervals) => {
                selection.empty() || if scalar.is_float() {
                    let required = bounds::Condition::range_value(&selection.value, *scalar, |_| intervals.iter().copied());
                    let values = bounds::Condition::range_value(&selection.value, *scalar, |component| selection.value.component_ranges(component).to_pairs());
                    required.covers(&values.logical(bounds::Condition::guard(builder.residency_path()), false))
                } else {
                    let proof = builder.path_proof(&selection.value.ty, bounds::Proof::capture(&selection.value));
                    (0..selection.value.regs.len()).all(|component| proof.holds_range(component, *scalar, intervals,(0,0)))
                }
            }
            Predicate::Nonempty(resource) => {
                resource.empty() || builder.resource_minimum(resource.domain(), resource.minimum()) != 0
            }
            Predicate::Index(selection, resource, _) => {
                let value = &selection.value;
                let length = match resource {
                    Resource::Value(target) if target.value.ty.dataset.is_some() => Some(target.value.projected_proof(&[1])),
                    Resource::Value(target) if target.value.ty.view.is_some() => Some(target.value.projected_proof(&[2])),
                    _ => None,
                };
                selection.empty() || (0..value.regs.len()).all(|i| {
                    builder.index_in(
                        &Value {
                            proof: value.projected_proof(&[i]),
                            literal: false,
                            ty: Ty::scalar(Scalar::U32),
                            regs: vec![value.regs[i]],
                            uniform: value.uniform,
                            constant: value.constant.as_ref().map(|v| vec![v[i]]),
                        },
                        resource.domain(),
                        resource.minimum(),
                        length.as_ref(),
                    )
                })
            }
        })
}

pub(super) async fn prove(builder: &Builder<'_>, requirements: &[Requirement], span: Span) -> Result<()> {
    for requirement in requirements {

        if !unsafe { builder.world.call(holds(builder,requirement,span)).await }? {
            return builder.fail(
                span,
                "B226",
                format!("调用前尚未证明 {}", requirement.description),
            );
        }
    }
    Ok(())
}
pub(super) async fn assume(builder:&mut Builder<'_>,definition:outputs::Contract<'_>,env:&mut BTreeMap<String,Binding>,requirements:&[Requirement])->Result<()> {
    for requirement in requirements {
        if let Predicate::Cleanup{value,when,required}=&requirement.predicate{
            builder.path=when.clone().negate().logical(required.clone(),true).assume(&builder.path,true);
            unsafe { builder.world.call(mark_cleanup_selection(builder,env,value,when.clone(),definition.span())).await }?;continue;
        }
        if let Predicate::Index(_,_,Some((scope,nonempty)))=&requirement.predicate{
            builder.path=scope.clone().negate().logical(nonempty.clone(),true).assume(&builder.path,true);
        }
        assume_values(env,requirement);
    }
    Ok(())
}
fn assume_values(env:&mut BTreeMap<String,Binding>,requirement:&Requirement){
        for (name, binding) in env.iter_mut() {
            match &requirement.predicate {
                Predicate::SameLength(left, right) => {
                    assume_length(name, binding, left, right);
                    assume_length(name, binding, right, left);
                }
                Predicate::Prefix(Prefix::Application{count,word,required,..})=>{
                    if name==count {application::each_binding_data(binding,&mut|_,_,data|{data.prefixes.field(*word).union(required);});}
                },
                Predicate::Prefix(Prefix::Domain(_))|Predicate::Contiguous(_)|Predicate::Cleanup{..} => {}
                Predicate::Nonzero(selection) => {
                    if selection.root == *name && let Some(value)=selection.assumed_value(binding) {
                        for component in &selection.components {value.proof.mark_nonzero(*component);}
                    }
                }
                Predicate::Range(selection, _, intervals) => {
                    if selection.root == *name && let Some(value) = selection.assumed_value(binding) {
                        for component in &selection.components { value.proof.constrain_range(*component, intervals); }
                    }
                }
                Predicate::Nonempty(resource) => resource.assume_nonempty(name, binding),
                Predicate::Index(selection, resource, scope) => {
                    if selection.root == *name && let Some(value) = selection.assumed_value(binding) {
                        for component in &selection.components {
                            value.proof.mark_domain(*component, resource.domain());
                        }
                    }
                    if scope.is_none() { resource.assume_nonempty(name, binding); }
                }
            }
        }
}

async fn reference(
    builder: &Builder<'_>,
    definition: outputs::Contract<'_>,
    env: &BTreeMap<String, Binding>,
    path: &str,
    span: Span,
) -> Result<Place> {
    let path = ContractPath::new(path);
    let root = path.member_root();
    if !definition.parameters().any(|param| {
        param.name() == root
            && matches!(param.access(), Access::Write | Access::InOut)
    }) {
        return definition.source.fail(
            span,
            "B225",
            "contiguous需要write／inout普通位置参数或其字段",
        );
    }
    let Some(Binding::Owned(owner)) = env.get(root) else {
        return definition
            .source
            .fail(span, "B225", "contiguous需要实际的位置借用");
    };
    let mut place = owner.place.clone();
    for field in path.members() {
        let (ty, components) = member_type(place.ty(), field, builder.scope.source(), span)?;
        place = place.project(ty, &components);
    }
    Ok(place)
}

// Layout is stable under payload writes. Its sole assumption source is the current
// function's declared requires, so recursion needs no new inference registry or pass.
pub(super) async fn contiguous_assumed(
    builder: &Builder<'_>,
    parameter: usize,
    words: &[u32],
    ty: &Ty,
    span: Span,
) -> Result<bool> {
    let Some(instance) = builder.scope.function() else { return Ok(false); };
    let definition = &instance.definition;
    let param=unsafe { builder.world.call(instance.parameter(builder.world,definition.function.params().at(parameter))).await }?;
    for contract in instance.contracts() {
        let ContractPredicate::Contiguous(path) = &contract.predicate else {
            continue;
        };
        if contract.kind != ContractKind::Requires {
            continue;
        }
        let path = ContractPath::new(path);
        if path.member_root() != param.name {
            continue;
        }
        let mut selected = unsafe { builder.world.call(cooperative::parameter_type(builder.world,&param,(&definition.source,&definition.module,&definition.imports,definition.function.kind()),builder.program.target)).await }?;
        let mut guaranteed = selected
            .components
            .iter()
            .map(|(_, offset)| *offset)
            .collect::<Vec<_>>();
        for field in path.members() {
            let (next, components) = member_type(&selected, field, builder.scope.source(), span)?;
            guaranteed = components.iter().map(|i| guaranteed[*i]).collect();
            selected = next;
        }
        let Some(positions) = words
            .iter()
            .map(|word| guaranteed.iter().position(|candidate| candidate == word))
            .collect::<Option<Vec<_>>>()
        else {
            continue;
        };
        let first = selected.components[positions[0]].1;
        if selected.align % ty.align == 0
            && first % ty.align == 0
            && positions
                .iter()
                .zip(&ty.components)
                .all(|(position, (_, offset))| {
                    selected.components[*position].1.checked_sub(first) == Some(*offset)
                })
        {
            return Ok(true);
        }
    }
    Ok(false)
}

// The selected values are the original input snapshots and owned metadata.
// Expanding a contract neither calls F nor moves or releases its argument.
async fn cleanup_selection(builder:&mut Builder<'_>,definition:outputs::Contract<'_>,env:&BTreeMap<String,Binding>,path:&ContractPath<String>,span:Span)->Result<(returns::Returned,bounds::Condition)> {
    use returns::Returned;
    let root = path.root();
    if !definition.parameters().any(|p|p.name()==root&&matches!(p.access(),Access::Value|Access::Read|Access::InOut)){return definition.source.fail(span,"B225","cleanup需要读取实际普通CPU输入");}
    let mut value=match env.get(root) {
        Some(Binding::OwnedValue(value))=>Returned::OwnedValue(value.clone()),
        Some(Binding::ApplicationData(data))=>Returned::Dataset(data.clone()),
        Some(Binding::DataReference(reference))=>{
            let mut data=reference.data.clone();let mut model=*unsafe { builder.world.call(builder.element_model(&data.ty,&data.elements,(&data.residency,&[]),span)).await }?;
            for field in &reference.projection {let Returned::OwnedValue(owner)=model else{return definition.source.fail(span,"B225","cleanup字段投影需要实际记录模型")};model=builder.unpack_record(&owner,*field);}
            data.ty=reference.element_layout().1.clone();data.elements=application::ElementFacts::Known(Box::new(model));Returned::Dataset(data)
        },
        Some(Binding::Value(value))=>Returned::value(value.clone()),
        _=>return definition.source.fail(span,"B225","cleanup需要实际按值输入或dataset共同元素"),
    };
    let mut active = bounds::Condition::constant(true);
    let mut tail = path.tail();
    while let Some((part, rest)) = tail.next() {
        value = match part.kind {
            PathKind::Elements => {
                let Returned::Dataset(data)=value else{return definition.source.fail(span,"B225","cleanup的[*]选择实际dataset共同元素")};
                active=active.logical(if data.length.is_nonzero(){bounds::Condition::constant(true)}else{bounds::Condition::nonzero_value(&data.length)},false);
                *unsafe { builder.world.call(builder.element_model(&data.ty,&data.elements,(&data.residency,&[]),span)).await }?
            }
            PathKind::Field => {
                let field = tail.text(part);
                match value {
                    Returned::OwnedValue(owner)=>{let Some(index)=owner.value.ty.fields.iter().position(|(name,..)|name==field)else{return definition.source.fail(span,"B225","cleanup需要实际拥有字段")};builder.unpack_record(&owner,index)},
                    Returned::Value(value)=>Returned::value(builder.member_value(*value,&field.to_owned(),span)?),
                    Returned::Dataset(data)if field=="length"=>Returned::value(data.length),
                    _=>return definition.source.fail(span,"B225","cleanup字段需要实际输入布局"),
                }
            }
            _ => return definition.source.fail(span,"B225","cleanup需要实际字段或[*]路径"),
        };
        tail = rest;
    }
    Ok((value,active))
}

async fn nonempty_condition(builder:&mut Builder<'_>,definition:outputs::Contract<'_>,env:&BTreeMap<String,Binding>,resource:&Resource,span:Span)->Result<bounds::Condition>{
    let proof=match resource {
        Resource::Array(count)=>return Ok(bounds::Condition::constant(*count!=0)),
        Resource::Value(selection)=>{
            let component=if selection.value.ty.dataset.is_some(){1}else{2};
            let value=builder.value_component(&selection.value,component);
            return Ok(if value.is_nonzero(){bounds::Condition::constant(true)}else{bounds::Condition::nonzero_value(&value)});
        },
        Resource::Application{root,..}|Resource::Data{root,..}|Resource::Tile{root,..}=>length(definition,env,root,span)?.proof,
    };
    Ok(bounds::Condition::nonzero_proof(&proof,0))
}

async fn requirement_condition(builder:&mut Builder<'_>,definition:outputs::Contract<'_>,env:&BTreeMap<String,Binding>,requirement:&Requirement,span:Span)->Result<bounds::Condition>{
    if unsafe { builder.world.call(holds(builder,requirement,span)).await }?{return Ok(bounds::Condition::constant(true));}
    Ok(match &requirement.predicate {
        Predicate::Nonzero(selection)=>bounds::Condition::nonzero_value(&selection.value),
        Predicate::Range(selection, scalar, intervals)=>{
            let condition = bounds::Condition::range_value(&selection.value, *scalar, |_| intervals.iter().copied());
            match &selection.scope { Some(scope) => scope.clone().negate().logical(condition, true), None => condition }
        },
        Predicate::Nonempty(resource)=>unsafe { builder.world.call(nonempty_condition(builder,definition,env,resource,span)).await }?,
        Predicate::Index(selection,resource,scope)=>{
            let nonempty = match scope { Some((_,condition)) => condition.clone(), None => unsafe { builder.world.call(nonempty_condition(builder,definition,env,resource,span)).await }? };
            let condition = bounds::Condition::index_value(&selection.value,resource.domain()).logical(nonempty,false);
            match scope { Some((exists,_)) => exists.clone().negate().logical(condition,true), None => condition }
        },
        Predicate::SameLength(left,right)=>bounds::Condition::same_length_proofs(&left.proof,&right.proof),
        Predicate::Prefix(_)=>bounds::Condition::constant(false),
        Predicate::Contiguous(_)=>bounds::Condition::default(),
        Predicate::Cleanup{when,required,..}=>when.clone().negate().logical(required.clone(),true),
    })
}

async fn cleanup_condition(builder:&mut Builder<'_>,value:returns::Returned,active:bounds::Condition,span:Span)->Result<bounds::Condition>{
    use returns::Returned;
    let mut result=bounds::Condition::constant(true);
    match value {
        Returned::OwnedValue(owner)if owner.value.ty.cleanup.is_some()=>{
            let key=owner.value.ty.cleanup.as_ref().unwrap();let definition=&builder.world.functions[key];
            let instance=unsafe { builder.world.call(generics::specialize(builder.world,key,&[generics::Actual::value(&owner.value.ty.arguments[0])],None,(&definition.source,&definition.module,&definition.imports),span)).await }?;
            let payload=builder.unpack_record(&owner,0);let binding=match payload{Returned::Dataset(data)=>Binding::ApplicationData(data),Returned::OwnedValue(value)=>Binding::OwnedValue(value),Returned::Value(value)=>Binding::Value(*value),Returned::Unit=>Binding::Value(builder.returned_storage(&Returned::Unit))};
            let env=BTreeMap::from([(instance.definition.function.params().at(0).name().to_owned(),binding)]);
            for requirement in unsafe { builder.world.call(resolve(builder,(&instance).into(),&LexicalScope::Function(instance.clone()),&env,&BTreeMap::new())).await }? {
                result=result.logical(unsafe { builder.world.call(requirement_condition(builder,(&instance).into(),&env,&requirement,span)).await }?,false);
            }
            result=active.negate().logical(result,true);
        },
        Returned::OwnedValue(owner)=>{
            for index in 0..owner.payloads.len(){
                if owner.payloads[index].is_none(){continue;}
                let(value,when)=if owner.value.ty.has_variants(){
                    let tag=builder.value_component(&owner.value,0);let when=bounds::Condition::selected(ownership::ApplicationIndex::of(&tag),owner.value.ty.variants[index].discriminant as usize);
                    (unsafe { builder.world.call(builder.unpack_variant(&owner,index)).await }?,active.clone().logical(when,false))
                }else{(builder.unpack_record(&owner,index),active.clone())};
                result=result.logical(unsafe { builder.world.call(cleanup_condition(builder,value,when,span)).await }?,false);
            }
        },
        Returned::Dataset(data)=>{
            let when=if data.length.is_nonzero(){bounds::Condition::constant(true)}else{bounds::Condition::nonzero_value(&data.length)};
            let active=active.logical(when,false);
            result=unsafe { builder.world.call(cleanup_element_condition(builder,&data.ty,data.elements,active,span)).await }?;
        },
        Returned::Value(_)|Returned::Unit=>{},
    }
    Ok(result)
}

async fn cleanup_element_condition(builder:&mut Builder<'_>,ty:&Ty,facts:application::ElementFacts,active:bounds::Condition,span:Span)->Result<bounds::Condition>{
    use application::ElementFacts;
    Ok(match facts{
        ElementFacts::Known(model)=>unsafe { builder.world.call(cleanup_condition(builder,*model,active,span)).await }?,
        ElementFacts::Unknown=>if unsafe { builder.world.call(builder.world.cleanup_requirements(ty,builder.scope.source(),span,builder.scope.module(),builder.scope.imports())).await }?{active.negate().logical(bounds::Condition::default(),true)}else{bounds::Condition::constant(true)},
        ElementFacts::Input(when)=>if unsafe { builder.world.call(builder.world.cleanup_requirements(ty,builder.scope.source(),span,builder.scope.module(),builder.scope.imports())).await }?{active.negate().logical(bounds::Condition::branch(when,bounds::Condition::constant(true),bounds::Condition::default()),true)}else{bounds::Condition::constant(true)},
        ElementFacts::Cleanup(when)=>active.negate().logical(bounds::Condition::branch(when,bounds::Condition::constant(true),bounds::Condition::default()),true),
        ElementFacts::Common(a,b)=>unsafe { builder.world.call(cleanup_element_condition(builder,ty,*a,active.clone(),span)).await }?.logical(unsafe { builder.world.call(cleanup_element_condition(builder,ty,*b,active,span)).await }?,false),
        ElementFacts::Selected(when,a,b)=>bounds::Condition::branch(*when,unsafe { builder.world.call(cleanup_element_condition(builder,ty,*a,active.clone(),span)).await }?,unsafe { builder.world.call(cleanup_element_condition(builder,ty,*b,active,span)).await }?),
    })
}

fn cleanup_store_field(builder:&Builder<'_>,owner:&mut owned_values::OwnedValue,index:usize,value:returns::Returned){
    let stored=builder.returned_storage(&value);
    let components=stored.regs.iter().map(|reg|owner.value.regs.iter().position(|parent|parent==reg).unwrap()).collect::<Vec<_>>();
    owner.value.proof.assign(&components,owner.value.regs.len(),bounds::Proof::capture(&stored));
    owner.payloads[index]=match value{returns::Returned::Value(_)=>None,value=>Some(Box::new(value))};
}
fn cleanup_guarded_value(current:&mut Value,previous:&Value,when:&bounds::Condition){
    current.proof=match when.boolean_constant(){
        Some(true)=>bounds::Proof::capture(current),
        Some(false)=>bounds::Proof::capture(previous),
        None=>bounds::Proof::common(current,previous,Some(when),None),
    };
}
fn cleanup_guarded_data(current:&mut application::Data,previous:&application::Data,when:&bounds::Condition){
    cleanup_guarded_value(&mut current.root,&previous.root,when);
    cleanup_guarded_value(&mut current.length,&previous.length,when);
    if let (Some(a),Some(b))=(current.elements.known_mut(),previous.elements.known()){cleanup_guarded_model(a,b,&when.scope_element_indices(1));}
}
fn cleanup_guarded_model(current:&mut returns::Returned,previous:&returns::Returned,when:&bounds::Condition){
    use returns::Returned;
    match(current,previous){
        (Returned::Value(a),Returned::Value(b))=>cleanup_guarded_value(a,b,when),
        (Returned::Dataset(a),Returned::Dataset(b))=>cleanup_guarded_data(a,b,when),
        (Returned::OwnedValue(a),Returned::OwnedValue(b))=>{
            cleanup_guarded_value(&mut a.value,&b.value,when);
            for(a,b)in a.payloads.iter_mut().zip(&b.payloads){if let(Some(a),Some(b))=(a.as_deref_mut(),b.as_deref()){cleanup_guarded_model(a,b,when);}}
        },
        _=>{},
    }
}
fn cleanup_guarded_binding(current:&mut Binding,previous:&Binding,when:&bounds::Condition){
    match(current,previous){
        (Binding::Value(a),Binding::Value(b))=>cleanup_guarded_value(a,b,when),
        (Binding::ApplicationData(a),Binding::ApplicationData(b))=>cleanup_guarded_data(a,b,when),
        (Binding::DataReference(a),Binding::DataReference(b))=>cleanup_guarded_data(&mut a.data,&b.data,when),
        (Binding::OwnedValue(a),Binding::OwnedValue(b))=>{
            cleanup_guarded_value(&mut a.value,&b.value,when);
            for(a,b)in a.payloads.iter_mut().zip(&b.payloads){if let(Some(a),Some(b))=(a.as_deref_mut(),b.as_deref()){cleanup_guarded_model(a,b,when);}}
        },
        _=>{},
    }
}
async fn mark_cleanup_facts(builder:&mut Builder<'_>,facts:&mut application::ElementFacts,when:bounds::Condition,span:Span)->Result<()> {
    use application::ElementFacts;
    match facts{
        ElementFacts::Unknown=>*facts=ElementFacts::Cleanup(when),
        ElementFacts::Input(previous)|ElementFacts::Cleanup(previous)=>*previous=previous.clone().logical(when,true),
        ElementFacts::Known(value)=>unsafe { builder.world.call(mark_cleanup_model(builder,value,when.scope_element_indices(1),span)).await }?,
        ElementFacts::Common(a,b)|ElementFacts::Selected(_,a,b)=>{unsafe { builder.world.call(mark_cleanup_facts(builder,a,when.clone(),span)).await }?;unsafe { builder.world.call(mark_cleanup_facts(builder,b,when,span)).await }?;},
    }
    Ok(())
}
async fn mark_cleanup_owner(builder:&mut Builder<'_>,owner:&mut owned_values::OwnedValue,when:bounds::Condition,span:Span)->Result<()> {
    use returns::Returned;
    if let Some(key)=owner.value.ty.cleanup.as_ref(){
            let definition=&builder.world.functions[key];
            let instance=unsafe { builder.world.call(generics::specialize(builder.world,key,&[generics::Actual::value(&owner.value.ty.arguments[0])],None,(&definition.source,&definition.module,&definition.imports),span)).await }?;
            let mut payload=builder.unpack_record(owner,0);
            let binding=match &payload{Returned::Dataset(data)=>Binding::ApplicationData(data.clone()),Returned::OwnedValue(value)=>Binding::OwnedValue(value.clone()),Returned::Value(value)=>Binding::Value((**value).clone()),Returned::Unit=>Binding::Value(builder.returned_storage(&Returned::Unit))};
            let name=instance.definition.function.params().at(0).name().to_owned();let mut env=BTreeMap::from([(name.clone(),binding)]);
            unsafe { builder.world.call(element_input_paths(builder,(&instance).into(),&mut env,None)).await }?;
            let resources=instance.definition.function.params().iter().enumerate().filter_map(|(index,p)|match env.get(p.name()){
                Some(Binding::ApplicationData(data))=>Some((ValueIdentity::ResourceParameter(index,0),{let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,view::resource_borrow(data));component_proof})),_=>None,
            }).collect();
            let requirements=unsafe { builder.world.call(resolve(builder,(&instance).into(),&LexicalScope::Function(instance.clone()),&env,&resources)).await }?;let before=env.clone();
            for requirement in &requirements{assume_values(&mut env,requirement);}
            for(name,binding)in &mut env{cleanup_guarded_binding(binding,&before[name],&when);}
            for requirement in &requirements{if let Predicate::Cleanup{value,when:inner,..}=&requirement.predicate{
                unsafe { builder.world.call(mark_cleanup_selection(builder,&mut env,value,when.clone().logical(inner.clone(),false),span)).await }?;
            }}
            match(&mut payload,&env[&name]){
                (Returned::Dataset(value),Binding::ApplicationData(updated))=>*value=updated.clone(),
                (Returned::OwnedValue(value),Binding::OwnedValue(updated))=>*value=updated.clone(),
                (Returned::Value(value),Binding::Value(updated))=>**value=updated.clone(),
                _=>{},
            }
            cleanup_store_field(builder,owner,0,payload);
    }else{
            for index in 0..owner.payloads.len(){
                if owner.payloads[index].is_none(){continue;}
                let mut child=if owner.value.ty.has_variants(){unsafe { builder.world.call(builder.unpack_variant(owner,index)).await }?}else{builder.unpack_record(owner,index)};
                let active=if owner.value.ty.has_variants(){let tag=builder.value_component(&owner.value,0);when.clone().logical(bounds::Condition::selected(ownership::ApplicationIndex::of(&tag),owner.value.ty.variants[index].discriminant as usize),false)}else{when.clone()};
                unsafe { builder.world.call(mark_cleanup_model(builder,&mut child,active,span)).await }?;cleanup_store_field(builder,owner,index,child);
            }
    }
    Ok(())
}
pub(super) async fn mark_cleanup_model(builder:&mut Builder<'_>,value:&mut returns::Returned,when:bounds::Condition,span:Span)->Result<()> {
    use returns::Returned;
    match value{
        Returned::OwnedValue(owner)=>unsafe { builder.world.call(mark_cleanup_owner(builder,owner,when,span)).await }?,
        Returned::Dataset(data)=>unsafe { builder.world.call(mark_cleanup_facts(builder,&mut data.elements,when,span)).await }?,
        Returned::Value(_)|Returned::Unit=>{},
    }
    Ok(())
}
async fn mark_cleanup_owner_path(
    builder: &mut Builder<'_>, owner: &mut owned_values::OwnedValue, projection: &[usize],
    path: PathTail<'_>, when: bounds::Condition, span: Span,
) -> Result<()> {
    let (index, projection, rest) = if let Some((&index, after)) = projection.split_first() {
        (index, after, path)
    } else if let Some((part, rest)) = path.next() {
        let field = path.text(part);
        let index = owner.value.ty.fields.iter().position(|(name, ..)| name == field).unwrap();
        (index, projection, rest)
    } else {
        return unsafe { builder.world.call(mark_cleanup_owner(builder, owner, when, span)).await };
    };
    let mut child = builder.unpack_record(owner, index);
    unsafe { builder.world.call(mark_cleanup_path(builder, &mut child, projection, rest, when, span)).await }?;
    cleanup_store_field(builder, owner, index, child);
    Ok(())
}

async fn mark_cleanup_data_path(
    builder: &mut Builder<'_>, data: &mut application::Data, path: PathTail<'_>,
    when: bounds::Condition, span: Span,
) -> Result<()> {
    if path.parts.is_empty() {
        return unsafe { builder.world.call(mark_cleanup_facts(builder, &mut data.elements, when, span)).await };
    }
    if path.is_length() { return Ok(()); }
    let mut model=unsafe { builder.world.call(builder.element_model(&data.ty,&data.elements,(&data.residency,&[]),span)).await }?;
    let active=when.logical(bounds::Condition::nonzero_value(&data.length),false);
    unsafe { builder.world.call(mark_cleanup_path(builder,&mut model,&[],path.without_elements(),active.scope_element_indices(1),span)).await }?;
    data.elements=application::ElementFacts::Known(model);
    Ok(())
}

async fn mark_cleanup_path(
    builder: &mut Builder<'_>, value: &mut returns::Returned, projection: &[usize],
    path: PathTail<'_>, when: bounds::Condition, span: Span,
) -> Result<()> {
    use returns::Returned;
    match value {
        Returned::OwnedValue(owner)=>unsafe { builder.world.call(mark_cleanup_owner_path(builder,owner,projection,path,when,span)).await },
        Returned::Dataset(data)=>unsafe { builder.world.call(mark_cleanup_data_path(builder,data,path,when,span)).await },
        Returned::Value(_)|Returned::Unit=>Ok(()),
    }
}

async fn mark_cleanup_selection(
    builder: &mut Builder<'_>, env: &mut BTreeMap<String, Binding>, path: &ContractPath<String>,
    when: bounds::Condition, span: Span,
) -> Result<()> {
    let root = path.root();
    let tail = path.tail();
    let mut binding = env.remove(root).unwrap();
    match &mut binding {
        Binding::OwnedValue(owner) => {
            unsafe { builder.world.call(mark_cleanup_owner_path(builder,owner,&[],tail,when,span)).await }?;
        }
        Binding::ApplicationData(data) => {
            unsafe { builder.world.call(mark_cleanup_data_path(builder,data,tail,when,span)).await }?;
        }
        Binding::DataReference(reference) if !tail.is_length() => {
            let mut value=unsafe { builder.world.call(builder.element_model(&reference.ty,&reference.elements,(&reference.residency,&[]),span)).await }?;
            let active=when.logical(bounds::Condition::nonzero_value(&reference.length),false);
            unsafe { builder.world.call(mark_cleanup_path(builder,&mut value,&reference.projection,tail.without_elements(),active.scope_element_indices(1),span)).await }?;
            reference.data.elements=application::ElementFacts::Known(value);
        }
        _ => {}
    }
    env.insert(root.to_owned(),binding);
    Ok(())
}
