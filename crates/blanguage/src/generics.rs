//! 从声明绑定具体类型与静态值；具体实例沿原入口检查和 IR 执行。
use crate::{World, ast::*, ir::Ty};
use std::{ffi::c_void, marker::PhantomData};

mod source_bind {
    //! B reads the one sealed syntax store and selects the instance's binding.
    //! These adapters construct the existing semantic values in their native owner.
    use super::*;
    use crate::{frontend::ActiveTypes, syntax::{self, wire}};
    use std::{ffi::c_void, mem::{self, MaybeUninit}, ptr, sync::Arc};

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct BindingCursor {
        offset: u64,
        arguments: wire::Slice,
        index: u64,
        mode: u32,
        stage: u32,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum BindingStatus {
        Complete = 0,
        Shape = 1,
        Failed = 2,
    }

    #[repr(C)]
    struct BindingRequest { kind: BindingStatus, reference: u64 }

    #[repr(C)]
    struct BindingSlot {
        cursor: *mut BindingCursor,
        depth: usize,
        result: *mut c_void,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct BoundTypeLayout {
        canonical: usize,
        dataset: usize,
        view: usize,
        tile: usize,
        count: usize,
        argument_payload: usize,
        shape_payload: usize,
    }

    const BOUND_TYPE_LAYOUT: BoundTypeLayout = BoundTypeLayout {
        canonical: mem::offset_of!(TypeName, canonical),
        dataset: mem::offset_of!(TypeName, dataset),
        view: mem::offset_of!(TypeName, view),
        tile: mem::offset_of!(TypeName, tile),
        count: mem::offset_of!(TypeName, count),
        argument_payload: mem::align_of::<GenericArgument>(),
        shape_payload: mem::align_of::<Shape>(),
    };

    #[repr(C)]
    struct BindingHost {
        argument: *mut c_void,
        layout: BoundTypeLayout,
        reserve: unsafe extern "C" fn(*mut c_void, u64),
        check: unsafe extern "C" fn(*mut c_void, wire::TypeRef) -> u32,
        append_argument: unsafe extern "C" fn(*mut c_void, *mut c_void),
        begin_contracts: unsafe extern "C" fn(*mut c_void, u64),
        append_predicate: unsafe extern "C" fn(*mut c_void, wire::PredicateRef, u64),
        construct_fields: unsafe extern "C" fn(*mut c_void, *mut c_void, wire::Text, u32),
        clone_actual: unsafe extern "C" fn(*mut c_void, *const c_void),
        put_count: unsafe extern "C" fn(*mut c_void, wire::Optional<u32>),
        current: unsafe extern "C" fn(*mut c_void) -> BindingSlot,
        descend: unsafe extern "C" fn(*mut c_void) -> *mut BindingCursor,
        take_child: unsafe extern "C" fn(*mut c_void, *mut c_void),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.source_bind::type_start"]
        fn type_start(storage: wire::StorageView, offset: u64) -> BindingCursor;
        #[link_name = "bootstrap.source_bind::arguments_start"]
        fn arguments_start(arguments: wire::Slice) -> BindingCursor;
        #[link_name = "bootstrap.source_bind::bind_source"]
        fn bind_source(
            context: *mut c_void, storage: wire::StorageView, bindings: BindingView<'_>, resolved: u32, host: BindingHost,
        ) -> BindingRequest;
        #[link_name="bootstrap.source_bind::predicate"]
        fn predicate_b(source:wire::SignatureNode,bindings:BindingView<'_>,parameters:wire::Optional<u64>,
            target:*mut c_void,host:SourceContractHost);
        #[link_name="bootstrap.source_bind::runtime_contract"]
        fn runtime_contract_b(source:wire::SignatureNode,bindings:BindingView<'_>)->bool;
    }

    fn count(value: wire::Optional<u32>) -> Option<Shape> {
        (value.present != 0).then_some(Shape::Literal(value.value))
    }

    struct BindingFrame {
        cursor: MaybeUninit<BindingCursor>,
        arguments: Vec<GenericArgument>,
        contracts: Vec<ContractPredicate>,
        result: MaybeUninit<TypeName>,
    }

    impl BindingFrame {
        fn new(cursor: MaybeUninit<BindingCursor>) -> Self {
            Self { cursor, arguments: Vec::new(), contracts: Vec::new(), result: MaybeUninit::uninit() }
        }
    }

    struct SourceBinding<'a> {
        source: syntax::SourceView<'a>,
        bindings: &'a Arc<Bindings>,
        context: (&'a Source, &'a str, &'a crate::names::Imports),
        span: Span,
        frames: Vec<BindingFrame>,
        error: Option<Diagnostic>,
    }

    impl<'a> SourceBinding<'a> {
        fn new(
            source: syntax::SourceView<'a>, bindings: &'a Arc<Bindings>, cursor: BindingCursor,
            context: (&'a Source, &'a str, &'a crate::names::Imports), span: Span,
        ) -> Self {
            Self { source, bindings, context, span, frames: vec![BindingFrame::new(MaybeUninit::new(cursor))], error: None }
        }

        fn frame(&mut self) -> *mut BindingFrame {
            // B borrows the cursor while Rust writes the disjoint typed fields.
            unsafe { self.frames.as_mut_ptr().add(self.frames.len()-1) }
        }

        unsafe fn state<'b>(raw: *mut c_void) -> &'b mut Self { unsafe { &mut *raw.cast() } }

        unsafe extern "C" fn reserve_arguments(raw: *mut c_void, count: u64) {
            unsafe { (*Self::state(raw).frame()).arguments.reserve(count as usize); }
        }

        unsafe extern "C" fn check_type(raw: *mut c_void, reference: wire::TypeRef) -> u32 {
            let state = unsafe { Self::state(raw) };
            match state.bindings.check_type(&state.source.node(reference.offset), state.context.0, state.span) {
                Ok(()) => 1,
                Err(error) => {
                    state.error = Some(error);
                    0
                }
            }
        }

        unsafe extern "C" fn append_argument(raw: *mut c_void, argument: *mut c_void) {
            let argument = unsafe { argument.cast::<GenericArgument>().read() };
            unsafe { (*Self::state(raw).frame()).arguments.push(argument); }
        }

        unsafe extern "C" fn begin_contracts(raw: *mut c_void, count: u64) {
            unsafe { (*Self::state(raw).frame()).contracts.reserve(count as usize); }
        }

        unsafe extern "C" fn append_predicate(raw: *mut c_void, reference: wire::PredicateRef, parameters: u64) {
            let state = unsafe { Self::state(raw) };
            let value = predicate(state.source, state.bindings.view(), reference, wire::Optional { present: 1, value: parameters });
            unsafe { (*state.frame()).contracts.push(value); }
        }

        unsafe extern "C" fn construct_type_fields(
            raw: *mut c_void, output: *mut c_void, name: wire::Text, contracts: u32,
        ) {
            let state = unsafe { Self::state(raw) };
            let name = state.source.text(name).into();
            let frame = state.frame();
            let result = output.cast::<TypeName>();
            // This writes only the Rust-owned fields of the unpublished TypeName.
            unsafe {
                (&raw mut (*result).name).write(name);
                (&raw mut (*result).arguments).write(mem::take(&mut (*frame).arguments));
                (&raw mut (*result).count).write(None);
                (&raw mut (*result).contracts).write(
                    (contracts != 0).then(|| Box::new(mem::take(&mut (*frame).contracts))),
                );
            }
        }

        unsafe extern "C" fn clone_actual(result: *mut c_void, actual: *const c_void) {
            unsafe { result.cast::<TypeName>().write((&*actual.cast::<TypeName>()).clone()); }
        }

        unsafe extern "C" fn put_count(result: *mut c_void, size: wire::Optional<u32>) {
            unsafe { *result.cast::<Option<Shape>>() = count(size); }
        }

        unsafe extern "C" fn current(raw: *mut c_void) -> BindingSlot {
            let state = unsafe { Self::state(raw) };
            let depth = state.frames.len();
            let frame = state.frame();
            unsafe {
                BindingSlot {
                    cursor: (*frame).cursor.as_mut_ptr(),
                    depth,
                    result: (*frame).result.as_mut_ptr().cast(),
                }
            }
        }

        unsafe extern "C" fn descend(raw: *mut c_void) -> *mut BindingCursor {
            let state = unsafe { Self::state(raw) };
            state.frames.push(BindingFrame::new(MaybeUninit::uninit()));
            unsafe { (*state.frame()).cursor.as_mut_ptr() }
        }

        unsafe extern "C" fn take_child(raw: *mut c_void, output: *mut c_void) {
            let state = unsafe { Self::state(raw) };
            let child = state.frames.pop().unwrap();
            unsafe { output.cast::<TypeName>().write(child.result.assume_init()); }
        }

        const HOST: BindingHost = BindingHost {
            argument: ptr::null_mut(), layout: BOUND_TYPE_LAYOUT,
            reserve: Self::reserve_arguments, check: Self::check_type, append_argument: Self::append_argument,
            begin_contracts: Self::begin_contracts, append_predicate: Self::append_predicate,
            construct_fields: Self::construct_type_fields, clone_actual: Self::clone_actual, put_count: Self::put_count,
            current: Self::current, descend: Self::descend, take_child: Self::take_child,
        };

        async fn bind(mut self, world: &World) -> Result<BindingFrame> {
            let mut resolved = 0;
            let mut argument = MaybeUninit::<GenericArgument>::uninit();
            loop {
                let host = BindingHost { argument: argument.as_mut_ptr().cast(), ..Self::HOST };
                let request = unsafe { bind_source(ptr::from_mut(&mut self).cast(), self.source.storage(), self.bindings.view(), resolved, host) };
                match request.kind {
                    BindingStatus::Complete => return Ok(self.frames.pop().unwrap()),
                    BindingStatus::Failed => return Err(self.error.take().unwrap()),
                    BindingStatus::Shape => {
                        let node = self.source.node(request.reference);
                        let (source, module, imports) = self.context;
                        resolved = unsafe {
                            world.call(world.source_shape(&node, self.bindings, source, self.span, module, imports)).await
                        }?;
                    }
                }
            }
        }
    }

    pub(super) async fn type_name(
        bindings: &Arc<Bindings>, world: &World, source: &syntax::Type,
        context: (&Source, &str, &crate::names::Imports), span: Span,
    ) -> Result<TypeName> {
        let node = source.signature_node();
        let cursor = unsafe { type_start(node.storage, node.offset) };
        let work = SourceBinding::new(source.source_view(), bindings, cursor, context, span);
        let frame = unsafe { world.call(work.bind(world)).await }?;
        Ok(unsafe { frame.result.assume_init() })
    }

    pub(super) async fn arguments(
        bindings: &Arc<Bindings>, world: &World, arguments: &syntax::List<wire::ArgumentNode>,
        context: (&Source, &str, &crate::names::Imports), span: Span,
    ) -> Result<Vec<GenericArgument>> {
        let source = arguments.source_view();
        let cursor = unsafe { arguments_start(arguments.source_slice()) };
        let work = SourceBinding::new(source, bindings, cursor, context, span);
        Ok(unsafe { world.call(work.bind(world)).await }?.arguments)
    }


    #[repr(C)]
    struct SourceContractHost {
        condition: unsafe extern "C" fn(*mut c_void, crate::codec::ConditionTag) -> crate::codec::ConditionFields,
        predicate: unsafe extern "C" fn(*mut c_void, crate::codec::PredicateTag) -> crate::codec::PredicateFields,
        text: unsafe extern "C" fn(*mut c_void, *const u8, u64),
        interval: unsafe extern "C" fn(*mut c_void) -> crate::codec::IntervalSlots,
        reserve: unsafe extern "C" fn(*mut c_void, u64),
        access: unsafe extern "C" fn(*mut c_void, u32, Access),
    }

    fn predicate(source:syntax::SourceView<'_>,bindings:BindingView<'_>,reference:wire::PredicateRef,
        parameters:wire::Optional<u64>)->ContractPredicate {
        unsafe extern "C" fn text(slot:*mut c_void,bytes:*const u8,count:u64){
            let bytes=unsafe{std::slice::from_raw_parts(bytes,count as usize)};
            unsafe{*slot.cast::<String>()=std::str::from_utf8_unchecked(bytes).to_owned()};
        }
        unsafe extern "C" fn reserve(slot:*mut c_void,count:u64){
            unsafe{&mut *slot.cast::<Vec<(OutputCondition,OutputCondition)>>()}.reserve(count as usize);
        }
        unsafe extern "C" fn access(slot:*mut c_void,present:u32,value:Access){
            unsafe{*slot.cast::<Option<Access>>()=(present!=0).then_some(value)};
        }
        let host=SourceContractHost{condition:crate::codec::condition_fields,predicate:crate::codec::predicate_fields,
            text,interval:crate::codec::append_interval,reserve,access};
        let mut value=ContractPredicate::Memory(None);
        unsafe{predicate_b(wire::SignatureNode{storage:source.storage(),offset:reference.offset},bindings,parameters,
            std::ptr::from_mut(&mut value).cast(),host)};
        value
    }

    pub(super) fn contract(contract:syntax::Contract,bindings:BindingView<'_>)->Option<FunctionContract> {
        let source=contract.source_view();
        if !unsafe{runtime_contract_b(contract.signature_node(),bindings)} {return None;}
        Some(FunctionContract{kind:contract.kind(),
            predicate:predicate(source,bindings,wire::PredicateRef{offset:contract.predicate().signature_node().offset},wire::Optional{present:0,value:0}),
            span:contract.span()})
    }

    #[repr(u32)]
    enum NamedSetUse { Validate, Match, Enumerate }

    #[allow(dead_code)] // The native B cursor produces these actions.
    #[repr(u32)]
    enum NamedSetNeed { Empty, Recursive, Wrapped, Bind, Done }

    #[repr(C)]
    struct NamedSetCursor {
        storage: wire::StorageView,
        members: wire::Slice,
        next: u64,
        usage: NamedSetUse,
        phase: u32,
        matched: u32,
    }

    #[repr(C)]
    struct NamedSetStep { need: NamedSetNeed, matched: u32, member: wire::TypeRef }

    unsafe extern "C" {
        #[link_name = "bootstrap.type_families::named_set_next"]
        fn named_set_next(cursor: &mut NamedSetCursor, active: &mut ActiveTypes, name: NameBytes) -> NamedSetStep;
        #[link_name = "bootstrap.type_families::named_set_member"]
        fn named_set_member(cursor: &mut NamedSetCursor, expected: NameBytes, actual: NameBytes) -> u32;
        #[link_name = "bootstrap.type_families::finish_named_members"]
        fn finish_named_members(count: u64, context: *mut c_void,
            name: unsafe extern "C" fn(*mut c_void, usize) -> NameBytes,
            swap: unsafe extern "C" fn(*mut c_void, usize, usize)) -> u64;
    }

    enum FamilyUse<'a> {
        Validate,
        Match(&'a str),
        Enumerate(&'a mut Vec<TypeArgument>),
    }

    unsafe extern "C" fn named_member_name(context: *mut c_void, index: usize) -> NameBytes {
        let member = unsafe { &*context.cast::<TypeArgument>().add(index) };
        NameBytes::new(&member.name)
    }

    unsafe extern "C" fn swap_named_member(context: *mut c_void, left: usize, right: usize) {
        let members = context.cast::<TypeArgument>();
        // The B permutation moves only initialized rows in this live vector.
        unsafe { std::ptr::swap(members.add(left), members.add(right)); }
    }

    impl World {
        pub(crate) async fn family_accepts(
            &self,
            family: &Option<crate::syntax::TypeFamily>,
            actual: &Ty,
            source: &Source,
            span: Span,
            module: &str,
            imports: &crate::names::Imports,
            stack: &mut ActiveTypes,
        ) -> Result<bool> {
            let Some(family) = family else { return Ok(true); };
            match family.named_set() {
                Some(name) => self.named_family(name, (source, span, module, imports), stack,
                    FamilyUse::Match(&actual.name)).await,
                None => Ok(family.contains_builtin(&actual.name)),
            }
        }

        pub(crate) async fn family_arguments(
            &self,
            family: &crate::syntax::TypeFamily,
            source: &Source,
            span: Span,
            module: &str,
            imports: &crate::names::Imports,
        ) -> Result<Vec<TypeArgument>> {
            match family.named_set() {
                Some(name) => {
                    let mut members = Vec::new();
                    self.named_family(name, (source, span, module, imports), &mut ActiveTypes::default(), FamilyUse::Enumerate(&mut members)).await?;
                    let unique = unsafe { finish_named_members(members.len() as u64,
                        members.as_mut_ptr().cast(), named_member_name, swap_named_member) };
                    members.truncate(unique as usize);
                    Ok(members)
                }
                None => Ok(family.builtin_names().iter().map(|name| TypeArgument {
                    name: name.to_owned(), syntax: TypeName::named(name),
                }).collect()),
            }
        }

        pub(crate) async fn validate_named_family(
            &self, name: &str, context: (&Source, Span, &str, &crate::names::Imports),
        ) -> Result<()> {
            self.named_family(name, context, &mut ActiveTypes::default(), FamilyUse::Validate).await.map(|_| ())
        }

        pub(crate) async fn validate_type_set(&self, key: &str) -> Result<()> {
            unsafe { self.call(self.named_type_set(key, &mut ActiveTypes::default(), FamilyUse::Validate)).await }.map(|_| ())
        }

        async fn named_family(
            &self,
            name: &str,
            (source, span, module, imports): (&Source, Span, &str, &crate::names::Imports),
            stack: &mut ActiveTypes,
            usage: FamilyUse<'_>,
        ) -> Result<bool> {
            if let Some(inputs) = &self.build_declarations {
                inputs.borrow_mut().insert(crate::build::Declaration::TypeSetName {
                    name: name.into(), module: module.into(), imports: imports.iter().map(str::to_owned).collect(),
                });
            }
            let key = self.declarations.resolve_type_set(name, module, imports)
                .ok_or_else(|| Diagnostic {
                    source: source.clone(),
                    span,
                    code: "B233",
                    message: format!("未知或不明确的类型集合 {name}"),
                })?;
            unsafe { self.call(self.named_type_set(&key, stack, usage)).await }
        }

        async fn named_type_set(
            &self, key: &str, stack: &mut ActiveTypes, mut usage: FamilyUse<'_>,
        ) -> Result<bool> {
            if let Some(inputs) = &self.build_declarations {
                inputs.borrow_mut().insert(crate::build::Declaration::TypeSet(key.into()));
            }
            let (set, source, module, imports) = &self.type_sets[key];
            let span = set.span();
            let members = set.members();
            let (mode, expected) = match &usage {
                FamilyUse::Validate => (NamedSetUse::Validate, ""),
                FamilyUse::Match(name) => (NamedSetUse::Match, *name),
                FamilyUse::Enumerate(_) => (NamedSetUse::Enumerate, ""),
            };
            let expected = NameBytes::new(expected);
            let mut cursor = NamedSetCursor { storage: members.source_view().storage(), members: members.source_slice(),
                next: 0, usage: mode, phase: 0, matched: 0 };
            let identity = NameBytes::new(key);
            let mut bindings = None;
            loop {
                let step = unsafe { named_set_next(&mut cursor, stack, identity) };
                match step.need {
                    NamedSetNeed::Empty => return source.fail(span, "B233", "类型集合至少需要一个具体成员类型"),
                    NamedSetNeed::Recursive => return source.fail(span, "B233", format!("类型集合与记录约束递归引用 {key}")),
                    NamedSetNeed::Wrapped => return source.fail(span, "B233", "类型集合成员必须是普通值类型，不能直接是资源包装"),
                    NamedSetNeed::Bind => {
                        let member = set.child(step.member.offset);
                        let bindings = bindings.get_or_insert_with(|| std::sync::Arc::new(crate::generics::Bindings::default()));
                        let member = unsafe { self.call(bindings.type_name(self, &member, (source, module, imports), span)).await }?;
                        let ty = unsafe { self.call(self.ty_inner(&member, source, span, module, imports, stack)).await }?;
                        if unsafe { named_set_member(&mut cursor, expected, NameBytes::new(&ty.name)) } != 0 {
                            let FamilyUse::Enumerate(output) = &mut usage else { unreachable!() };
                            let syntax = ty.syntax();
                            output.push(TypeArgument { name: ty.name, syntax });
                        }
                    }
                    NamedSetNeed::Done => return Ok(step.matched != 0),
                }
            }
        }
    }

    impl crate::Declarations {
        pub(crate) fn resolve_type_set(&self, name: &str, module: &str, imports: &crate::names::Imports) -> Option<String> {
            self.type_sets.resolve(name, module, imports).unique()
        }
    }
}
mod instance {
    //! B selects specialization and instance formation. Native operations lend the
    //! original World and Ty values, then write their one actual result container.
    //! B bool crosses this C ABI as u32; Rust booleans stay inside the bridge.
    use super::*;
    use crate::{
        Definition, Diagnostic,
        frontend::declarations::ResolutionCatalog,
        syntax::{self, wire},
    };
    use std::{ffi::c_void, mem, ptr, sync::Arc};

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct TypeInfo {
        value: *const c_void,
        name: NameBytes,
        arguments: u64,
        values: *const u32,
        value_count: u64,
        parameters: u64,
        flags: u32,
    }
    impl TypeInfo {
        fn of(value: &Ty) -> Self {
            Self {
                value: (value as *const Ty).cast(),
                name: NameBytes::new(&value.name),
                arguments: value.arguments.len() as u64,
                values: value.values.as_ptr(),
                value_count: value.values.len() as u64,
                parameters: value
                    .function
                    .as_ref()
                    .map_or(0, |f| f.parameters.len() as u64),
                flags: u32::from(value.dataset.is_some())
                    | (u32::from(value.view.is_some()) << 1)
                    | (u32::from(value.array.is_some()) << 2)
                    | (u32::from(value.result) << 3)
                    | (u32::from(value.function.is_some()) << 4),
            }
        }
        fn absent() -> Self {
            Self {
                value: ptr::null(),
                name: NameBytes::new(""),
                arguments: 0,
                values: ptr::null(),
                value_count: 0,
                parameters: 0,
                flags: 0,
            }
        }
    }
    #[repr(C)]
    #[derive(Clone, Copy)]
    struct SemanticInfo {
        value: *const c_void,
        name: NameBytes,
        arguments: u64,
        flags: u32,
        never: u32,
    }
    impl SemanticInfo {
        fn of(value: &TypeName) -> Self {
            Self {
                value: (value as *const TypeName).cast(),
                name: NameBytes::new(&value.name),
                arguments: value.arguments.len() as u64,
                flags: u32::from(value.dataset)
                    | (u32::from(value.view) << 1)
                    | (u32::from(value.tile) << 2)
                    | (u32::from(value.count.is_some()) << 3)
                    | (u32::from(value.contracts.is_some()) << 4)
                    | (u32::from(value.canonical) << 5),
                never: u32::from(value.is_never()),
            }
        }
        fn absent() -> Self {
            Self {
                value: ptr::null(),
                name: NameBytes::new(""),
                arguments: 0,
                flags: 0,
                never: 0,
            }
        }
    }
    #[repr(C)]
    struct ActualArgument {
        ty: TypeInfo,
        count: wire::Optional<u32>,
        ready: u32,
    }
    #[repr(C)]
    struct CfnSlot {
        ty: SemanticInfo,
        access: u32,
    }

    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum SpecializationNeed {
        ExplicitType = 3,
        ExplicitDataset = 4,
        FamilyCurrent = 5,
        FamilyActual = 6,
        ExplicitValue = 7,
        ActualType = 8,
        ChildType = 9,
        Instantiate = 11,
        Failed = 12,
        SourceArgument = 13,
    }
    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum InstanceChecks {
        None,
        Interface,
        CAbiAndInterface,
    }
    #[derive(Clone, Copy, PartialEq, Eq)]
    #[repr(u32)]
    enum MatchMode {
        Type,
        Value,
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct SpecializeCursor {
        function: wire::SignatureNode,
        phase: u32,
        actual_count: u64,
        explicit_count: wire::Optional<u64>,
        explicit_types: u32,
        first_value: u64,
        index: u64,
        position: u64,
        name: NameBytes,
        inferred: wire::Optional<u32>,
        scalar: u32,
        unit: u32,
        semantic: SemanticInfo,
        next: u64,
        next_actual: TypeInfo,
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct MatchCursor {
        mode: MatchMode,
        phase: u32,
        offset: u64,
        actual: TypeInfo,
        name: NameBytes,
        index: u64,
        position: u64,
        inferred: wire::Optional<u32>,
        scalar: u32,
        unit: u32,
        known: u32,
        next: u64,
        next_actual: TypeInfo,
        semantic: SemanticInfo,
        next_known: u32,
    }
    #[repr(C)]
    struct Host {
        fail: unsafe extern "C" fn(*mut c_void, Problem, NameBytes, *const c_void, u32, u32),
        actual: unsafe extern "C" fn(*mut c_void, u64) -> ActualArgument,
        explicit_argument: unsafe extern "C" fn(*mut c_void, u64) -> SemanticInfo,
        has_type: unsafe extern "C" fn(*mut c_void) -> u32,
        same_type: unsafe extern "C" fn(*mut c_void, *const c_void) -> u32,
        keep_type: unsafe extern "C" fn(*mut c_void, *const c_void),
        push_type: unsafe extern "C" fn(*mut c_void),
        push_value: unsafe extern "C" fn(*mut c_void, u32),
        child: unsafe extern "C" fn(*const c_void, u64) -> TypeInfo,
        element: unsafe extern "C" fn(*const c_void) -> TypeInfo,
        view: unsafe extern "C" fn(*const c_void) -> TypeInfo,
        dataset_syntax: unsafe extern "C" fn(*const c_void) -> SemanticInfo,
        cfn_slot: unsafe extern "C" fn(*const c_void, u64) -> CfnSlot,
        type_name: unsafe extern "C" fn(*const c_void, u64) -> NameBytes,
        track_record_name: unsafe extern "C" fn(*mut c_void, NameBytes),
    }
    #[repr(C)]
    struct MatchStack {
        current: unsafe extern "C" fn(*mut c_void) -> *mut MatchCursor,
        push: unsafe extern "C" fn(*mut c_void, MatchCursor),
        pop: unsafe extern "C" fn(*mut c_void),
    }
    #[repr(C)]
    struct RecordNames<'a> {
        directory: ResolutionCatalog<'a>,
        module_name: NameBytes,
        imports: crate::names::NameRows,
        tracking: u32,
    }
    fn host() -> Host {
        Host {
            fail,
            actual,
            explicit_argument,
            has_type,
            same_type,
            keep_type,
            push_type,
            push_value,
            child,
            element,
            view,
            dataset_syntax,
            cfn_slot,
            type_name,
            track_record_name,
        }
    }
    #[repr(C)]
    struct BoundArgument {
        value: *mut c_void,
        wrapped: u32,
    }

    #[repr(C)]
    struct InstanceProduct {
        key: InstanceName,
        name: *mut c_void,
        bindings: *mut c_void,
    }

    #[repr(C)]
    struct InstanceHost {
        implementation: unsafe extern "C" fn(*mut c_void),
        external: unsafe extern "C" fn(*mut c_void),
        take_type: unsafe extern "C" fn(*mut c_void) -> BoundArgument,
        release_type: unsafe extern "C" fn(*mut c_void),
        append: unsafe extern "C" fn(*mut c_void, NameBytes) -> bool,
        nonzero_error: unsafe extern "C" fn(*mut c_void, u64, NameBytes),
        uses: unsafe extern "C" fn(*mut c_void) -> u32,
    }

    const INSTANCE_HOST: InstanceHost = InstanceHost {
        implementation, external, take_type, release_type,
        append: append_instance_key, nonzero_error, uses,
    };

    unsafe extern "C" {
        #[link_name = "bootstrap.generic_instance::specialize_start"]
        fn specialize_start(
            function: wire::SignatureNode,
            actual_count: u64,
            explicit_count: wire::Optional<u64>,
        ) -> SpecializeCursor;
        #[link_name = "bootstrap.generic_instance::walk_specialization"]
        fn walk_specialization(
            state: *mut SpecializeCursor, host: Host, context: *mut c_void,
            stack: MatchStack, names: RecordNames<'_>,
        ) -> SpecializationNeed;
        #[link_name = "bootstrap.generic_instance::bind_instance"]
        fn bind_instance(
            function: wire::SignatureNode,
            tracking: u32,
            product: InstanceProduct,
            host: InstanceHost,
            context: *mut c_void,
        ) -> InstanceChecks;
        #[link_name = "bootstrap.generic_instance::is_open"]
        fn is_open_b(
            type_storage: wire::StorageView,
            types: wire::Slice,
            value_storage: wire::StorageView,
            values: wire::Slice,
        ) -> u32;
    }

    #[repr(u32)]
    enum Problem {
        GenericArguments,
        TypePosition,
        TypeWrapped,
        ExplicitFamily,
        Resource,
        MissingType,
        ConstShape,
        RepeatCount,
        MissingValue,
        ValueDomain,
        ViewExpected,
        TypeParameterArguments,
        InferredFamily,
        TypeMismatch,
        CfnType,
        CfnArity,
        CfnTypeArgument,
        CfnAccess,
        CfnPosition,
        ResultType,
        ResultTypeArgument,
        ArrayType,
        ArrayElement,
        ArrayArity,
        RecordType,
        RecordTypeArgument,
        DatasetCount,
        CfnValue,
        CfnValueArity,
        ResultValue,
        ArrayValue,
        ArrayCount,
        RecordValue,
        RecordConstConflict,
        UnknownRecordType,
        UnknownRecordValue,
    }

    #[derive(Clone, Copy)]
    struct Context<'a> {
        world: &'a World,
        callee: &'a Arc<Definition>,
        source: &'a Source,
        module: &'a str,
        imports: &'a crate::names::Imports,
        span: Span,
    }
    type ReadSourceArgument<'a> = dyn Fn(usize) -> crate::frontend::Call<'a, Result<Actual<'static>>> + 'a;

    enum Actuals<'a, 'b> {
        Prepared(&'a [Actual<'b>]),
        Projected { count: usize, read: &'a dyn Fn(usize) -> Actual<'b> },
        Source { values: Vec<Option<Actual<'b>>>, read: &'a ReadSourceArgument<'a> },
    }

    struct Frame<'a, 'b> {
        context: Context<'a>,
        actuals: Actuals<'a, 'b>,
        projected: Option<Actual<'b>>,
        explicit: Option<&'a [GenericArgument]>,
        current: Option<Ty>,
        matches: Vec<Matching>,
        types: Vec<TypeArgument>,
        values: Vec<u32>,
        error: Option<Diagnostic>,
    }
    unsafe fn frame<'a, 'b>(raw: *mut c_void) -> &'a mut Frame<'a, 'b> {
        unsafe { &mut *raw.cast() }
    }
    unsafe fn ty<'a>(raw: *const c_void) -> &'a Ty {
        unsafe { &*raw.cast() }
    }
    unsafe fn semantic<'a>(value: SemanticInfo) -> &'a TypeName {
        unsafe { &*value.value.cast() }
    }
    unsafe fn text<'a>(value: NameBytes) -> &'a str {
        unsafe {
            std::str::from_utf8_unchecked(std::slice::from_raw_parts(
                value.bytes,
                value.length as usize,
            ))
        }
    }
    fn optional(value: Option<u32>) -> wire::Optional<u32> {
        wire::Optional {
            present: u32::from(value.is_some()),
            value: value.unwrap_or(0),
        }
    }
    unsafe extern "C" fn fail(
        raw: *mut c_void,
        problem: Problem,
        name: NameBytes,
        actual: *const c_void,
        first: u32,
        second: u32,
    ) {
        let f = unsafe { frame(raw) };
        let name = unsafe { text(name) };
        let (code, message): (&'static str, String) = match problem {
            Problem::UnknownRecordType => ("B031", format!("未知或不明确的记录类型 {name}")),
            Problem::UnknownRecordValue => ("B031", format!("未知记录 {name}")),
            Problem::GenericArguments => (
                "B235",
                "泛型实参必须完整给出，或只给全部 const 实参并推导类型".into(),
            ),
            Problem::TypePosition => ("B231", "此泛型位置需要普通值类型".into()),
            Problem::TypeWrapped => ("B231", "类型实参不能直接是资源包装".into()),
            Problem::ExplicitFamily => (
                "B231",
                format!(
                    "类型 {} 不属于参数 {name} 的允许集合",
                    f.current.as_ref().unwrap().name
                ),
            ),
            Problem::Resource => ("B231", "资源句柄不能用于普通值类型参数推导".into()),
            Problem::MissingType => (
                "B231",
                format!("无法推导类型参数 {name}，请显式指定全部类型实参"),
            ),
            Problem::ConstShape => ("B235", "const 实参需要 u32 编译期表达式".into()),
            Problem::RepeatCount => ("B235", "const 参数的重复静态推导不一致".into()),
            Problem::MissingValue => (
                "B235",
                format!("const 参数 {name} 无法从静态形状或名义类型推导，请显式指定"),
            ),
            Problem::ValueDomain => (
                "B235",
                format!("const 实参 {first} 不属于 {name} 的允许值域"),
            ),
            Problem::ViewExpected => ("B231", "view 类型参数需要不可变 view 实参或位置".into()),
            Problem::TypeParameterArguments => {
                ("B232", "类型参数已代表完整类型，不能再附加实参".into())
            }
            Problem::InferredFamily => (
                "B231",
                format!(
                    "类型 {} 不满足参数 {name} 的普通值类型或有限集合约束",
                    unsafe { ty(actual) }.name
                ),
            ),
            Problem::TypeMismatch => (
                "B124",
                format!(
                    "类型不匹配：需要 {}，实际为 {}",
                    f.current.as_ref().unwrap().name,
                    unsafe { ty(actual) }.name
                ),
            ),
            Problem::CfnType => ("B263", "cfn类型推导需要相同函数签名种类".into()),
            Problem::CfnArity => ("B263", "cfn类型推导需要相同参数数量".into()),
            Problem::CfnTypeArgument => ("B263", "cfn签名只接受类型".into()),
            Problem::CfnAccess => ("B124", "cfn参数访问方式不匹配".into()),
            Problem::CfnPosition => ("B263", "cfn位置参数使用read<T>／write<T>／inout<T>".into()),
            Problem::ResultType => ("B269", "结果类型推导需要相同结果种类".into()),
            Problem::ResultTypeArgument => ("B269", "结果实参需要类型".into()),
            Problem::ArrayType => ("B238", "array 类型推导需要相同数组种类".into()),
            Problem::ArrayElement => ("B238", "array 首参数需要值类型".into()),
            Problem::ArrayArity => ("B238", "array 需要元素类型和固定长度".into()),
            Problem::RecordType => (
                "B232",
                format!(
                    "不能从 {} 推导记录 {name} 的类型参数",
                    unsafe { ty(actual) }.name
                ),
            ),
            Problem::RecordTypeArgument => ("B232", "记录类型位置需要类型实参".into()),
            Problem::DatasetCount => ("B235", "dataset 的重复长度推导不一致".into()),
            Problem::CfnValue => ("B263", "cfn const推导需要同类函数签名".into()),
            Problem::CfnValueArity => ("B263", "cfn const推导需要相同参数数量".into()),
            Problem::ResultValue => ("B269", "结果 const 推导需要相同结果种类".into()),
            Problem::ArrayValue => ("B238", "array 值推导需要相同数组种类".into()),
            Problem::ArrayCount => ("B235", "array 的重复长度推导不一致".into()),
            Problem::RecordValue => ("B232", "无法从不同名义记录推导 const 参数".into()),
            Problem::RecordConstConflict => (
                "B235",
                format!("const 参数 {name} 的名义实参不一致：{first} 与 {second}"),
            ),
        };
        f.error = Some(Diagnostic {
            source: if matches!(problem, Problem::UnknownRecordType | Problem::UnknownRecordValue) {
                f.context.callee.source.clone()
            } else {
                f.context.source.clone()
            },
            span: f.context.span,
            code,
            message,
        });
    }
    unsafe extern "C" fn actual(raw: *mut c_void, index: u64) -> ActualArgument {
        let f = unsafe { frame(raw) };
        let selected: Option<&Actual<'_>> = match &f.actuals {
            Actuals::Prepared(actuals) => Some(&actuals[index as usize]),
            // The B specialization cursor requests another actual only after the
            // current match is done. Until then the frame owns this projected Ty.
            Actuals::Projected { read, .. } => Some(f.projected.insert(read(index as usize))),
            Actuals::Source { values, .. } => values[index as usize].as_ref(),
        };
        ActualArgument {
            ty: selected.and_then(|actual| actual.ty.as_deref()).map_or_else(TypeInfo::absent, TypeInfo::of),
            count: optional(selected.and_then(|actual| actual.count)),
            ready: u32::from(selected.is_some()),
        }
    }
    unsafe extern "C" fn explicit_argument(raw: *mut c_void, index: u64) -> SemanticInfo {
        match &unsafe { &*raw.cast::<Frame<'_, '_>>() }.explicit.unwrap()[index as usize] {
            GenericArgument::Type(value) => SemanticInfo::of(value),
            GenericArgument::Value(_) => SemanticInfo::absent(),
        }
    }
    unsafe extern "C" fn has_type(raw: *mut c_void) -> u32 {
        u32::from(unsafe { &*raw.cast::<Frame<'_, '_>>() }.current.is_some())
    }
    unsafe extern "C" fn same_type(raw: *mut c_void, value: *const c_void) -> u32 {
        u32::from(
            unsafe { &*raw.cast::<Frame<'_, '_>>() }
                .current
                .as_ref()
                .unwrap()
                .same_layout(unsafe { ty(value) }),
        )
    }
    unsafe extern "C" fn keep_type(raw: *mut c_void, value: *const c_void) {
        // The candidate may belong to the synchronous World-query continuation.
        // The inferred result must own it after that actual temporary is released.
        unsafe { frame(raw) }.current = Some(unsafe { ty(value) }.clone());
    }
    unsafe extern "C" fn push_type(raw: *mut c_void) {
        let f = unsafe { frame(raw) };
        let value = f.current.take().unwrap();
        let syntax = value.syntax();
        f.types.push(TypeArgument {
            name: value.name,
            syntax,
        });
    }
    unsafe extern "C" fn push_value(raw: *mut c_void, value: u32) {
        unsafe { frame(raw) }.values.push(value);
    }
    unsafe extern "C" fn child(value: *const c_void, index: u64) -> TypeInfo {
        TypeInfo::of(&unsafe { ty(value) }.arguments[index as usize])
    }
    unsafe extern "C" fn element(value: *const c_void) -> TypeInfo {
        TypeInfo::of(unsafe { ty(value) }.array.as_ref().unwrap())
    }
    unsafe extern "C" fn view(value: *const c_void) -> TypeInfo {
        TypeInfo::of(unsafe { ty(value) }.view.as_ref().unwrap())
    }
    unsafe extern "C" fn dataset_syntax(value: *const c_void) -> SemanticInfo {
        SemanticInfo::of(unsafe { ty(value) }.dataset.as_ref().unwrap())
    }
    unsafe extern "C" fn cfn_slot(value: *const c_void, index: u64) -> CfnSlot {
        let function = unsafe { ty(value) }.function.as_ref().unwrap();
        if index == 0 {
            CfnSlot {
                ty: SemanticInfo::of(&function.result),
                access: 0,
            }
        } else {
            let (access, syntax) = &function.parameters[index as usize - 1];
            CfnSlot {
                ty: SemanticInfo::of(syntax),
                access: *access as u32,
            }
        }
    }
    async fn family(c: Context<'_>, index: u64, value: &Ty, span: Span) -> Result<bool> {
        unsafe { c.world.call(c.world.family_accepts(
            &c.callee.function.types().at(index as usize).family(),
            value,
            &c.callee.source,
            span,
            &c.callee.module,
            &c.callee.imports,
            &mut crate::frontend::ActiveTypes::default(),
        )).await }
    }
    unsafe extern "C" fn type_name(value: *const c_void, index: u64) -> NameBytes {
        NameBytes::new(&unsafe { ty(value) }.arguments[index as usize].name)
    }
    unsafe extern "C" fn track_record_name(raw: *mut c_void, name: NameBytes) {
        let context = unsafe { frame(raw) }.context;
        let input = crate::build::Declaration::RecordName {
            name: unsafe { text(name) }.into(),
            module: context.callee.module.clone(),
            imports: context.callee.imports.iter().map(str::to_owned).collect(),
        };
        context.world.build_declarations.as_ref().unwrap().borrow_mut().insert(input);
    }

    struct InstanceFrame<'a> {
        world: &'a World,
        base: &'a str,
        definition: &'a Arc<Definition>,
        arguments: std::vec::IntoIter<TypeArgument>,
        values: Values<'a>,
        name: String,
        bindings: Bindings,
        error: Option<Diagnostic>,
    }
    unsafe fn instance_frame<'a>(raw: *mut c_void) -> &'a mut InstanceFrame<'a> {
        unsafe { &mut *raw.cast() }
    }
    unsafe extern "C" fn implementation(raw: *mut c_void) {
        let f = unsafe { instance_frame(raw) };
        f.world
            .build_declarations
            .as_ref()
            .unwrap()
            .borrow_mut()
            .insert(crate::build::Declaration::Implementation(f.base.into()));
    }
    unsafe extern "C" fn external(raw: *mut c_void) {
        let f = unsafe { instance_frame(raw) };
        f.world
            .build_declarations
            .as_ref()
            .unwrap()
            .borrow_mut()
            .insert(crate::build::Declaration::External(f.base.into()));
    }
    unsafe extern "C" fn instance_type_name(raw: *mut c_void, index: u64) -> NameBytes {
        let arguments = unsafe { &*raw.cast::<std::vec::IntoIter<TypeArgument>>() };
        NameBytes::new(&arguments.as_slice()[index as usize].name)
    }

    unsafe extern "C" fn take_type(raw: *mut c_void) -> BoundArgument {
        let frame = unsafe { instance_frame(raw) };
        let value = frame.arguments.next().unwrap().syntax;
        let wrapped = u32::from(value.dataset || value.view || value.tile);
        BoundArgument { value: Box::into_raw(Box::new(value)).cast(), wrapped }
    }

    unsafe extern "C" fn nonzero_error(raw: *mut c_void, index: u64, name: NameBytes) {
        let f = unsafe { instance_frame(raw) };
        let name = unsafe { text(name) };
        f.error = Some(Diagnostic {
            source: f.definition.source.clone(),
            span: f.definition.function.contracts().at(index as usize).span(),
            code: "B226",
            message: format!("const 参数 {name}=0 不满足 requires nonzero({name})"),
        });
    }
    unsafe extern "C" fn uses(raw: *mut c_void) -> u32 {
        let f = unsafe { instance_frame(raw) };
        match f
            .bindings
            .check_function(&f.definition.function, &f.definition.source)
        {
            Ok(()) => 1,
            Err(error) => {
                f.error = Some(error);
                0
            }
        }
    }
    struct Matching {
        cursor: MatchCursor,
        // Dataset and cfn-slot queries are distinct actual values. A child cannot
        // replace an actual Ty still borrowed by the parent's remaining slots.
        actual: Option<Box<Ty>>,
        child: Option<Box<Ty>>,
    }
    struct Specialization<'a, 'b> {
        data: Box<Frame<'a, 'b>>,
        cursor: SpecializeCursor,
    }
    unsafe extern "C" fn current_match(raw: *mut c_void) -> *mut MatchCursor {
        let frame = unsafe { frame(raw) };
        frame.matches.last_mut().map_or(ptr::null_mut(), |active| &mut active.cursor)
    }
    unsafe extern "C" fn push_match(raw: *mut c_void, cursor: MatchCursor) {
        unsafe { frame(raw) }.matches.push(Matching { cursor, actual: None, child: None });
    }
    unsafe extern "C" fn pop_match(raw: *mut c_void) {
        drop(unsafe { frame(raw) }.matches.pop());
    }
    const MATCH_STACK: MatchStack = MatchStack { current: current_match, push: push_match, pop: pop_match };

    impl<'a, 'b> Specialization<'a, 'b> {
        fn new(
            world: &'a World,
            key: &'a str,
            actuals: Actuals<'a, 'b>,
            explicit: Option<&'a [GenericArgument]>,
            (source, module, imports): (&'a Source, &'a str, &'a crate::names::Imports),
            span: Span,
        ) -> Self {
            let callee = &world.functions[key];
            let count = match &actuals {
                Actuals::Prepared(values) => values.len(),
                Actuals::Projected { count, .. } => *count,
                Actuals::Source { values, .. } => values.len(),
            };
            let cursor = unsafe {
                specialize_start(
                    callee.function.signature_node(),
                    count as u64,
                    wire::Optional {
                        present: u32::from(explicit.is_some()),
                        value: explicit.map_or(0, |v| v.len() as u64),
                    },
                )
            };
            Self {
                data: Box::new(Frame {
                    context: Context {
                        world,
                        callee,
                        source,
                        module,
                        imports,
                        span,
                    },
                    actuals,
                    projected: None,
                    explicit,
                    current: None,
                    matches: Vec::new(),
                    types: Vec::new(),
                    values: Vec::new(),
                    error: None,
                }),
                cursor,
            }
        }
        fn advance(&mut self) -> SpecializationNeed {
            let c = self.data.context;
            let names = RecordNames {
                directory: c.world.declarations.records.resolution_catalog(),
                module_name: NameBytes::new(&c.callee.module),
                imports: c.callee.imports.view(),
                tracking: u32::from(c.world.build_declarations.is_some()),
            };
            unsafe { walk_specialization(&mut self.cursor, host(), ptr::from_mut(&mut *self.data).cast(), MATCH_STACK, names) }
        }
    }
    pub(crate) async fn specialize(
        world: &World,
        key: &str,
        actuals: &[Actual<'_>],
        explicit: Option<&[GenericArgument]>,
        context: (&Source, &str, &crate::names::Imports),
        span: Span,
    ) -> Result<Instance> {
        specialize_actuals(world, key, Actuals::Prepared(actuals), explicit, context, span).await
    }

    pub(crate) async fn specialize_projected<'a, 'b>(
        world: &World,
        key: &str,
        count: usize,
        read: &'a dyn Fn(usize) -> Actual<'b>,
        explicit: Option<&[GenericArgument]>,
        context: (&Source, &str, &crate::names::Imports),
        span: Span,
    ) -> Result<Instance> {
        specialize_actuals(world, key, Actuals::Projected { count, read }, explicit, context, span).await
    }

    pub(crate) async fn specialize_source<'a>(
        world: &'a World,
        key: &'a str,
        count: usize,
        read: &'a ReadSourceArgument<'a>,
        explicit: Option<&'a [GenericArgument]>,
        context: (&'a Source, &'a str, &'a crate::names::Imports),
        span: Span,
    ) -> Result<Instance> {
        let mut values = Vec::with_capacity(count);
        values.resize_with(count, || None);
        specialize_actuals(world, key, Actuals::Source { values, read }, explicit, context, span).await
    }

    async fn specialize_actuals<'a, 'b>(
        world: &'a World,
        key: &'a str,
        actuals: Actuals<'a, 'b>,
        explicit: Option<&'a [GenericArgument]>,
        context: (&'a Source, &'a str, &'a crate::names::Imports),
        span: Span,
    ) -> Result<Instance> {
        let mut query = Specialization::new(world, key, actuals, explicit, context, span);
        loop {
            let c = query.data.context;
            let need = query.advance();
            match need {
                SpecializationNeed::Failed => return Err(query.data.error.take().unwrap()),
                SpecializationNeed::SourceArgument => {
                    let index = query.cursor.position as usize;
                    let Actuals::Source { values, read } = &mut query.data.actuals else {
                        unsafe { std::hint::unreachable_unchecked() }
                    };
                    values[index] = Some(read(index).await?);
                }
                SpecializationNeed::Instantiate => {
                    let data = query.data;
                    return unsafe {
                        world.call(Instantiation::new(world, key, data.context.callee, data.types,
                            Values::Owned(data.values)).drive()).await
                    };
                }
                SpecializationNeed::ExplicitType => {
                    let input = unsafe { semantic(query.cursor.semantic) };
                    query.data.current = Some(if query.cursor.unit != 0 {
                        Ty::unit()
                    } else {
                        unsafe { c.world.call(c.world.ty(input, c.source, c.span, c.module, c.imports)).await }?
                    });
                }
                SpecializationNeed::ExplicitDataset => {
                    let input = unsafe { semantic(query.cursor.semantic) };
                    let count = unsafe { c.world.call(c.world.shape(&input.count, c.source, c.span, c.module, c.imports)).await }?;
                    query.data.current = Some(Ty::owned_dataset(
                        query.data.current.take().unwrap().syntax(),
                        count,
                    ));
                }
                SpecializationNeed::FamilyCurrent => {
                    query.cursor.scalar = u32::from(unsafe { c.world.call(family(
                        c,
                        query.cursor.index,
                        query.data.current.as_ref().unwrap(),
                        c.callee.function.span(),
                    )).await }?);
                }
                SpecializationNeed::ExplicitValue => {
                    let input = query.data.explicit.unwrap()
                        [(query.cursor.first_value + query.cursor.index) as usize]
                        .borrowed_shape()
                        .unwrap();
                    query.cursor.scalar = unsafe { c.world.call(crate::check::borrowed_shape(c.world, Some(input), c.source, c.span, c.module, c.imports)).await }?.unwrap();
                }
                SpecializationNeed::FamilyActual => {
                    let m = query.data.matches.last_mut().unwrap();
                    m.cursor.scalar = u32::from(unsafe { c.world.call(family(
                        c,
                        m.cursor.index,
                        ty(m.cursor.actual.value),
                        c.span,
                    )).await }?);
                }
                SpecializationNeed::ActualType | SpecializationNeed::ChildType => {
                    let m = query.data.matches.last_mut().unwrap();
                    let input = unsafe { semantic(m.cursor.semantic) };
                    let actual = Box::new(if m.cursor.unit != 0 {
                        Ty::unit()
                    } else {
                        unsafe { c.world.call(c.world.ty(input, c.source, c.span, &c.callee.module, &c.callee.imports)).await }?
                    });
                    let description = TypeInfo::of(&actual);
                    match need {
                        SpecializationNeed::ActualType => {
                            m.actual = Some(actual);
                            m.cursor.actual = description;
                        }
                        _ => {
                            m.child = Some(actual);
                            m.cursor.next_actual = description;
                        }
                    }
                }
            }
        }
    }
    enum Values<'a> {
        Borrowed(&'a [u32]),
        Owned(Vec<u32>),
    }
    impl Values<'_> {
        fn as_slice(&self) -> &[u32] {
            match self {
                Self::Borrowed(v) => v,
                Self::Owned(v) => v,
            }
        }
    }
    pub(super) struct Instantiation<'a> {
        world: &'a World,
        base: &'a str,
        definition: &'a Arc<Definition>,
        arguments: Vec<TypeArgument>,
        values: Values<'a>,
    }
    impl<'a> Instantiation<'a> {
        fn new(
            world: &'a World,
            base: &'a str,
            definition: &'a Arc<Definition>,
            arguments: Vec<TypeArgument>,
            values: Values<'a>,
        ) -> Self {
            Self { world, base, definition, arguments, values }
        }

        fn bind(self) -> Result<(Instance, InstanceChecks)> {
            let mut frame = InstanceFrame {
                world: self.world,
                base: self.base,
                definition: self.definition,
                arguments: self.arguments.into_iter(),
                values: self.values,
                name: String::new(),
                bindings: Bindings::default(),
                error: None,
            };
            let context = &raw mut frame;
            let key = InstanceName {
                base: NameBytes::new(frame.base),
                type_context: unsafe { (&raw mut (*context).arguments).cast() },
                type_name: instance_type_name,
                type_count: frame.arguments.len() as u64,
                values: frame.values.as_slice().as_ptr(),
                value_count: frame.values.as_slice().len() as u64,
            };
            let product = InstanceProduct {
                key,
                name: unsafe { (&raw mut (*context).name).cast() },
                bindings: unsafe { (&raw mut (*context).bindings.0).cast() },
            };
            let checks = unsafe {
                bind_instance(
                    frame.definition.function.signature_node(),
                    u32::from(frame.world.build_declarations.is_some()),
                    product,
                    INSTANCE_HOST,
                    context.cast(),
                )
            };
            if let Some(error) = frame.error {
                return Err(error);
            }
            let instance = Instance {
                name: frame.name,
                definition: frame.definition.clone(),
                bindings: Arc::new(frame.bindings),
            };
            Ok((instance, checks))
        }

        async fn drive(self) -> Result<Instance> {
            let world = self.world;
            let (instance, checks) = self.bind()?;
            match checks {
                InstanceChecks::None => return Ok(instance),
                InstanceChecks::CAbiAndInterface => {
                    unsafe { world.call(crate::check::external::check_declaration(world, &instance)).await }?;
                }
                InstanceChecks::Interface => {}
            }
            unsafe { world.call(world.check_interface_types(&instance.definition, &instance.bindings)).await }?;
            Ok(instance)
        }
    }
    pub(crate) async fn instantiate(
        world: &World,
        base: &str,
        definition: &Arc<Definition>,
        arguments: Vec<TypeArgument>,
        values: &[u32],
    ) -> Result<Instance> {
        unsafe { world.call(Instantiation::new(world, base, definition, arguments, Values::Borrowed(values)).drive()).await }
    }

    pub(crate) fn is_open(
        types: &syntax::List<wire::TypeParameterNode>,
        values: &syntax::List<wire::ValueParameterNode>,
    ) -> bool {
        unsafe {
            is_open_b(
                types.source_view().storage(),
                types.source_slice(),
                values.source_view().storage(),
                values.source_slice(),
            ) != 0
        }
    }
}
pub(crate) use instance::{specialize, specialize_projected, specialize_source};

pub(crate) struct Actual<'a> {
    pub ty: Option<std::borrow::Cow<'a, Ty>>,
    pub count: Option<u32>,
}

impl<'a> Actual<'a> {
    pub(crate) fn dataset(element: &Ty, count: Option<u32>) -> Self {
        Self { ty: Some(std::borrow::Cow::Owned(Ty::owned_dataset(element.syntax(), count))), count }
    }
    pub fn value(ty: &'a Ty) -> Self {
        Self { ty: Some(std::borrow::Cow::Borrowed(ty)), count: None }
    }
}

pub(crate) use instance::is_open;
#[repr(C)]
#[derive(Clone, Copy)]
struct NameBytes { bytes: *const u8, length: u64 }
impl NameBytes {
    fn new(text: &str) -> Self { Self { bytes: text.as_ptr(), length: text.len() as u64 } }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct InstanceName {
    base: NameBytes,
    type_context: *mut c_void,
    type_name: unsafe extern "C" fn(*mut c_void, u64) -> NameBytes,
    type_count: u64,
    values: *const u32,
    value_count: u64,
}
unsafe extern "C" {
    #[link_name = "bootstrap.instance_domain::emit_key"]
    fn emit_instance_key(name: InstanceName, output: *mut c_void,
        append: unsafe extern "C" fn(*mut c_void, NameBytes) -> bool) -> bool;

}

unsafe extern "C" fn next_instance_type<'a, I: ExactSizeIterator<Item = &'a str>>(context: *mut c_void, _: u64) -> NameBytes {
    let types = unsafe { &mut *context.cast::<I>() };
    // The encoder never reads past the exact number of original arguments.
    NameBytes::new(unsafe { types.next().unwrap_unchecked() })
}

unsafe extern "C" fn append_instance_key(output: *mut c_void, part: NameBytes) -> bool {
    let output = unsafe { &mut *output.cast::<String>() };
    let bytes = unsafe { std::slice::from_raw_parts(part.bytes, part.length as usize) };
    // Parts are original UTF-8 names or ASCII punctuation and digits.
    output.push_str(unsafe { std::str::from_utf8_unchecked(bytes) });
    true
}

fn with_instance_name<'a, I: ExactSizeIterator<Item = &'a str>, T>(
    base: &str,
    mut types: I,
    values: &[u32],
    consume: impl FnOnce(InstanceName) -> T,
) -> T {
    consume(InstanceName {
        base: NameBytes::new(base),
        type_context: std::ptr::from_mut(&mut types).cast(),
        type_name: next_instance_type::<I>,
        type_count: types.len() as u64,
        values: values.as_ptr(),
        value_count: values.len() as u64,
    })
}

pub(crate) fn key<'a, I: IntoIterator<Item = &'a str>>(base: &str, types: I, values: &[u32]) -> String
where
    I::IntoIter: ExactSizeIterator,
{
    with_instance_name(base, types.into_iter(), values, |name| {
        let mut output = String::with_capacity(base.len() + 2);
        unsafe { emit_instance_key(name, std::ptr::from_mut(&mut output).cast(), append_instance_key) };
        output
    })
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(crate) struct BindingView<'a> {
    rows: *mut c_void,
    count: u64,
    owner: PhantomData<&'a Bindings>,
}

#[repr(C)]
#[derive(Default)]
struct BindingTable {
    view: BindingView<'static>,
    capacity: u64,
}

#[derive(Default)]
pub(crate) struct Bindings(BindingTable);

// Insertion requires exclusive ownership. Published instances share immutable
// B rows and TypeName values, and the last owner releases both.
unsafe impl Send for Bindings {}
unsafe impl Sync for Bindings {}

unsafe extern "C" {
    #[link_name = "bootstrap.generic_bindings::bind_type"]
    fn bind_type(table: &mut BindingTable, name: NameBytes, value: *mut c_void, wrapped: u32,
        release: unsafe extern "C" fn(*mut c_void)) -> bool;
    #[link_name = "bootstrap.generic_bindings::bind_value"]
    fn bind_value(table: &mut BindingTable, name: NameBytes, value: u32) -> bool;
    #[link_name = "bootstrap.generic_bindings::bound_type"]
    fn bound_type(table: BindingView<'_>, name: NameBytes) -> *const c_void;
    #[link_name = "bootstrap.generic_bindings::bound_value"]
    fn bound_value(table: BindingView<'_>, name: NameBytes) -> crate::syntax::wire::Optional<u32>;
    #[link_name = "bootstrap.generic_bindings::release"]
    fn release_bindings(table: BindingView<'_>, release: unsafe extern "C" fn(*mut c_void));
}

unsafe extern "C" fn release_type(value: *mut c_void) {
    drop(unsafe { Box::from_raw(value.cast::<TypeName>()) });
}

impl Drop for Bindings {
    fn drop(&mut self) {
        if !self.0.view.rows.is_null() {
            unsafe { release_bindings(self.view(), release_type) };
        }
    }
}

// A bound call reads the original instance; it does not rewrite its source node.
pub(crate) enum TypeCall<'a> { Builtin(&'a str), Construct(&'a TypeName) }

impl<'a> TypeCall<'a> {
    pub(crate) fn from_bound(actual: &'a TypeName) -> Self {
        if actual.arguments.is_empty() && crate::ir::layout::Builtin::recognize(&actual.name).is_scalar() {
            Self::Builtin(&actual.name)
        } else {
            Self::Construct(actual)
        }
    }
}

impl Bindings {
    pub(crate) fn view(&self) -> BindingView<'_> { self.0.view }
    pub(crate) fn add_type(&mut self, name: &str, value: TypeName) {
        let wrapped = u32::from(value.dataset || value.view || value.tile);
        let value = Box::into_raw(Box::new(value)).cast();
        if !unsafe { bind_type(&mut self.0, NameBytes::new(name), value, wrapped, release_type) } {
            std::process::abort();
        }
    }
    pub(crate) fn add_value(&mut self, name: &str, value: u32) {
        if !unsafe { bind_value(&mut self.0, NameBytes::new(name), value) } {
            std::process::abort();
        }
    }
    pub(crate) fn value(&self, name: &str) -> Option<u32> {
        let value = unsafe { bound_value(self.view(), NameBytes::new(name)) };
        (value.present != 0).then_some(value.value)
    }
    pub(crate) fn type_call(&self,name:&str)->Option<TypeCall<'_>> {
        let actual = unsafe { bound_type(self.view(), NameBytes::new(name)).cast::<TypeName>().as_ref()? };
        Some(TypeCall::from_bound(actual))
    }
    fn check_uses(
        &self, source: &Source,
        inspect: impl FnOnce(BindingView<'_>) -> crate::syntax::wire::UseError,
    ) -> Result<()> {
        if self.0.view.count == 0 { return Ok(()); }
        let error = inspect(self.view());
        if error.code == 0 { return Ok(()); }
        let (code, message) = [
            ("B232", "类型参数已代表完整具体类型，不能再附加类型实参"),
            ("B232", "资源包装的元素需要普通存储类型，不能再次包装资源"),
            ("B232", "类型参数已代表完整类型，不能再附加实参"),
            ("B235", "const 参数不是可调用函数"),
            ("B235", "局部绑定不能覆盖本函数的 const 参数"),
        ][error.code as usize - 1];
        source.fail(Span { start: error.span.start as usize, end: error.span.end as usize }, code, message)
    }
    fn check_type(&self, ty: &crate::syntax::Type, source: &Source, span: Span) -> Result<()> {
        let span = crate::syntax::wire::Span { start: span.start as u64, end: span.end as u64 };
        self.check_uses(source, |bindings| ty.bound_uses(bindings, span))
    }
    fn check_function(&self, function: &crate::syntax::Function, source: &Source) -> Result<()> {
        self.check_uses(source, |bindings| function.bound_uses(bindings))
    }
    pub(crate) fn check_expression(&self, expression: &crate::syntax::Expr, source: &Source) -> Result<()> {
        self.check_uses(source, |bindings| expression.bound_uses(bindings))
    }
    pub(crate) async fn type_name(
        self: &std::sync::Arc<Self>, world: &World, source_type: &crate::syntax::Type,
        context: (&Source, &str, &crate::names::Imports), span: Span,
    ) -> Result<TypeName> {
        self.check_type(source_type, context.0, span)?;
        unsafe { world.call(source_bind::type_name(self, world, source_type, context, span)) .await }
    }
    pub(crate) async fn arguments(
        self: &std::sync::Arc<Self>, world: &World,
        arguments: &crate::syntax::List<crate::syntax::wire::ArgumentNode>,
        context: (&Source, &str, &crate::names::Imports), span: Span,
    ) -> Result<Vec<GenericArgument>> {
        unsafe { world.call(source_bind::arguments(self, world, arguments, context, span)) .await }
    }

}

#[derive(Clone)]
pub(crate) struct Instance {
    pub name:String,
    pub definition:std::sync::Arc<crate::Definition>,
    pub bindings:std::sync::Arc<Bindings>,
}
impl Instance {
    pub(crate) async fn parameter(&self, world:&World, parameter:crate::syntax::Param)->Result<Param>{
        let definition=&self.definition;
        Ok(Param{name:parameter.name().into(),access:parameter.access(),span:parameter.span(),
            ty:unsafe { world.call(self.bindings.type_name(world,&parameter.ty(),
                (&definition.source,&definition.module,&definition.imports),parameter.span())) .await }?})
    }
    pub(crate) fn parameters<'a>(&'a self,world:&'a World)->impl Iterator<Item=impl std::future::Future<Output=Result<Param>>+'a>+'a{
        self.definition.function.params().into_iter().map(move|parameter|self.parameter(world,parameter))
    }
    pub(crate) fn contracts(&self) -> impl Iterator<Item = FunctionContract> + '_ {
        self.definition.function.contracts().iter()
            .filter_map(|contract| source_bind::contract(contract, self.bindings.view()))
    }
}
#[derive(Clone)]
pub(crate) struct TypeArgument {
    pub name: String,
    pub syntax: TypeName,
}

pub(crate) use instance::instantiate;
pub(crate) fn validate_declaration(definition: &crate::Definition) -> Result<()> {
    let f = &definition.function;
    crate::check::validate_signature(definition)?;
    let error = unsafe { crate::syntax::wire::function_parameter_error(f.signature_node()) };
    parameter_diagnostic(error, &definition.source, f.span())
}
pub(crate) async fn for_each_instance(
    world: &World,
    base: &str,
    definition: &std::sync::Arc<crate::Definition>,
    mut consume: impl FnMut(Instance),
) -> Result<bool> {
    let f = &definition.function;
    unsafe { world.call(for_each_combination(
        world,
        &f.types(),
        &f.values(),
        (&definition.source, f.span(), &definition.module, &definition.imports),
        async |arguments, values| {
            let instance = unsafe { world.call(instantiate(world, base, definition, arguments, values)).await }?;
            consume(instance);
            Ok(())
        },
    )).await }
}
pub(crate) fn validate_record_parameters(record: &crate::syntax::Record, source: &Source) -> Result<()> {
    let error = unsafe { crate::syntax::wire::record_parameter_error(record.signature_node()) };
    parameter_diagnostic(error, source, record.span())
}

fn parameter_diagnostic(error: crate::syntax::wire::ParameterError, source: &Source, span: Span) -> Result<()> {
    use crate::syntax::wire::ParameterError;
    match error {
        ParameterError::Valid => Ok(()),
        ParameterError::TypeName => source.fail(span, "B231", "类型参数不能覆盖内置类型或当前声明名"),
        ParameterError::EmptyConstDomain => source.fail(span, "B235", "const 参数至少需要一个允许的 u32 值"),
        ParameterError::ConstName => source.fail(span, "B235", "const 参数不能覆盖内置名称、当前声明名或普通参数"),
    }
}

pub(crate) async fn for_each_combination(
    world: &World,
    types: &crate::syntax::List<crate::syntax::wire::TypeParameterNode>,
    values: &crate::syntax::List<crate::syntax::wire::ValueParameterNode>,
    (source, span, module, imports): (&Source, Span, &str, &crate::names::Imports),
    mut consume: impl std::ops::AsyncFnMut(Vec<TypeArgument>, &[u32]) -> Result<()>,
) -> Result<bool> {
    use crate::syntax::InstanceCombination;
    let mut combinations = values.instance_combinations(types, is_open(types, values));
    let mut domains = Vec::new();
    let mut sizes = Vec::new();
    loop {
        match combinations.step(&sizes) {
            InstanceCombination::Validate(name) => {
                world.validate_named_family(
                    name, (source, span, module, imports),
                ).await?;
            }
            InstanceCombination::Collect(family) => {
                let members = unsafe {
                    world.call(world.family_arguments(&family, source, span, module, imports)).await
                }?;
                sizes.push(members.len() as u64);
                domains.push(members);
            }
            InstanceCombination::Row(indices, row) => {
                let arguments = domains.iter().zip(indices)
                    .map(|(domain, &index)| domain[index as usize].clone()).collect();
                consume(arguments, row).await?;
            }
            InstanceCombination::Open => return Ok(true),
            InstanceCombination::Done => return Ok(false),
        }
    }
}
