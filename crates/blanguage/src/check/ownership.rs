//! 独占位置保留原存储：元素函数静态投影，CPU 普通调用传递实际借用地址。
use super::*;
pub(super) mod position {
    //! The original Position, Arc, set and vector containers remain native owners.
    use super::*;
    use owned_presence::{Presence, PresenceView, SharedNodeKind, PRESENCE_VIEW, drop_payload};
    use std::{ffi::c_void, collections::btree_set};
    type Address = *mut c_void;
    type EqualPosition = unsafe extern "C" fn(Address, Address) -> u32;
    #[repr(C)]
    struct SharedPositionSpan {
        positions: Address,
        count: usize,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_position::allocate_shared_positions"]
        fn allocate_shared_positions(bytes: usize) -> Address;
        #[link_name = "bootstrap.ownership_position::retain_shared_positions"]
        pub(in crate::check) fn retain_shared_positions(positions: Address);
        #[link_name = "bootstrap.ownership_position::release_shared_positions"]
        fn release_shared_positions(
            span: SharedPositionSpan, layout: &PresenceView,
            drop_payload: unsafe extern "C" fn(Address, SharedNodeKind),
        );
    }

    #[repr(C)]
    pub(in crate::check) struct SharedPositions {
        positions: std::ptr::NonNull<Position>,
        count: usize,
    }

    // B publishes immutable typed values and holds the shared references atomically.
    unsafe impl Send for SharedPositions {}
    unsafe impl Sync for SharedPositions {}

    impl SharedPositions {
        fn span(&self) -> SharedPositionSpan {
            SharedPositionSpan { positions: self.positions.cast::<c_void>().as_ptr(), count: self.count }
        }

    }

    fn allocate_shared<T>(count: usize) -> std::ptr::NonNull<T> {
        const { assert!(size_of::<T>() != 0 && align_of::<T>() <= 16); }
        let result = unsafe { allocate_shared_positions(count * size_of::<T>()) };
        unsafe { std::ptr::NonNull::new_unchecked(result.cast()) }
    }

    impl Default for SharedPositions {
        fn default() -> Self {
            Self { positions: std::ptr::NonNull::dangling(), count: 0 }
        }
    }

    impl From<Vec<Position>> for SharedPositions {
        fn from(mut values: Vec<Position>) -> Self {
            let count = values.len();
            if count == 0 {
                return Self::default();
            }
            let positions = allocate_shared::<Position>(count);
            unsafe {
                std::ptr::copy_nonoverlapping(values.as_ptr(), positions.as_ptr(), count);
                values.set_len(0);
            }
            Self { positions, count }
        }
    }

    impl FromIterator<Position> for SharedPositions {
        fn from_iter<I: IntoIterator<Item = Position>>(values: I) -> Self {
            Self::from(values.into_iter().collect::<Vec<_>>())
        }
    }

    impl std::ops::Deref for SharedPositions {
        type Target = [Position];

        fn deref(&self) -> &[Position] {
            unsafe { std::slice::from_raw_parts(self.positions.as_ptr(), self.count) }
        }
    }

    impl Clone for SharedPositions {
        fn clone(&self) -> Self {
            let span = self.span();
            if span.count != 0 {
                unsafe { retain_shared_positions(span.positions) };
            }
            Self { positions: self.positions, count: self.count }
        }
    }

    impl PartialEq for SharedPositions {
        fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() }
    }
    impl Eq for SharedPositions {}
    impl PartialOrd for SharedPositions {
        fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) }
    }
    impl Ord for SharedPositions {
        fn cmp(&self, other: &Self) -> std::cmp::Ordering {
            if self.positions == other.positions && self.count == other.count {
                return std::cmp::Ordering::Equal;
            }
            self[..].cmp(&other[..])
        }
    }

    impl Drop for SharedPositions {
        fn drop(&mut self) {
            let span = self.span();
            if span.count != 0 {
                unsafe { release_shared_positions(span, &PRESENCE_VIEW, drop_payload) };
            }
        }
    }

    #[repr(transparent)]
    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(in crate::check) struct PositionChild(SharedPositions);

    impl PositionChild {
        fn new(value: Position) -> Self {
            let position = allocate_shared::<Position>(1);
            unsafe { position.as_ptr().write(value) };
            Self(SharedPositions { positions: position, count: 1 })
        }
    }

    impl AsRef<Position> for PositionChild {
        fn as_ref(&self) -> &Position { self }
    }

    impl std::ops::Deref for PositionChild {
        type Target = Position;

        fn deref(&self) -> &Position {
            unsafe { self.0.positions.as_ref() }
        }
    }

    #[repr(C)]
    #[derive(Clone,Copy)]
    pub(in crate::check) struct PositionIndex {
        pub(in crate::check) kind: u32,
        value: u32,
        pub(in crate::check) identity: Address,
        reg: u64,
    }
    #[repr(C)]
    #[derive(Clone,Copy)]
    struct Node { kind:u32, owner:u64, member:u64, word:u64, index:PositionIndex, condition:Address, count:u64 }
    #[repr(C)]
    struct Item { node:Address, present:u32 }
    fn pointer<T>(value:&T)->Address {(value as *const T).cast_mut().cast()}
    pub(in crate::check) fn position_index(value:Option<&ApplicationIndex>)->PositionIndex {
        match value {
            None=>PositionIndex{kind:0,value:0,identity:std::ptr::null_mut(),reg:0},
            Some(ApplicationIndex::Constant(value))=>PositionIndex{kind:1,value:*value,identity:std::ptr::null_mut(),reg:0},
            Some(ApplicationIndex::Value(identity,reg))=>PositionIndex{kind:2,value:0,identity:pointer(identity),reg:*reg as u64},
        }
    }
    pub(in crate::check) unsafe fn required_index(value:PositionIndex)->ApplicationIndex {
        if value.kind==1 {ApplicationIndex::Constant(value.value)}else{ApplicationIndex::Value(unsafe{*value.identity.cast::<ValueIdentity>()},value.reg as Reg)}
    }
    unsafe fn actual_index(value:PositionIndex)->Option<ApplicationIndex> {if value.kind==0{None}else{Some(unsafe{required_index(value)})}}
    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(in crate::check) struct PositionView {
        payload_offset: usize,
        stride: usize,
        index_payload_offset: usize,
        index_register_offset: usize,
        index_width: usize,
        selection_payload_offset: usize,
        selection_width: usize,
    }

    pub(in crate::check) const POSITION_VIEW: PositionView = PositionView {
        // repr(C, u32) puts each tag before its aligned union of variant payloads.
        payload_offset: size_of::<u32>().next_multiple_of(align_of::<Position>()),
        stride: size_of::<Position>(),
        index_payload_offset: size_of::<u32>().next_multiple_of(align_of::<ApplicationIndex>()),
        index_register_offset: size_of::<ValueIdentity>().next_multiple_of(align_of::<Reg>()),
        index_width: size_of::<ApplicationIndex>(),
        selection_payload_offset: size_of::<u32>().next_multiple_of(align_of::<ApplicationSelection>()),
        selection_width: size_of::<ApplicationSelection>(),
    };

    pub(in crate::check) unsafe extern "C" fn equal(a:Address,b:Address)->u32 {u32::from(unsafe{&*a.cast::<Position>()==&*b.cast::<Position>()})}
    unsafe extern "C" fn presence_equal(a:Address,b:Address)->u32 {u32::from(unsafe{&*a.cast::<owned_presence::Presence>()==&*b.cast::<owned_presence::Presence>()})}
    unsafe extern "C" fn presence_uses_index(value:Address,at:PositionIndex)->u32 {
        u32::from(unsafe{&*value.cast::<owned_presence::Presence>()}.uses_index(unsafe{required_index(at)}))
    }
    unsafe extern "C" fn contains(set:Address,value:Address)->u32 {u32::from(unsafe{&*set.cast::<BTreeSet<Position>>()}.contains(unsafe{&*value.cast::<Position>()}))}
    // These are scalar keys for the original BTreeSet, never projected trees.
    unsafe extern "C" fn contains_parameter(set:Address,owner:u64,word:u64)->u32 {u32::from(unsafe{&*set.cast::<BTreeSet<Position>>()}.contains(&Position::Parameter(owner as usize,word as usize)))}
    unsafe extern "C" fn contains_element(set:Address,owner:u64,at:PositionIndex,word:u32)->u32 {u32::from(unsafe{&*set.cast::<BTreeSet<Position>>()}.contains(&Position::ApplicationElement(owner as usize,unsafe{required_index(at)},word)))}
    unsafe extern "C" fn contains_input(set:Address,owner:u64,member:u64,at:PositionIndex,word:u32)->u32 {u32::from(unsafe{&*set.cast::<BTreeSet<Position>>()}.contains(&Position::application_input(view::LoopInput{level:owner as usize,index:member as usize},unsafe{actual_index(at)},word)))}
    enum Iter { One(btree_set::Iter<'static,Position>), Difference(btree_set::Difference<'static,Position>) }
    unsafe extern "C" fn iterate(a:Address,b:Address)->Address {
        // The B traversal borrows the actual input sets and drops this iterator
        // before its synchronous caller returns or any owning set can be changed.
        let a:&'static BTreeSet<Position>=unsafe{&*a.cast::<BTreeSet<Position>>()};
        let iter=if b.is_null(){Iter::One(a.iter())}else{let b:&'static BTreeSet<Position>=unsafe{&*b.cast::<BTreeSet<Position>>()};Iter::Difference(a.difference(b))};
        Box::into_raw(Box::new(iter)).cast()
    }
    unsafe extern "C" fn next(value:Address)->Item {
        let item=match unsafe{&mut *value.cast::<Iter>()}{Iter::One(iter)=>iter.next(),Iter::Difference(iter)=>iter.next()};
        match item{Some(value)=>Item{node:pointer(value),present:1},None=>Item{node:std::ptr::null_mut(),present:0}}
    }
    unsafe extern "C" fn drop_iterator(value:Address){drop(unsafe{Box::from_raw(value.cast::<Iter>())});}
    unsafe extern "C" fn fresh_vector()->Address {Box::into_raw(Box::new(Vec::<Position>::new())).cast()}
    unsafe extern "C" fn push_vector(vector:Address,value:Address) {unsafe{&mut *vector.cast::<Vec<Position>>()}.push(*unsafe{Box::from_raw(value.cast::<Position>())});}
    unsafe extern "C" fn vector_count(value:Address)->u64 {unsafe{&*value.cast::<Vec<Position>>()}.len() as u64}
    unsafe extern "C" fn vector_at(value:Address,at:u64)->Address {pointer(&unsafe{&*value.cast::<Vec<Position>>()}[at as usize])}
    #[allow(dead_code)] // The B position writer selects the storage operation.
    #[repr(u32)]
    enum PositionTransfer { Allocate, MoveBox, ShareVector, SharePresence }

    unsafe extern "C" fn transfer_position(kind: PositionTransfer, source: Address, output: Address) -> Address {
        match kind {
            PositionTransfer::Allocate => {
                return Box::into_raw(Box::new(std::mem::MaybeUninit::<Position>::uninit())).cast();
            }
            PositionTransfer::MoveBox => unsafe {
                output.cast::<Position>().write(*Box::from_raw(source.cast::<Position>()));
            },
            PositionTransfer::ShareVector => unsafe {
                let values = *Box::from_raw(source.cast::<Vec<Position>>());
                output.cast::<SharedPositions>().write(values.into());
            },
            PositionTransfer::SharePresence => unsafe {
                let value = (&*source.cast::<Presence>()).clone();
                output.cast::<PresenceNode>().write(PresenceNode::new(value));
            },
        }
        std::ptr::null_mut()
    }
    unsafe extern "C" fn clone_position(value:Address)->Address {Box::into_raw(Box::new(unsafe{&*value.cast::<Position>()}.clone())).cast()}
    unsafe extern "C" fn fresh_set()->Address {Box::into_raw(Box::new(BTreeSet::<Position>::new())).cast()}
    unsafe extern "C" fn insert_set(set:Address,value:Address) {unsafe{&mut *set.cast::<BTreeSet<Position>>()}.insert(unsafe{&*value.cast::<Position>()}.clone());}
    #[repr(C)]
    #[derive(Clone,Copy)]
    struct Host {
        positions: PositionView,
        equal:unsafe extern "C" fn(Address,Address)->u32,
        presence_equal:unsafe extern "C" fn(Address,Address)->u32,
        presence_uses_index:unsafe extern "C" fn(Address,PositionIndex)->u32,
        contains:unsafe extern "C" fn(Address,Address)->u32,
        contains_parameter:unsafe extern "C" fn(Address,u64,u64)->u32,
        contains_element:unsafe extern "C" fn(Address,u64,PositionIndex,u32)->u32,
        contains_input:unsafe extern "C" fn(Address,u64,u64,PositionIndex,u32)->u32,
        field_coverage: unsafe extern "C" fn(LoopFieldState, Node) -> u32,
        iterate:unsafe extern "C" fn(Address,Address)->Address,
        next:unsafe extern "C" fn(Address)->Item,
        drop_iterator:unsafe extern "C" fn(Address),
        fresh_vector:unsafe extern "C" fn()->Address,
        push_vector:unsafe extern "C" fn(Address,Address),
        vector_count:unsafe extern "C" fn(Address)->u64,
        vector_at:unsafe extern "C" fn(Address,u64)->Address,
        transfer:unsafe extern "C" fn(PositionTransfer,Address,Address)->Address,
        clone_position:unsafe extern "C" fn(Address)->Address,
        fresh_set:unsafe extern "C" fn()->Address,
        insert_set:unsafe extern "C" fn(Address,Address),
    }
    const HOST:Host=Host{positions:POSITION_VIEW,equal,presence_equal,presence_uses_index,contains,contains_parameter,contains_element,contains_input,field_coverage,iterate,next,drop_iterator,fresh_vector,push_vector,vector_count,vector_at,transfer:transfer_position,clone_position,fresh_set,insert_set};
    #[repr(C)]
    struct DatasetPositionCleanup {
        position: unsafe extern "C" fn(Address),
        vector: unsafe extern "C" fn(Address),
    }

    unsafe extern "C" fn drop_position(value: Address) { drop(unsafe { Box::from_raw(value.cast::<Position>()) }); }
    unsafe extern "C" fn drop_position_vector(value: Address) { drop(unsafe { Box::from_raw(value.cast::<Vec<Position>>()) }); }

    #[repr(C)]
    struct OutputWritePresence {
        truth: unsafe extern "C" fn(u32) -> Address,
        copy: unsafe extern "C" fn(Address) -> Address,
        compare: unsafe extern "C" fn(Address, PositionIndex, PositionIndex) -> Address,
        selection: unsafe extern "C" fn(PositionIndex, u32) -> Address,
        combine: unsafe extern "C" fn(Address, Address, u32) -> Address,
        negate: unsafe extern "C" fn(Address) -> Address,
        release: unsafe extern "C" fn(Address),
    }

    #[repr(C)]
    struct OutputInitializationParts {
        fact: Address,
        origin: Address,
        count: usize,
    }

    #[repr(C)]
    struct OutputInitializationPart {
        owner: Address,
        position: Address,
    }

    #[repr(C)]
    struct OutputInitializationHost {
        context: Address,
        positions: Host,
        presence: OutputWritePresence,
        select_position: unsafe extern "C" fn(Address, Address, Address) -> Address,
        join_positions: unsafe extern "C" fn(Address, Address) -> Address,
        release_position: unsafe extern "C" fn(Address),
        parts: unsafe extern "C" fn(Address) -> OutputInitializationParts,
        part: unsafe extern "C" fn(Address, Address, Address, usize) -> OutputInitializationPart,
        publish_part: unsafe extern "C" fn(Address, Address) -> Address,
        release_part: unsafe extern "C" fn(Address),
        publish_position: unsafe extern "C" fn(Address, Address),
    }

    type OutputPart = (address::Initialization, Option<Position>);

    struct OutputInitialization<'work, 'program> {
        builder: &'work mut Builder<'program>,
        span: Span,
        error: Option<crate::ast::Diagnostic>,
    }

    impl OutputInitialization<'_, '_> {
        const PRESENCE: OutputWritePresence = OutputWritePresence {
            truth: Self::truth, copy: Self::copy, compare: Self::compare,
            selection: Self::selection, combine: Self::combine, negate: Self::negate,
            release: Self::release_presence,
        };

        fn owned<T>(value: T) -> Address { Box::into_raw(Box::new(value)).cast() }

        unsafe fn take<T>(value: Address) -> T { *unsafe { Box::from_raw(value.cast::<T>()) } }

        unsafe extern "C" fn truth(value: u32) -> Address {
            Self::owned(if value == 0 { Presence::None } else { Presence::All })
        }

        unsafe extern "C" fn copy(value: Address) -> Address {
            Self::owned(unsafe { &*value.cast::<Presence>() }.clone())
        }

        fn index_value(builder: &mut Builder<'_>, index: ApplicationIndex) -> Value {
            match index {
                ApplicationIndex::Constant(value) => builder.constant(Scalar::U32, Bits::from(value)),
                ApplicationIndex::Value(id, reg) => Value {
                    ty: Ty::scalar(Scalar::U32),
                    regs: vec![reg],
                    proof: bounds::Proof::default().with_identity(id),
                    uniform: false,
                    literal: false,
                    constant: None,
                },
            }
        }

        unsafe extern "C" fn compare(context: Address, a: PositionIndex, b: PositionIndex) -> Address {
            let output = unsafe { &mut *context.cast::<Self>() };
            let a = Self::index_value(output.builder, unsafe { required_index(a) });
            let b = Self::index_value(output.builder, unsafe { required_index(b) });
            match output.builder.binary("==", a, b, output.span, None) {
                Ok(value) => Self::owned(Presence::input(&value)),
                Err(error) => {
                    output.error = Some(error);
                    std::ptr::null_mut()
                }
            }
        }

        unsafe extern "C" fn selection(index: PositionIndex, element: u32) -> Address {
            Self::owned(Presence::indices(Comparison::Equal, unsafe { required_index(index) }, ApplicationIndex::Constant(element)))
        }

        unsafe extern "C" fn combine(left: Address, right: Address, either: u32) -> Address {
            let output = unsafe { &mut *left.cast::<Presence>() };
            let first = std::mem::replace(output, Presence::None);
            let second = unsafe { Self::take::<Presence>(right) };
            *output = if either == 0 { first.and(second) } else { first.or(second) };
            left
        }

        unsafe extern "C" fn negate(value: Address) -> Address {
            let output = unsafe { &mut *value.cast::<Presence>() };
            *output = std::mem::replace(output, Presence::None).not();
            value
        }

        unsafe extern "C" fn release_presence(value: Address) {
            drop(unsafe { Box::from_raw(value.cast::<Presence>()) });
        }

        unsafe extern "C" fn select_position(when: Address, a: Address, b: Address) -> Address {
            let when = unsafe { &*when.cast::<Presence>() }.clone();
            Self::owned(Position::selected(when, unsafe { Self::take(a) }, unsafe { Self::take(b) }))
        }

        unsafe extern "C" fn join_positions(a: Address, b: Address) -> Address {
            Self::owned(Position::both(unsafe { Self::take(a) }, unsafe { Self::take(b) }))
        }

        unsafe extern "C" fn parts(payload: Address) -> OutputInitializationParts {
            let effect = unsafe { &*payload.cast::<Arc<address::InitializationEffect>>() };
            if let address::InitializationEffect::Position(fact) = effect.as_ref()
                && let address::InitializationSource::Position(origin) = &fact.source
            {
                return OutputInitializationParts {
                    fact: pointer(fact), origin: pointer(origin), count: origin.layout.parts.len(),
                };
            }
            OutputInitializationParts { fact: std::ptr::null_mut(), origin: std::ptr::null_mut(), count: 0 }
        }

        unsafe extern "C" fn part(context: Address, fact: Address, origin: Address, index: usize) -> OutputInitializationPart {
            let output = unsafe { &*context.cast::<Self>() };
            let fact = unsafe { &*fact.cast::<address::Initialization>() };
            let origin = unsafe { &*origin.cast::<address::Origin>() };
            let owner = Box::new(fact.position_part(origin, index, &output.builder.path));
            let position = owner.1.as_ref().map_or(std::ptr::null_mut(), pointer);
            OutputInitializationPart { owner: Box::into_raw(owner).cast(), position }
        }

        unsafe extern "C" fn publish_part(owner: Address, retained: Address) -> Address {
            let (mut fact, _) = unsafe { Self::take::<OutputPart>(owner) };
            if !retained.is_null() {
                let retained = unsafe { Self::take::<Presence>(retained) }.condition();
                fact.when = fact.when.logical(retained, false);
            }
            if fact.when.active() {
                Self::owned(Position::Initialization(Arc::new(address::InitializationEffect::Position(fact))))
            } else {
                std::ptr::null_mut()
            }
        }

        unsafe extern "C" fn release_part(owner: Address) {
            drop(unsafe { Box::from_raw(owner.cast::<OutputPart>()) });
        }

        unsafe extern "C" fn publish_position(context: Address, value: Address) {
            let output = unsafe { &mut *context.cast::<Self>() };
            output.builder.initialized.insert(unsafe { Self::take(value) });
        }
    }

    pub(in crate::check) fn forget_output_positions(builder: &mut Builder<'_>, writes: &[Position], span: Span) -> Result<()> {
        let previous = std::mem::take(&mut builder.initialized);
        let mut output = OutputInitialization { builder, span, error: None };
        let host = OutputInitializationHost {
            context: std::ptr::from_mut(&mut output).cast(), positions: HOST,
            presence: OutputInitialization::PRESENCE,
            select_position: OutputInitialization::select_position, join_positions: OutputInitialization::join_positions,
            release_position: drop_position, parts: OutputInitialization::parts, part: OutputInitialization::part,
            publish_part: OutputInitialization::publish_part, release_part: OutputInitialization::release_part,
            publish_position: OutputInitialization::publish_position,
        };
        let writes = SharedPositionSpan { positions: writes.as_ptr().cast_mut().cast(), count: writes.len() };
        unsafe { source_forget_output_initialization(pointer(&previous), writes, host) };
        output.error.map_or(Ok(()), Err)
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_position::forget_output_initialization"]
        fn source_forget_output_initialization(previous: Address, writes: SharedPositionSpan, host: OutputInitializationHost);
        #[link_name = "bootstrap.ownership_position::compare_position_index"]
        fn source_compare_index(a: PositionIndex, b: PositionIndex) -> i32;
        #[link_name="bootstrap.ownership_position::select"] fn source_select(when:Address,a:Address,b:Address,equal:EqualPosition)->u32;
        #[link_name="bootstrap.ownership_position::both"] fn source_both(a:Address,b:Address,equal:EqualPosition)->u32;
        #[link_name="bootstrap.ownership_position::index"] fn source_index(values:Address,index:PositionIndex,width:u64,host:Host)->Address;
        #[link_name="bootstrap.ownership_position::word"] fn source_word(value:Address,index:PositionIndex,word:u32,host:Host)->Address;
        #[link_name = "bootstrap.ownership_position::dataset_position"]
        fn source_dataset_position(value: Address, selected: PositionIndex, host: Host, cleanup: DatasetPositionCleanup) -> Address;
        #[link_name="bootstrap.ownership_position::ready"] fn source_ready(value:Address,known:Address,host:Host)->u32;
        #[link_name="bootstrap.ownership_position::word_ready"] fn source_word_ready(value:Address,at:PositionIndex,word:u32,known:Address,host:Host)->u32;
        #[link_name="bootstrap.ownership_position::prefix_ready"] fn source_prefix(value:Address,length:u32,word:u32,known:Address,host:Host)->u32;
        #[link_name="bootstrap.ownership_position::uses_scope"] fn source_scope(value:Address,owner:u64,host:Host)->u32;
        #[link_name = "bootstrap.ownership_position::merge_initialization"]
        fn source_merge_initialization(
            exits: Address, count: usize, condition_count: usize, host: Host,
            initialization: InitializationHost,
        ) -> Address;
    }
    pub(super) fn compare_index(a: &ApplicationIndex, b: &ApplicationIndex) -> std::cmp::Ordering {
        unsafe { source_compare_index(position_index(Some(a)), position_index(Some(b))) }.cmp(&0)
    }

    pub(super) fn selected(when:owned_presence::Presence,a:Position,b:Position)->Position {
        match unsafe{source_select(pointer(&when),pointer(&a),pointer(&b),equal)} {0=>a,1=>b,_=>Position::Conditional(PresenceNode::new(when),PositionChild::new(a),PositionChild::new(b))}
    }
    pub(super) fn both(a:Position,b:Position)->Position {match unsafe{source_both(pointer(&a),pointer(&b),equal)} {0=>a,1=>b,_=>Position::Both(PositionChild::new(a),PositionChild::new(b))}}
    pub(super) fn indexed(values:Vec<Position>,at:ApplicationIndex,width:usize)->Vec<Position> {*unsafe{Box::from_raw(source_index(pointer(&values),position_index(Some(&at)),width as u64,HOST).cast::<Vec<Position>>())}}
    pub(super) fn word(value:&Position,at:Option<ApplicationIndex>,word:u32)->Position {*unsafe{Box::from_raw(source_word(pointer(value),position_index(at.as_ref()),word,HOST).cast::<Position>())}}
    pub(super) fn dataset_position(value: &Position, operand: bounds::Operand) -> Option<Position> {
        let selected = match operand {
            bounds::Operand::Constant(Scalar::U32, value) => Some(ApplicationIndex::Constant(value as u32)),
            bounds::Operand::Value(id @ ValueIdentity::Register(reg)) => Some(ApplicationIndex::Value(id, reg)),
            _ => None,
        };
        let cleanup = DatasetPositionCleanup { position: drop_position, vector: drop_position_vector };
        let result = unsafe { source_dataset_position(pointer(value), position_index(selected.as_ref()), HOST, cleanup) };
        (!result.is_null()).then(|| *unsafe { Box::from_raw(result.cast::<Position>()) })
    }
    #[repr(C)]
    struct DatasetMappedLeaf { shape: Node, position: Address, action: u32 }

    #[repr(C)]
    struct DatasetOutputMapping {
        context: Address,
        scope: u64,
        field: unsafe extern "C" fn(Address, Node) -> DatasetMappedLeaf,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_position::dataset_output_position"]
        fn source_dataset_output_position(value: Address, output: DatasetOutputMapping, host: Host,
            cleanup: DatasetPositionCleanup) -> Address;
    }

    pub(in crate::check) fn project_dataset_output(
        value: Position, scope: usize, output: &address::DatasetOutput,
    ) -> Position {
        unsafe extern "C" fn make_field(context: Address, node: Node) -> DatasetMappedLeaf {
            let output = unsafe { &*context.cast::<address::DatasetOutput>() };
            let index = unsafe { actual_index(node.index) }.map(|index| match index {
                ApplicationIndex::Constant(value) => bounds::Operand::Constant(Scalar::U32, Bits::from(value)),
                ApplicationIndex::Value(identity, _) => bounds::Operand::Value(identity),
            });
            let position = Box::into_raw(Box::new(output.field(index, node.word as u32))).cast();
            DatasetMappedLeaf { shape: node, position, action: 3 }
        }

        let mapping = DatasetOutputMapping { context: pointer(output), scope: scope as u64, field: make_field };
        let cleanup = DatasetPositionCleanup { position: drop_position, vector: drop_position_vector };
        let result = unsafe { source_dataset_output_position(pointer(&value), mapping, HOST, cleanup) };
        if result.is_null() { value } else { *unsafe { Box::from_raw(result.cast::<Position>()) } }
    }

    #[repr(C)]
    struct InitializationReadSpan {
        positions: Address,
        count: usize,
        stride: usize,
    }

    impl InitializationReadSpan {
        fn from_positions(positions: &[Position]) -> Self {
            Self {
                positions: positions.as_ptr().cast_mut().cast(),
                count: positions.len(),
                stride: size_of::<Position>(),
            }
        }
    }

    #[repr(u32)]
    enum InitializationReadMode { Complete, Borrow }

    #[repr(C)]
    struct InitializationReadHost {
        input: unsafe extern "C" fn(Address) -> u32,
        emit: unsafe extern "C" fn(Address, Address),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_position::initialization_read"]
        fn source_initialization_read(
            positions: InitializationReadSpan, known: Address, output: Address, mode: InitializationReadMode,
            host: Host, read: InitializationReadHost,
        ) -> u32;
    }

    unsafe extern "C" fn input_initialization_read(value: Address) -> u32 {
        let Position::Borrowed(borrow, ..) = (unsafe { &*value.cast::<Position>() }) else { unreachable!() };
        u32::from(!borrow.empty() && borrow.sources.iter().all(|source| match source {
            view::Source::Parameter(ValueIdentity::Register(_) | ValueIdentity::ParameterContent(..), _) => true,
            view::Source::Position(origin) => origin.symbolic_input() && !origin.has_local(),
            _ => false,
        }) && borrow.inputs.is_empty() && borrow.calls.is_empty())
    }

    unsafe extern "C" fn emit_initialization_read(output: Address, value: Address) {
        let output = unsafe { &mut *output.cast::<view::Borrow>() };
        match unsafe { &*value.cast::<Position>() } {
            Position::ApplicationInput(input, ..) => output.inputs.insert(*input),
            Position::Borrowed(borrow, layout, word) => {
                let (scalar, _) = layout.parts.iter().find(|(_, at)| at == word).unwrap();
                let origin = address::Origin {
                    root: address::Root::Derived(borrow.as_ref().clone()),
                    layout: address::Layout { size: scalar.size(), align: scalar.size(), parts: Arc::from([(*scalar, 0)]) },
                    base: layout.clone(),
                    words: Arc::from([*word]),
                    positions: Default::default(),
                    writable: false,
                    initialized: Arc::from([false]),
                };
                output.union(&origin.normalize());
            }
            _ => unreachable!(),
        }
    }

    // The original read snapshot remains borrowed throughout the B traversal.
    const READ_HOST: InitializationReadHost = InitializationReadHost {
        input: input_initialization_read,
        emit: emit_initialization_read,
    };

    pub(in crate::check) fn initialization_read_complete(read: &address::InitializationRead) -> bool {
        unsafe {
            source_initialization_read(InitializationReadSpan::from_positions(&read.positions), pointer(&read.initialized),
                std::ptr::null_mut(), InitializationReadMode::Complete, HOST, READ_HOST) != 0
        }
    }

    pub(in crate::check) fn initialization_read_borrow(read: &address::InitializationRead) -> Option<view::Borrow> {
        let mut result = view::Borrow::default();
        let missing = unsafe {
            source_initialization_read(InitializationReadSpan::from_positions(&read.positions), pointer(&read.initialized),
                std::ptr::from_mut(&mut result).cast(), InitializationReadMode::Borrow, HOST, READ_HOST) != 0
        };
        missing.then_some(result)
    }

    pub(super) fn initialized(value:&Position,known:&BTreeSet<Position>)->bool {unsafe{source_ready(pointer(value),pointer(known),HOST)!=0}}
    pub(super) fn word_initialized(value:&Position,at:Option<ApplicationIndex>,word:u32,known:&BTreeSet<Position>)->bool {
        unsafe{source_word_ready(pointer(value),position_index(at.as_ref()),word,pointer(known),HOST)!=0}
    }
    pub(super) fn prefix(value:&Position,length:u32,word:u32,known:&BTreeSet<Position>)->bool {unsafe{source_prefix(pointer(value),length,word,pointer(known),HOST)!=0}}
    pub(super) fn scope(value:&Position,owner:usize)->bool {unsafe{source_scope(pointer(value),owner as u64,HOST)!=0}}
    #[repr(C)]
    struct InitializationHost {
        positions: unsafe extern "C" fn(Address, usize) -> Address,
        retain_conditional: unsafe extern "C" fn(Address, usize, Address),
        append_conditional: unsafe extern "C" fn(Address, usize, Address),
        drop_positions: unsafe extern "C" fn(Address),
    }

    struct InitializationExits<'a, T> {
        states: *mut T,
        conditions: &'a [owned_presence::Presence],
        positions: fn(&mut T) -> &mut BTreeSet<Position>,
    }

    impl<T> InitializationExits<'_, T> {
        unsafe fn positions(&self, index: usize) -> &mut BTreeSet<Position> {
            // B borrows distinct exits during each intersection and ends those
            // borrows before retaining or moving any exit's positions.
            (self.positions)(unsafe { &mut *self.states.add(index) })
        }
    }

    pub(in crate::check) fn merge_initialization<T>(
        states: &mut [T],
        conditions: &[owned_presence::Presence],
        positions: fn(&mut T) -> &mut BTreeSet<Position>,
    ) -> BTreeSet<Position> {
        unsafe extern "C" fn get<T>(exits: Address, index: usize) -> Address {
            let exits = unsafe { &*exits.cast::<InitializationExits<'_, T>>() };
            pointer(unsafe { exits.positions(index) })
        }
        unsafe extern "C" fn retain<T>(exits: Address, index: usize, common: Address) {
            let exits = unsafe { &*exits.cast::<InitializationExits<'_, T>>() };
            let common = unsafe { &*common.cast::<BTreeSet<Position>>() };
            unsafe { exits.positions(index) }.retain(|position| !common.contains(position));
        }
        unsafe extern "C" fn append<T>(exits: Address, index: usize, common: Address) {
            let exits = unsafe { &*exits.cast::<InitializationExits<'_, T>>() };
            let common = unsafe { &mut *common.cast::<BTreeSet<Position>>() };
            let positions = std::mem::take(unsafe { exits.positions(index) });
            let when = &exits.conditions[index];
            common.extend(positions.into_iter().map(|position| {
                Position::selected(when.clone(), position, Position::Initialized)
            }));
        }
        unsafe extern "C" fn release(positions: Address) {
            drop(unsafe { Box::from_raw(positions.cast::<BTreeSet<Position>>()) });
        }

        let exits = InitializationExits { states: states.as_mut_ptr(), conditions, positions };
        let host = InitializationHost {
            positions: get::<T>, retain_conditional: retain::<T>, append_conditional: append::<T>,
            drop_positions: release,
        };
        let result = unsafe {
            source_merge_initialization(
                pointer(&exits), states.len(), conditions.len().min(states.len()), HOST, host,
            )
        };
        *unsafe { Box::from_raw(result.cast::<BTreeSet<Position>>()) }
    }

    #[repr(C)]
    struct LoopFieldRow { position: Address, words: *const u32, count: usize }

    #[repr(C)]
    struct LoopFieldState { known: Address, path: Address, effects: Address }

    #[repr(C)]
    struct LoopFieldHost {
        row: unsafe extern "C" fn(Address, usize) -> LoopFieldRow,
        edge: unsafe extern "C" fn(Address, usize) -> LoopFieldState,
        publish: unsafe extern "C" fn(Address, Address),
    }

    struct LoopFieldExit<'a, R, T> {
        rows: &'a [R],
        fields: fn(&R) -> (&Position, &[u32]),
        states: &'a [T],
        edge: fn(&T) -> (&BTreeSet<Position>, &bounds::Clause, Option<&view_contracts::InitializedEffects>),
    }

    unsafe extern "C" fn loop_field_row<R, T>(context: Address, at: usize) -> LoopFieldRow {
        let context = unsafe { &*context.cast::<LoopFieldExit<'_, R, T>>() };
        let (position, words) = (context.fields)(&context.rows[at]);
        LoopFieldRow { position: pointer(position), words: words.as_ptr(), count: words.len() }
    }

    unsafe extern "C" fn loop_field_state<R, T>(context: Address, at: usize) -> LoopFieldState {
        let context = unsafe { &*context.cast::<LoopFieldExit<'_, R, T>>() };
        let (known, path, effects) = (context.edge)(&context.states[at]);
        LoopFieldState {
            known: pointer(known),
            path: pointer(path),
            effects: effects.map_or(std::ptr::null_mut(), pointer),
        }
    }

    unsafe extern "C" fn publish_loop_field(output: Address, value: Address) {
        let position = *unsafe { Box::from_raw(value.cast::<Position>()) };
        unsafe { &mut *output.cast::<BTreeSet<Position>>() }.insert(position);
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_position::loop_field_initialization"]
        fn source_loop_fields(
            context: Address, output: Address, rows: usize, states: usize,
            selected: PositionIndex, host: Host, exit: LoopFieldHost,
        );
    }

    #[repr(C)]
    struct ArrayRange { begin: u32, limit: u32, nonempty: u32 }

    #[repr(C)]
    struct ArrayState { known: Address, ready: u32 }

    #[repr(C)]
    struct ArrayExitHost {
        next: unsafe extern "C" fn(Address) -> Item,
        state: unsafe extern "C" fn(Address, usize, Address) -> ArrayState,
    }

    type LivePosition<'a, T> = dyn Fn(&T, &Position) -> bool + 'a;

    struct ArrayExit<'a, T> {
        states: &'a [T],
        positions: fn(&T) -> &BTreeSet<Position>,
        live: Option<&'a LivePosition<'a, T>>,
        candidates: btree_set::IntoIter<&'a Position>,
    }

    unsafe extern "C" fn next_array_position<T>(context: Address) -> Item {
        let exit = unsafe { &mut *context.cast::<ArrayExit<'_, T>>() };
        match exit.candidates.next() {
            Some(value) => Item { node: pointer(value), present: 1 },
            None => Item { node: std::ptr::null_mut(), present: 0 },
        }
    }

    unsafe extern "C" fn array_state<T>(context: Address, at: usize, item: Address) -> ArrayState {
        let exit = unsafe { &*context.cast::<ArrayExit<'_, T>>() };
        let state = &exit.states[at];
        match exit.live {
            Some(ready) => ArrayState {
                known: std::ptr::null_mut(),
                ready: u32::from(ready(state, unsafe { &*item.cast::<Position>() })),
            },
            None => ArrayState { known: pointer((exit.positions)(state)), ready: 0 },
        }
    }


    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_position::array_initialization"]
        fn source_array_initialization(
            context: Address, output: Address, count: usize, range: ArrayRange,
            index: PositionIndex, host: Host, exits: ArrayExitHost,
        );
    }

    impl Position {
        pub(in crate::check) fn initialize_loop_fields<R, T>(
            rows: &[R],
            fields: fn(&R) -> (&Self, &[u32]),
            states: &[T],
            edge: fn(&T) -> (&BTreeSet<Self>, &bounds::Clause, Option<&view_contracts::InitializedEffects>),
            output: &mut BTreeSet<Self>,
            at: ApplicationIndex,
        ) {
            let context = LoopFieldExit { rows, fields, states, edge };
            let exit = LoopFieldHost {
                row: loop_field_row::<R, T>,
                edge: loop_field_state::<R, T>,
                publish: publish_loop_field,
            };
            unsafe {
                source_loop_fields(
                    pointer(&context), std::ptr::from_mut(output).cast(),
                    rows.len(), states.len(), position_index(Some(&at)), HOST, exit,
                );
            }
        }

        pub(in crate::check) fn initialize_array_exits<T>(
            states: &[T],
            positions: fn(&T) -> &BTreeSet<Self>,
            live: Option<&dyn Fn(&T, &Self) -> bool>,
            output: &mut BTreeSet<Self>,
            at: ApplicationIndex,
            range: Option<(u32, u32)>,
            nonempty: bool,
        ) {
            // Keep the original union's order and duplicate elimination while
            // lending the keys. Only facts published to the exit own a value.
            let candidates: BTreeSet<_> = states.iter().flat_map(positions).collect();
            let mut context = ArrayExit { states, positions, live, candidates: candidates.into_iter() };
            let (begin, limit) = range.unwrap_or((0, 0));
            let range = ArrayRange { begin, limit, nonempty: u32::from(nonempty) };
            unsafe {
                source_array_initialization(
                    std::ptr::from_mut(&mut context).cast(), std::ptr::from_mut(output).cast(),
                    states.len(), range, position_index(Some(&at)), HOST,
                    ArrayExitHost { next: next_array_position::<T>, state: array_state::<T> },
                );
            }
        }
    }


    #[repr(C)]
    struct InitializationEffectsHost {
        enter: unsafe extern "C" fn(Address, Node, u64),
        leave: unsafe extern "C" fn(Address),
        effect: unsafe extern "C" fn(Address, Address, PositionIndex) -> u32,
    }

    struct InitializationEffects<F> {
        root: bounds::Condition,
        branches: Vec<bounds::Condition>,
        effect: F,
    }

    unsafe extern "C" fn enter_effect<F>(context: Address, shape: Node, at: u64) {
        let state = unsafe { &mut *context.cast::<InitializationEffects<F>>() };
        let condition = if shape.kind == 11 {
            let when = unsafe { &*shape.condition.cast::<owned_presence::Presence>() }.condition();
            if at == 0 { when } else { when.negate() }
        } else {
            bounds::Condition::selected(unsafe { required_index(shape.index) }, at as usize)
        };
        let outer = state.branches.last().unwrap_or(&state.root);
        state.branches.push(outer.clone().logical(condition, false));
    }

    unsafe extern "C" fn leave_effect<F>(context: Address) {
        let state = unsafe { &mut *context.cast::<InitializationEffects<F>>() };
        state.branches.pop();
    }

    unsafe extern "C" fn initialization_effect<F>(context: Address, value: Address, index: PositionIndex) -> u32
    where F: FnMut(&Position, &bounds::Condition, PositionIndex) -> bool {
        let state = unsafe { &mut *context.cast::<InitializationEffects<F>>() };
        let position = unsafe { &*value.cast::<Position>() };
        let when = state.branches.last().unwrap_or(&state.root);
        u32::from((state.effect)(position, when, index))
    }


    #[repr(C)]
    #[derive(Clone, Copy, Default)]
    struct InitializationFilter {
        kind: u32,
        indexed: u32,
        owner: u64,
        member: u64,
        word: u64,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_position::visit_initialization_effects"]
        fn source_initialization_effects(
            initialized: Address, context: Address, filter: InitializationFilter,
            host: Host, sink: InitializationEffectsHost,
        ) -> u32;
        #[link_name = "bootstrap.ownership_position::visit_initialization_position"]
        fn source_initialization_position(
            position: Address, context: Address, filter: InitializationFilter,
            host: Host, sink: InitializationEffectsHost,
        ) -> u32;
    }

    unsafe extern "C" fn field_coverage(edge: LoopFieldState, field: Node) -> u32 {
        let path = unsafe { &*edge.path.cast::<bounds::Clause>() };
        let mut remaining = path.clone();
        let known = unsafe { &*edge.known.cast::<BTreeSet<Position>>() };
        let wanted = unsafe { actual_index(field.index) };
        let filter = InitializationFilter {
            kind: field.kind, indexed: field.index.kind, owner: field.owner, member: field.member, word: field.word,
        };
        let mut cover = |_: &Position, when: &bounds::Condition, index: PositionIndex| {
            let actual = unsafe { actual_index(index) };
            remaining = match (wanted, actual) {
                (Some(wanted), Some(actual)) if wanted != actual => {
                    let equality = Presence::indices(Comparison::Equal, wanted, actual).condition();
                    when.clone().logical(equality, false).assume(&remaining, false)
                }
                _ => when.assume(&remaining, false),
            };
            !remaining.possible()
        };
        let complete = visit_initializations(
            InitializationInput::Set(known), bounds::Condition::constant(true), filter, &mut cover,
        ) || unsafe { edge.effects.cast::<view_contracts::InitializedEffects>().as_ref() }.is_some_and(|effects| {
            effects.visit_guarded_positions(path, |position, when| {
                visit_initializations(InitializationInput::Position(position), when.clone(), filter, &mut cover)
            })
        });
        u32::from(complete || !remaining.possible())
    }

    enum InitializationInput<'a> {
        Set(&'a BTreeSet<Position>),
        Position(&'a Position),
    }

    fn visit_initializations<F>(
        input: InitializationInput<'_>, root: bounds::Condition, filter: InitializationFilter, effect: F,
    ) -> bool
    where F: FnMut(&Position, &bounds::Condition, PositionIndex) -> bool {
        let mut context = InitializationEffects { root, branches: Vec::new(), effect };
        let sink = InitializationEffectsHost {
            enter: enter_effect::<F>, leave: leave_effect::<F>, effect: initialization_effect::<F>,
        };
        let context = std::ptr::from_mut(&mut context).cast();
        unsafe {
            (match input {
                InitializationInput::Set(set) => source_initialization_effects(pointer(set), context, filter, HOST, sink),
                InitializationInput::Position(position) => source_initialization_position(pointer(position), context, filter, HOST, sink),
            }) != 0
        }
    }

    impl Position {
        pub(in crate::check) fn visit_initialization_effects<F>(
            initialized: &BTreeSet<Self>, path: &bounds::Clause, mut effect: F,
        ) -> bool
        where F: FnMut(&Self, &bounds::Condition) -> bool {
            visit_initializations(
                InitializationInput::Set(initialized), bounds::Condition::execution(path),
                InitializationFilter::default(), |position, when, _| effect(position, when),
            )
        }
    }


    struct Resolution<'a,'w> {
        builder: &'a Builder<'w>,
        initial: Option<&'a Presence>,
        initial_condition: Option<&'a bounds::Condition>,
        assumptions: Vec<(Presence,bounds::Condition)>,
        choices: Vec<Option<Presence>>,
        results: Vec<Position>,
    }

    impl Resolution<'_,'_> {
        fn truth(&self, when: &Presence) -> u32 {
            let assuming = self.assumptions.last().map(|(_, condition)| condition).or(self.initial_condition);
            match self.builder.condition_truth(&when.condition(),assuming) {
                Some(false) => 0,
                Some(true) => 1,
                None => 2,
            }
        }

        fn assume(&mut self, when: Presence) {
            let prior = self.assumptions.last().map(|(presence, _)| presence).or(self.initial);
            let presence = prior.cloned().unwrap_or(Presence::All).and(when);
            let condition = presence.condition();
            self.assumptions.push((presence,condition));
        }
    }

    #[repr(C)]
    struct ResolutionBase { choices: u64, results: u64 }
    #[repr(C)]
    struct ResolutionPair { left: Address, right: Address }

    unsafe fn resolution<'a,'w>(context: Address) -> &'a mut Resolution<'a,'w> {
        unsafe { &mut *context.cast() }
    }

    unsafe extern "C" fn resolution_truth(context: Address, when: Address) -> u32 {
        let state = unsafe { &*context.cast::<Resolution<'_,'_>>() };
        state.truth(unsafe { &*when.cast::<Presence>() })
    }

    unsafe extern "C" fn resolution_assume(context: Address, when: Address, negate: u32) {
        let when = unsafe { &*when.cast::<Presence>() }.clone();
        unsafe { resolution(context) }.assume(if negate == 0 { when } else { when.not() });
    }

    unsafe extern "C" fn resolution_leave(context: Address) {
        unsafe { resolution(context) }.assumptions.pop();
    }

    unsafe extern "C" fn resolution_mark(context: Address) -> ResolutionBase {
        let state = unsafe { &*context.cast::<Resolution<'_,'_>>() };
        ResolutionBase { choices: state.choices.len() as u64, results: state.results.len() as u64 }
    }

    unsafe extern "C" fn resolution_query_choice(context: Address, index: PositionIndex, at: u64) -> u32 {
        let state = unsafe { resolution(context) };
        let when = Presence::indices(
            Comparison::Equal, unsafe { required_index(index) }, ApplicationIndex::Constant(at as u32),
        );
        let truth = state.truth(&when);
        if truth != 1 {
            state.choices.push((truth == 2).then_some(when));
        }
        truth
    }

    unsafe extern "C" fn resolution_assume_choice(context: Address, at: u64) -> u32 {
        let state = unsafe { resolution(context) };
        match state.choices[at as usize].take() {
            Some(when) => { state.assume(when); 1 }
            None => 0,
        }
    }

    unsafe extern "C" fn resolution_release_choices(context: Address, base: u64) {
        unsafe { resolution(context) }.choices.truncate(base as usize);
    }

    unsafe extern "C" fn resolution_emit(context: Address, value: Address) {
        let position = if value.is_null() {
            Position::Initialized
        } else {
            unsafe { &*value.cast::<Position>() }.clone()
        };
        unsafe { resolution(context) }.results.push(position);
    }

    unsafe extern "C" fn resolution_pair(context: Address) -> ResolutionPair {
        let state = unsafe { &*context.cast::<Resolution<'_,'_>>() };
        let count = state.results.len();
        ResolutionPair { left: pointer(&state.results[count-2]), right: pointer(&state.results[count-1]) }
    }

    unsafe extern "C" fn resolution_finish_pair(context: Address, source: Address, selected: u32) {
        let results = &mut unsafe { resolution(context) }.results;
        let right = results.pop().unwrap();
        let left = results.pop().unwrap();
        let selected = match selected {
            0 => left,
            1 => right,
            _ => match unsafe { &*source.cast::<Position>() } {
                Position::Conditional(when, ..) =>
                    Position::Conditional(when.clone(),PositionChild::new(left),PositionChild::new(right)),
                Position::Both(..) => Position::Both(PositionChild::new(left),PositionChild::new(right)),
                _ => unsafe { std::hint::unreachable_unchecked() },
            },
        };
        results.push(selected);
    }

    unsafe extern "C" fn resolution_result(context: Address, at: u64) -> Address {
        let state = unsafe { &*context.cast::<Resolution<'_,'_>>() };
        pointer(&state.results[at as usize])
    }

    unsafe extern "C" fn resolution_finish_indexed(context: Address, index: PositionIndex, base: u64, uniform: u32) {
        let results = &mut unsafe { resolution(context) }.results;
        let mut choices = results.drain(base as usize..);
        let position = if uniform != 0 {
            choices.next().unwrap()
        } else {
            Position::Indexed(choices.by_ref().collect(),unsafe { required_index(index) })
        };
        drop(choices);
        results.push(position);
    }

    #[repr(C)]
    struct ResolutionHost {
        positions: PositionView,
        equal: EqualPosition,
        truth: unsafe extern "C" fn(Address,Address) -> u32,
        assume: unsafe extern "C" fn(Address,Address,u32),
        leave: unsafe extern "C" fn(Address),
        mark: unsafe extern "C" fn(Address) -> ResolutionBase,
        query_choice: unsafe extern "C" fn(Address,PositionIndex,u64) -> u32,
        assume_choice: unsafe extern "C" fn(Address,u64) -> u32,
        release_choices: unsafe extern "C" fn(Address,u64),
        emit: unsafe extern "C" fn(Address,Address),
        pair: unsafe extern "C" fn(Address) -> ResolutionPair,
        finish_pair: unsafe extern "C" fn(Address,Address,u32),
        result: unsafe extern "C" fn(Address,u64) -> Address,
        finish_indexed: unsafe extern "C" fn(Address,PositionIndex,u64,u32),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_position::resolve_position"]
        fn source_resolve_position(value: Address, context: Address, resolver: ResolutionHost);
    }

    pub(in crate::check) fn resolve_initialization(
        builder: &Builder<'_>,
        value: &Position,
        initial: Option<&Presence>,
        initial_condition: Option<&bounds::Condition>,
    ) -> Position {
        let mut state = Resolution {
            builder, initial, initial_condition,
            assumptions: Vec::new(), choices: Vec::new(), results: Vec::new(),
        };
        let resolver = ResolutionHost {
            positions: POSITION_VIEW, equal,
            truth: resolution_truth, assume: resolution_assume, leave: resolution_leave,
            mark: resolution_mark, query_choice: resolution_query_choice, assume_choice: resolution_assume_choice,
            release_choices: resolution_release_choices, emit: resolution_emit, pair: resolution_pair,
            finish_pair: resolution_finish_pair, result: resolution_result, finish_indexed: resolution_finish_indexed,
        };
        unsafe { source_resolve_position(pointer(value),(&mut state as *mut Resolution<'_,'_>).cast(),resolver) };
        state.results.pop().unwrap()
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ownership_position::owned_position_leaves"]
        fn owned_position_leaves(position: Address, output: Address, view: PositionView,
            add: unsafe extern "C" fn(Address, Address));
    }

    pub(in crate::check) fn owned_leaves(position: &Position, output: &mut BTreeSet<Position>) {
        unsafe extern "C" fn add(output: Address, value: Address) {
            unsafe { &mut *output.cast::<BTreeSet<Position>>() }
                .insert(unsafe { &*value.cast::<Position>() }.clone());
        }
        unsafe { owned_position_leaves(pointer(position), std::ptr::from_mut(output).cast(), POSITION_VIEW, add); }
    }
}
mod place {
    //! Native fields and storage for the original Place owner.
    use super::*;
    use std::ffi::c_void;
    type Address=*mut c_void;
    const REFERENCE_ABSOLUTE:u32=16;
    const REFERENCE_VALUES:u32=32;
    fn pointer<T>(value:&T)->Address{(value as *const T).cast_mut().cast()}
    #[repr(C)]
    struct Node{
     kind:u32,flags:u32,first:u64,second:u64,words:u64,data:u64,owned:u64,sources:u64,
     word_values:Address,primary:Address,secondary:Address,source_values:Address,
     data_values:Address,owned_values:Address,layout:Address,ty:Address,low:u32,high:u32,
    }
    unsafe extern "C" fn inspect(value:Address)->Node{
     let mut n=Node{kind:0,flags:0,first:0,second:0,words:0,data:0,owned:0,sources:0,word_values:std::ptr::null_mut(),primary:std::ptr::null_mut(),secondary:std::ptr::null_mut(),source_values:std::ptr::null_mut(),data_values:std::ptr::null_mut(),owned_values:std::ptr::null_mut(),layout:std::ptr::null_mut(),ty:std::ptr::null_mut(),low:0,high:0};
     let words=match unsafe{&*value.cast::<Place>()}{
      Place::Reference{ty,address,scope,words,..}=>{
       n.primary=pointer(address);
       n.ty=pointer(ty);
       n.data=ty.components.len() as u64;
       if let Some(scope)=scope{n.flags|=2;n.first=*scope as u64;}
       match address {
        ReferenceAddress::Borrowed{borrow,layout,..}=>{n.flags|=1;n.data_values=pointer(borrow);n.layout=pointer(layout);}
        ReferenceAddress::External{identity:address::Identity::Constant(base),..}=>{
         n.flags|=REFERENCE_ABSOLUTE;
         n.second=*base;
        }
        ReferenceAddress::External{identity:address::Identity::Value(values),..}=>{
         n.flags|=REFERENCE_VALUES;
         n.sources=values.len() as u64;
         n.source_values=values.as_ptr().cast_mut().cast();
        }
        _=>{}
       }
       words
      },
      Place::ApplicationElement{identity,initialization,index,words,sources,index_range,element_layout,..}=>{n.kind=1;n.primary=pointer(identity);n.layout=pointer(element_layout);if let Some(value)=initialization{n.flags=4;n.secondary=pointer(value);}n.first=*index as u64;n.sources=sources.len() as u64;n.source_values=sources.as_ptr().cast_mut().cast();n.low=index_range.0;n.high=index_range.1;words},
      Place::AtomicParameter(_)=>{n.kind=2;return n;},
      Place::ViewElement{source,index,stride,words,..}=>{n.kind=3;n.primary=pointer(source);n.secondary=pointer(stride);n.first=*index as u64;words},
      Place::TileElement{tile,index,words,..}=>{n.kind=4;n.first=*tile as u64;n.second=*index as u64;words},
      Place::Local(_,slots,..)|Place::ReadOnlyLocal(_,slots,..)=>{n.kind=if matches!(unsafe{&*value.cast::<Place>()},Place::Local(..)){5}else{6};n.flags=8;n.words=slots.len() as u64;n.word_values=slots.as_ptr().cast_mut().cast();return n;},
      Place::Indexed{base,offset,words,locations,initialization,..}=>{n.kind=7;n.primary=pointer(base.as_ref());n.first=*offset as u64;n.data=locations.len() as u64;n.owned=initialization.len() as u64;n.data_values=pointer(locations);n.owned_values=pointer(initialization);words},
      Place::Element{binding,index,words,..}=>{n.kind=8;n.first=*binding as u64;n.second=*index as u64;words},
     };
     n.words=words.len() as u64;n.word_values=words.as_ptr().cast_mut().cast();n
    }
    unsafe extern "C" fn equal(kind:u32,a:Address,b:Address)->u32{
     u32::from(match kind{
      0=>unsafe{*a.cast::<ReferenceAddress>()==*b.cast::<ReferenceAddress>()},
      1=>unsafe{*a.cast::<ValueIdentity>()==*b.cast::<ValueIdentity>()},
      2=>unsafe{*a.cast::<(Position,ownership::ApplicationIndex)>()==*b.cast::<(Position,ownership::ApplicationIndex)>()},
      3=>unsafe{*a.cast::<[ValueIdentity;3]>()==*b.cast::<[ValueIdentity;3]>()},
      4=>unsafe{*a.cast::<ElementStride>()==*b.cast::<ElementStride>()},
      _=>unsafe{*a.cast::<Place>()==*b.cast::<Place>()},
     })
    }
    unsafe extern "C" fn source_equal(a:Address,i:u64,b:Address,j:u64)->u32{u32::from(unsafe{*a.cast::<ValueIdentity>().add(i as usize)==*b.cast::<ValueIdentity>().add(j as usize)})}
    #[repr(C)]
    struct ReferenceWord { offset: u32, size: u32 }
    unsafe extern "C" fn reference_word(ty: Address, words: Address, index: u64) -> ReferenceWord {
     let scalar = unsafe { &*ty.cast::<Ty>() }.components[index as usize].0;
     let offset = unsafe { *words.cast::<u32>().add(index as usize) };
     ReferenceWord { offset, size: scalar.size() }
    }
    unsafe extern "C" fn storage(value:Address)->Address{pointer(unsafe{&*value.cast::<Place>()}.storage())}
    #[repr(C)]
    struct ViewPositionFields {
        source: [ValueIdentity; 3],
        index: Reg,
        stride: ElementStride,
        word: u32,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct PlacePositionLayout {
        position: PositionView,
        source_bytes: usize,
        index_offset: usize,
        stride_offset: usize,
        word_offset: usize,
        stride_bytes: usize,
    }

    const POSITION_LAYOUT: PlacePositionLayout = PlacePositionLayout {
        position: POSITION_VIEW,
        source_bytes: size_of::<[ValueIdentity; 3]>(),
        index_offset: std::mem::offset_of!(ViewPositionFields, index),
        stride_offset: std::mem::offset_of!(ViewPositionFields, stride),
        word_offset: std::mem::offset_of!(ViewPositionFields, word),
        stride_bytes: size_of::<ElementStride>(),
    };

    unsafe extern "C" fn push_position(output: Address, position: Address) {
        let values = unsafe { &mut *output.cast::<Vec<Position>>() };
        values.push(unsafe { position.cast::<Position>().read() });
    }

    unsafe extern "C" fn append_component(output:Address,at:u64){unsafe{&mut *output.cast::<Vec<usize>>()}.push(at as usize);}
    unsafe extern "C" fn append_existing(output:Address,values:Address,at:u64){let value=unsafe{&*values.cast::<Vec<Position>>()}[at as usize].clone();unsafe{&mut *output.cast::<Vec<Position>>()}.push(value);}
    unsafe extern "C" fn append_application(output:Address,value:Address,word:u32){let(scope,index)=unsafe{&*value.cast::<(Position,ownership::ApplicationIndex)>()};let value=scope.application_word(Some(*index),word);unsafe{&mut *output.cast::<Vec<Position>>()}.push(value);}
    type Scoped=unsafe extern "C" fn(Address,Address,Host)->u32;
    unsafe extern "C" fn borrow_scope(identity:Address,context:Address,host:Host,apply:Scoped)->u32{
     let value=Arc::new(view::Borrow::source(view::Source::Data(unsafe{*identity.cast::<ValueIdentity>()})));unsafe{apply(pointer(&value),context,host)}
    }
    unsafe extern "C" fn append_borrowed(output:Address,borrow:Address,layout:Address,word:u32){let value=Position::Borrowed(unsafe{&*borrow.cast::<Arc<view::Borrow>>()}.clone(),unsafe{&*layout.cast::<address::Layout>()}.clone(),word);unsafe{&mut *output.cast::<Vec<Position>>()}.push(value);}
    unsafe extern "C" fn reference_positions(output:Address,borrow:Address,layout:Address,words:Address,count:u64){
     let borrow=unsafe{&*borrow.cast::<view::Borrow>()};let layout=unsafe{&*layout.cast::<address::Layout>()};let words=unsafe{std::slice::from_raw_parts(words.cast::<u32>(),count as usize)};
     unsafe{*output.cast::<Vec<Position>>()=address::borrowed_positions(borrow,layout,words)}
    }
    unsafe extern "C" fn owned_scope(place:Address,context:Address,host:Host,apply:Scoped)->u32{match owned(unsafe{&*place.cast::<Place>()}){Some(values)=>unsafe{apply(pointer(&values),context,host)},None=>0}}
    unsafe extern "C" fn position_count(values:Address)->u64{unsafe{&*values.cast::<Vec<Position>>()}.len() as u64}
    unsafe extern "C" fn position_equal(a:Address,i:u64,b:Address,j:u64)->u32{u32::from(unsafe{&*a.cast::<Vec<Position>>()}[i as usize]==unsafe{&*b.cast::<Vec<Position>>()}[j as usize])}
    #[repr(C)]
    #[derive(Clone,Copy)]
    struct Host{
     scratch:Address,
     position_layout:PlacePositionLayout,
     inspect:unsafe extern "C" fn(Address)->Node,
     equal:unsafe extern "C" fn(u32,Address,Address)->u32,
     source_equal:unsafe extern "C" fn(Address,u64,Address,u64)->u32,
     reference_word:unsafe extern "C" fn(Address,Address,u64)->ReferenceWord,
     storage:unsafe extern "C" fn(Address)->Address,
     append_component:unsafe extern "C" fn(Address,u64),
     push_position:unsafe extern "C" fn(Address,Address),
     append_existing:unsafe extern "C" fn(Address,Address,u64),
     append_application:unsafe extern "C" fn(Address,Address,u32),
     borrow_scope:unsafe extern "C" fn(Address,Address,Host,Scoped)->u32,
     append_borrowed:unsafe extern "C" fn(Address,Address,Address,u32),
     reference_positions:unsafe extern "C" fn(Address,Address,Address,Address,u64),
     owned_scope:unsafe extern "C" fn(Address,Address,Host,Scoped)->u32,
     position_count:unsafe extern "C" fn(Address)->u64,
     position_equal:unsafe extern "C" fn(Address,u64,Address,u64)->u32,
    }
    const HOST: Host = Host {
        scratch: std::ptr::null_mut(), position_layout: POSITION_LAYOUT,
        inspect, equal, source_equal, reference_word, storage, append_component, push_position,
        append_existing, append_application, borrow_scope, append_borrowed,
        reference_positions, owned_scope, position_count, position_equal,
    };
    unsafe extern "C"{
     #[link_name="bootstrap.ownership_place::has_owned"]fn source_has_owned(value:Address,host:Host)->u32;
     #[link_name="bootstrap.ownership_place::positions"]fn source_positions(output:Address,value:Address,owned:u32,host:Host)->u32;
     #[link_name="bootstrap.ownership_place::components"]fn source_components(output:Address,value:Address,owner:Address,host:Host)->u32;
     #[link_name="bootstrap.ownership_place::overlaps"]fn source_overlaps(a:Address,b:Address,host:Host)->u32;
    }
    pub(super) fn has_owned(value:&Place)->bool{unsafe{source_has_owned(pointer(value),HOST)!=0}}
    fn collect_positions(output: &mut Vec<Position>, value: &Place, owned: u32) -> u32 {
        let mut scratch = std::mem::MaybeUninit::<Position>::uninit();
        let host = Host { scratch: scratch.as_mut_ptr().cast(), ..HOST };
        unsafe { source_positions(std::ptr::from_mut(output).cast(), pointer(value), owned, host) }
    }

    pub(super) fn data(value: &Place) -> Vec<Position> {
        let mut output = Vec::new();
        collect_positions(&mut output, value, 0);
        output
    }

    pub(super) fn owned(value: &Place) -> Option<Vec<Position>> {
        let mut output = Vec::new();
        (collect_positions(&mut output, value, 1) != 0).then_some(output)
    }
    pub(super) fn components(value:&Place,owner:&Place)->Option<Vec<usize>>{let mut output=Vec::new();if unsafe{source_components(pointer(&mut output),pointer(value),pointer(owner),HOST)}!=0{Some(output)}else{None}}
    pub(super) fn overlaps(a:&Place,b:&Place)->bool{unsafe{source_overlaps(pointer(a),pointer(b),HOST)!=0}}
}
use owned_presence::PresenceNode;
use position::PositionChild;
pub(in crate::check) use position::{
    PositionIndex, PositionView, POSITION_VIEW,
    equal as position_equal, forget_output_positions, position_index, required_index, retain_shared_positions,
};

#[repr(C, u32)]
#[derive(Clone, Copy)]
pub(super) enum ApplicationIndex {
    Constant(u32) = 1,
    Value(ValueIdentity,Reg) = 2,
}
impl ApplicationIndex {
    pub(super) fn of(value: &Value) -> Self {
        if value.minimum() == value.maximum() {
            Self::Constant(value.minimum())
        } else {
            Self::Value(value.identity(),value.regs[0])
        }
    }
}
impl PartialEq for ApplicationIndex {fn eq(&self,other:&Self)->bool{self.cmp(other).is_eq()}}
impl Eq for ApplicationIndex {}
impl PartialOrd for ApplicationIndex {fn partial_cmp(&self,other:&Self)->Option<std::cmp::Ordering>{Some(self.cmp(other))}}
impl Ord for ApplicationIndex {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        position::compare_index(self, other)
    }
}
#[repr(C, u32)]
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum ApplicationSelection {
    None = 0,
    Some(ApplicationIndex) = 1,
}

impl From<Option<ApplicationIndex>> for ApplicationSelection {
    fn from(value: Option<ApplicationIndex>) -> Self {
        match value { None => Self::None, Some(value) => Self::Some(value) }
    }
}

impl ApplicationSelection {
    pub(super) fn index(self) -> Option<ApplicationIndex> {
        match self { Self::None => None, Self::Some(index) => Some(index) }
    }
}

#[repr(C, u32)]
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum Position {
    Initialized = 0,
    Local(usize) = 1,
    Borrowed(Arc<view::Borrow>,address::Layout,u32) = 2,
    Initialization(Arc<address::InitializationEffect>) = 3,
    Element(usize, u32) = 4,
    ViewElement([ValueIdentity; 3], Reg, ElementStride, u32) = 5,
    TileElement(usize, Reg, u32) = 6,
    Parameter(usize, usize) = 7,
    ApplicationElement(usize, ApplicationIndex, u32) = 8,
    ApplicationInput(view::LoopInput, ApplicationSelection, u32) = 9,
    Indexed(SharedPositions, ApplicationIndex) = 10,
    Conditional(PresenceNode, PositionChild, PositionChild) = 11,
    Both(PositionChild, PositionChild) = 12,
}

impl Position {
    pub(super) fn application_input(input: view::LoopInput, index: Option<ApplicationIndex>, word: u32) -> Self {
        Self::ApplicationInput(input, index.into(), word)
    }
    pub(super) fn index(positions:Vec<Self>,index:ApplicationIndex,width:usize)->Vec<Self>{position::indexed(positions,index,width)}
    pub(super) fn selected(when:owned_presence::Presence,a:Self,b:Self)->Self{position::selected(when,a,b)}
    pub(super) fn both(a:Self,b:Self)->Self{position::both(a,b)}
    pub(super) fn initialized_by(&self,initialized:&BTreeSet<Position>)->bool{position::initialized(self,initialized)}
    pub(super) fn application_word(&self,index:Option<ApplicationIndex>,word:u32)->Self{position::word(self,index,word)}
    pub(super) fn dataset_position(&self, index: bounds::Operand) -> Option<Self> { position::dataset_position(self, index) }
    pub(super) fn application_word_initialized(&self,index:Option<ApplicationIndex>,word:u32,initialized:&BTreeSet<Position>)->bool {
        position::word_initialized(self,index,word,initialized)
    }
    pub(super) fn application_prefix_initialized(&self,length:u32,word:u32,initialized:&BTreeSet<Position>)->bool{position::prefix(self,length,word,initialized)}
    pub(super) fn uses_scope(&self,scope:usize)->bool{position::scope(self,scope)}
}
pub(super) use position::{initialization_read_borrow, initialization_read_complete, merge_initialization, project_dataset_output, resolve_initialization, SharedPositions};
impl Place {
    pub(super) fn data_positions(&self)->Vec<Position>{place::data(self)}
    pub(super) fn owned_positions(&self)->Option<Vec<Position>>{place::owned(self)}
    fn has_owned_positions(&self)->bool{place::has_owned(self)}
    pub(super) fn ty(&self) -> &Ty {
        match self {
            Self::Reference { ty, .. }
            | Self::AtomicParameter(ty)
            | Self::Local(ty, _, ..)
            | Self::ReadOnlyLocal(ty, _, ..)
            | Self::Indexed { ty, .. }
            | Self::Element { ty, .. }
            | Self::TileElement { ty, .. }
            | Self::ViewElement { ty, .. } => ty,
            Self::ApplicationElement { ty, .. } => ty,
        }
    }
    pub(super) fn components_in(&self,owner:&Place)->Option<Vec<usize>>{place::components(self,owner)}
    pub(super) fn overlaps(&self,other:&Place)->bool{place::overlaps(self,other)}

    pub(super) fn storage_components(&self) -> StorageComponents<'_> {
        match self {
            Self::Local(_, slots, _) | Self::ReadOnlyLocal(_, slots, ..) => StorageComponents::Slots(slots),
            Self::Reference { words, .. } | Self::Indexed { words, .. } | Self::ViewElement { words, .. }
            | Self::TileElement { words, .. } | Self::Element { words, .. }
            | Self::ApplicationElement { words, .. } => StorageComponents::Words(words),
            Self::AtomicParameter(_) => StorageComponents::Words(&[]),
        }
    }
}

pub(super) enum StorageComponents<'a> {
    Slots(&'a [usize]),
    Words(&'a [u32]),
}

impl StorageComponents<'_> {
    pub(super) fn len(&self) -> usize {
        match self {
            Self::Slots(slots) => slots.len(),
            Self::Words(words) => words.len(),
        }
    }

    pub(super) fn at(&self, index: usize) -> usize {
        match self {
            Self::Slots(slots) => slots[index],
            Self::Words(words) => words[index] as usize,
        }
    }
}

pub(super) struct StorageAccess {
    pub kind: u32,
    pub access: Access,
    pub writable: bool,
}

#[repr(C)]
struct WritableStorage { reference: u32, permitted: u32 }

#[repr(C)]
struct MutablePlaceCursor { phase: u32, component: u64 }

#[repr(C)]
struct MutablePlaceFacts { access: u32, persistent: u32, views: u32, unique: u32, components: u64 }

#[repr(u32)]
enum MutablePlaceNeed { ViewError, Owned, Writable, Unique, Duplicate, Initialize, Complete }

#[repr(C)]
struct MutablePlaceStep { cursor: MutablePlaceCursor, need: MutablePlaceNeed }

unsafe extern "C" {
    #[link_name = "bootstrap.function_body::writable_storage"]
    fn writable_storage(kind: u32, access: u32, current: u32) -> WritableStorage;
    #[link_name = "bootstrap.function_body::mutable_place_step"]
    fn mutable_place_step(cursor: MutablePlaceCursor, facts: MutablePlaceFacts) -> MutablePlaceStep;
}
impl Builder<'_> {
    pub(super) fn storage_access(&self, base: &Place) -> StorageAccess {
        let (kind, access, writable) = match base {
            Place::Reference { access, .. } => (0, *access, false),
            Place::ApplicationElement { access, .. } => (1, *access, false),
            Place::ViewElement { .. } => (3, Access::Read, false),
            Place::TileElement { tile, .. } => (4, self.tiles[*tile].access, false),
            Place::Local(..) => (5, Access::Value, true),
            Place::ReadOnlyLocal(..) => (6, Access::Read, false),
            Place::Element { binding, writable, .. } => (7, self.view_access[binding], *writable),
            Place::AtomicParameter(_) => (8, Access::Atomic, false),
            Place::Indexed { .. } => unreachable!(),
        };
        StorageAccess { kind, access, writable }
    }

    pub(super) async fn mutable_place(&mut self, expr: &Expr, access: Access) -> Result<Option<Place>> {
        let Some(place) = unsafe { self.world.call(self.place(expr)).await }? else {
            return Ok(None);
        };
        unsafe { self.world.call(self.mutable_place_value(place,access,expr.span())).await }.map(Some)
    }
    pub(super) async fn mutable_place_value(&mut self,place:Place,access:Access,span:Span)->Result<Place> {
        let components = place.storage_components();
        let mut cursor = MutablePlaceCursor { phase: 0, component: 0 };
        let mut facts = MutablePlaceFacts {
            access: access as u32,
            persistent: u32::from(matches!(place.storage(), Place::Element { .. } | Place::ApplicationElement { .. })),
            views: u32::from(place.ty().contains_views()),
            unique: 0,
            components: components.len() as u64,
        };
        let mut seen = BTreeSet::new();
        loop {
            let step = unsafe { mutable_place_step(cursor, MutablePlaceFacts { ..facts }) };
            cursor = step.cursor;
            match step.need {
                MutablePlaceNeed::ViewError => return self.fail(span, "B185", "持久dataset的view载荷不可写或独占借出；数值字段按原权限修改"),
                MutablePlaceNeed::Owned => self.require_owned_writable(&place, span)?,
                MutablePlaceNeed::Writable => { unsafe { self.world.call(self.writable_storage(&place, span, None)).await }?; }
                MutablePlaceNeed::Unique => facts.unique = u32::from(seen.insert(components.at(cursor.component as usize))),
                MutablePlaceNeed::Duplicate => return self.fail(span, "B227", "独占借用位置不能包含重复分量"),
                MutablePlaceNeed::Initialize => { unsafe { self.world.call(self.require_initialized(&place, span)).await }?; }
                MutablePlaceNeed::Complete => return Ok(place),
            }
        }
    }
    pub(super) fn require_owned_writable(&self,place:&Place,span:Span)->Result<()> {
        if self.env.values().any(|binding|matches!(binding,Binding::OwnedValue(value)if value.ownership==application::Ownership::Borrowed && value.place().is_some_and(|root|place.overlaps(&root)))) {
            return self.fail(span,"B227","read聚合的元数据与普通字段不能写入或取得独占借用");
        }
        Ok(())
    }
    pub(super) async fn writable_storage(&mut self, place: &Place, span: Span, written: Option<bounds::Proof>) -> Result<()> {
        let base = place.storage();
        let storage = self.storage_access(base);
        let decision = unsafe { writable_storage(storage.kind, storage.access as u32, u32::from(storage.writable)) };
        if decision.reference != 0 {
            let borrow = unsafe { self.world.call(self.position_origin(base, span)).await }?.normalize();
            let written = if matches!(place, Place::Indexed { .. }) { written.map(|_| bounds::Proof::default()) } else { written };
            self.check_view_requirement(view::Requirement::Address {
                borrow, layout: address::Layout::of(base.ty()), written,
                writable: true, initialized: false, external_atomic: false, span,
            })?;
        }
        if decision.permitted == 0 {
            return self.fail(
                span,
                "B227",
                "write／inout 需要当前独占元素或可变局部位置，不能借用只读或原子共享位置",
            );
        }
        Ok(())
    }
    pub(super) fn positions(&self, place: &Place) -> Vec<Position> {
        if let Some(positions) = self.env.values().find_map(|binding| {
            let Binding::Owned(owner) = binding else {
                return None;
            };
            let identities = owner.initialization.as_ref()?;
            let components = place.components_in(&owner.place)?;
            Some(components.iter().map(|i| identities[*i].clone()).collect())
        }) {
            return positions;
        }
        place.owned_positions().unwrap()
    }
    pub(super) fn indexed_positions(
        &self,
        place: &Place,
        index: &Value,
        width: usize,
    ) -> Vec<Position> {
        if place.has_owned_positions() {
            Position::index(self.positions(place), ApplicationIndex::of(index), width)
        } else {
            Vec::new()
        }
    }
    pub(super) fn position_initialized_in(
        &self,
        position: &Position,
        initialized: &BTreeSet<Position>,
        environment: &BTreeMap<String, Binding>,
        assuming: Option<&owned_presence::Presence>,
    ) -> bool {
        let position=match assuming {
            Some(assuming)=>std::borrow::Cow::Owned(self.resolve_owned_initialization(position,Some(assuming))),
            None=>std::borrow::Cow::Borrowed(position),
        };
        let initialized=match assuming {
            Some(assuming)=>std::borrow::Cow::Owned(initialized.iter().map(|position|self.resolve_owned_initialization(position,Some(assuming))).collect()),
            None=>std::borrow::Cow::Borrowed(initialized),
        };
        let path=match assuming {
            Some(assuming)=>std::borrow::Cow::Owned(assuming.condition().assume(&self.path,true)),
            None=>std::borrow::Cow::Borrowed(&self.path),
        };
        position.initialized_by(&initialized) || address::initialized_by_effects(&position,&initialized,&path) || match position.as_ref() {
            Position::Conditional(when,a,b)=>[(&**a,when.as_ref().clone()),(&**b,when.as_ref().clone().not())].into_iter().all(|(position,when)|{
                let assuming=assuming.cloned().unwrap_or(owned_presence::Presence::All).and(when);
                self.position_initialized_in(position,&initialized,environment,Some(&assuming))
            }),
            Position::Both(a,b)=>self.position_initialized_in(a,&initialized,environment,assuming)&&self.position_initialized_in(b,&initialized,environment,assuming),
            Position::Indexed(choices,_)=>choices.iter().all(|choice|self.position_initialized_in(choice,&initialized,environment,assuming)),
            Position::ApplicationElement(scope,_,word)=>environment.values().flat_map(Binding::application_resources).any(|data|
                data.initialization.as_ref().is_some_and(|position|self.resolve_owned_initialization(position,assuming)==Position::Parameter(*scope,0))&&self.application_field_initialized_in(data,*word,&initialized)),
            _=>false,
        }
    }
    pub(super) fn is_initialized(&self, place: &Place) -> bool {
        self.positions_initialized(&self.positions(place))
    }
    pub(super) fn positions_initialized(&self, positions: &[Position]) -> bool {
        if positions.iter().all(|position| self.position_initialized_in(position, &self.initialized, &self.env,None)) {
            return true;
        }
        let initialized=self.initialized.iter().map(|position|self.resolve_owned_initialization(position,None)).collect();
        positions.iter().all(|position|self.position_initialized_in(&self.resolve_owned_initialization(position,None),&initialized,&self.env,None))
    }
    pub(super) fn incomplete_positions(&self) -> bool {
        self.env.values().any(|binding| match binding {
            Binding::Owned(owner) => {
                !self.is_initialized(&owner.place)
            }
            Binding::OwnedValue(owner) => {
                owner
                        .place()
                        .is_some_and(|place| !self.is_initialized(&place))
            }
            _ => false,
        }) || self.view_access.iter().any(|(binding, access)| {
            *access == Access::Write
                && self.program.buffers[*binding]
                    .ty
                    .components
                    .iter()
                    .any(|(_, offset)| {
                        !self
                            .initialized
                            .contains(&Position::Element(*binding, *offset))
                    })
        })
    }
    pub(super) fn defer_initialization(&mut self,place:&Place,code:&'static str,span:Span)->Result<bool> {
        self.defer_position_initialization(self.positions(place),code,span)
    }
    pub(super) fn defer_position_initialization(&mut self,positions:Vec<Position>,code:&'static str,span:Span)->Result<bool> {
        let read=address::InitializationRead{
            positions:positions.iter().map(|position|self.resolve_owned_initialization(position,None)).collect(),
            initialized:self.initialized.iter().map(|position|self.resolve_owned_initialization(position,None)).collect(),
            dataset_output: None,
        };
        let borrow = read.borrow();
        if borrow.inputs.is_empty() && !address::has_pending_initialization(&read.initialized) {
            return Ok(false);
        }
        self.check_view_requirement(view::Requirement::Initialized{borrow,read,code,span})?;
        Ok(true)
    }
    pub(super) async fn require_initialized(&mut self, place: &Place, span: Span) -> Result<()> {
        if !self.is_initialized(place) {
            if self.defer_initialization(place,"B142",span)?{return Ok(());}
            if let Some((_,borrow))=unsafe { self.world.call(self.reference_memory(place,span)).await }? {
                return self.check_view_requirement(view::Requirement::Address {borrow,layout:address::Layout::of(place.ty()),written:None,writable:false,initialized:true,external_atomic:false,span});
            }
            return self.fail(
                span,
                "B142",
                "读取或 inout 借用了尚未初始化的位置；先完整写入所需分量",
            );
        }
        Ok(())
    }
    pub(super) fn initialize(&mut self, place: &Place) {
        self.initialized.extend(self.positions(place));
    }
    // Ownership establishes the stored handle only for this destructor read.
    pub(super) async fn read_cleanup_storage<T>(&mut self,place:&Place,read:impl std::ops::AsyncFnOnce(&mut Self)->Result<T>)->Result<T> {
        let temporary=self.positions(place).into_iter()
            .filter(|position|self.initialized.insert(position.clone())).collect::<Vec<_>>();
        let result=read(self).await;
        for position in temporary {
            self.initialized.remove(&position);
        }
        result
    }
    pub(super) fn join_initialization(
        &mut self,
        choice:&owned_presence::Presence,
        yes:BTreeSet<Position>,
        no:BTreeSet<Position>,
    ) {
        use owned_presence::Presence;
        self.initialized=match choice {
            Presence::All=>yes,
            Presence::None=>no,
            choice=>{
                merge_initialization(&mut [yes, no], &[choice.clone(), choice.clone().not()], |set| set)
            }
        };
    }
    pub(super) fn borrow_owned(&mut self, place: Place) -> OwnedBinding {
        for binding in self.env.values() {
            if let Binding::OwnedValue(owner) = binding
                && let Some(root) = owner.place()
                && let Some(components) = place.components_in(&root)
            {
                return OwnedBinding {
                    proof: owner
                        .value
                        .proof
                        .project(&components, owner.value.ty.components.len()),
                    uniform: owner.value.uniform,
                    initialization: None,
                    place,
                };
            }
        }
        let projected = self.env.values().find_map(|binding| {
            let Binding::Owned(owner) = binding else {
                return None;
            };
            Some((owner, place.components_in(&owner.place)?))
        });
        if let Some((owner, components)) = projected {
            OwnedBinding {
                proof: owner
                    .proof
                    .project(&components, owner.place.ty().components.len()),
                uniform: owner.uniform,
                initialization: owner
                    .initialization
                    .as_ref()
                    .map(|ids| components.iter().map(|i| ids[*i].clone()).collect()),
                place,
            }
        } else {
            OwnedBinding {
                proof: self.projected_owned_proof(&place, None).unwrap_or_default(),
                place,
                uniform: false,
                initialization: None,
            }
        }
    }
}
