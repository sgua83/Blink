//! Rust callers borrow the same C-layout keys compared by the B fact store.
use crate::{
    codec::{ReadStatus, contracts::{self, Address, Bytes, Native, Slot, address, append, slot}},
    ir::{Bits, Comparison, Reg, Scalar},
};
use std::{cmp::Ordering, ffi::c_void, ptr};

#[path = "origin_store.rs"]
pub(crate) mod origins;
#[path = "proof_ranges.rs"]
pub(crate) mod ranges;
#[path = "facts.rs"]
pub(crate) mod tree;
#[path = "codec.rs"]
pub(crate) mod conditions;
#[path = "proof_columns.rs"]
pub(crate) mod columns;
#[path = "contract.rs"]
pub(crate) mod contract;

pub(crate) mod fact_projections {
    use super::{Fact, IndexDomain, Operand, ScalarPredicate, ValueIdentity};
    use crate::ir::{Comparison, Scalar};
    use std::{ffi::c_void, mem::MaybeUninit, ptr};

    type Borrowed = *const c_void;
    type Slot = *mut c_void;

    #[derive(Clone, Copy, Default)]
    #[repr(C)]
    pub(crate) struct Fields {
        present: u32,
        kind: u32,
        first: Borrowed,
        second: Borrowed,
        payload: Borrowed,
        scalar: Borrowed,
        value: u64,
        mask: u64,
        flag: u32,
        fixed: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.fact_key::inspect_fact"]
        fn project(fact: Borrowed) -> Fields;
        #[link_name = "bootstrap.fact_key::materialize_fact"]
        fn materialize(view: Fields, output: Slot);
        #[link_name = "bootstrap.fact_key::fact_bound"]
        fn fact_bound(identity: Borrowed, scalar: Borrowed, value: u64, minimum: u32) -> Fields;
        #[link_name = "bootstrap.fact_key::inspect_fact_scalar"]
        pub(crate) fn scalar(value: Borrowed) -> ScalarView;
    }

    impl From<&Fact> for Fields {
        fn from(fact: &Fact) -> Self {
            unsafe { project(ptr::from_ref(fact).cast()) }
        }
    }

    pub(crate) unsafe fn key(view: Fields) -> Fact {
        let mut result = std::mem::MaybeUninit::<Fact>::uninit();
        unsafe {
            materialize(view, result.as_mut_ptr().cast());
            result.assume_init()
        }
    }

    type Lookup = unsafe extern "C" fn(Slot, &ValueIdentity) -> *const ValueIdentity;

    unsafe extern "C" {
        #[link_name = "bootstrap.fact_key::rename_fact_key"]
        fn rename_key(source: &Fact, output: *mut Fact, context: Slot, lookup: Lookup);
        #[link_name = "bootstrap.fact_key::rename_index_domain"]
        fn rename_domain(source: &IndexDomain, output: *mut IndexDomain, context: Slot, lookup: Lookup) -> *const IndexDomain;
        #[link_name = "bootstrap.fact_key::visit_domain_identities"]
        fn visit_domain_identities(source: &IndexDomain, context: Borrowed,
            accept: unsafe extern "C" fn(Borrowed, &ValueIdentity) -> u32) -> u32;
    }

    struct IdentityMapping<'a, F> {
        map: &'a F,
        mapped: MaybeUninit<ValueIdentity>,
    }

    unsafe extern "C" fn mapped_identity<F: Fn(ValueIdentity) -> ValueIdentity>(
        context: Slot, source: &ValueIdentity,
    ) -> *const ValueIdentity {
        let mapping = unsafe { &mut *context.cast::<IdentityMapping<'_, F>>() };
        let result = (mapping.map)(*source);
        if result == *source {
            return ptr::null();
        }
        // B copies this value before it asks for the next identity.
        mapping.mapped.write(result)
    }

    pub(crate) fn map_fact<F: Fn(ValueIdentity) -> ValueIdentity>(source: Fact, map: &F) -> Fact {
        let mut mapping = IdentityMapping { map, mapped: MaybeUninit::uninit() };
        let mut output = MaybeUninit::uninit();
        unsafe {
            rename_key(&source, output.as_mut_ptr(), ptr::from_mut(&mut mapping).cast(), mapped_identity::<F>);
            output.assume_init()
        }
    }

    pub(crate) fn map_domain<F: Fn(ValueIdentity) -> ValueIdentity>(source: IndexDomain, map: &F) -> IndexDomain {
        let mut mapping = IdentityMapping { map, mapped: MaybeUninit::uninit() };
        let mut output = MaybeUninit::uninit();
        // The result borrows either the original record or this call's output.
        unsafe {
            *rename_domain(&source, output.as_mut_ptr(), ptr::from_mut(&mut mapping).cast(), mapped_identity::<F>)
        }
    }

    pub(crate) fn any_domain_identity<F: Fn(&ValueIdentity) -> bool>(domain: &IndexDomain, test: &F) -> bool {
        unsafe extern "C" fn matches<F: Fn(&ValueIdentity) -> bool>(context: Borrowed, identity: &ValueIdentity) -> u32 {
            let test = unsafe { &*context.cast::<F>() };
            u32::from(test(identity))
        }
        unsafe { visit_domain_identities(domain, ptr::from_ref(test).cast(), matches::<F>) != 0 }
    }

    pub(crate) use crate::compiled_facts::order_identity as compare;

    #[repr(C)]
    pub(crate) struct ScalarView {
        kind: u32,
        width: u32,
        mask: u64,
        bias: u64,
    }
    pub(crate) unsafe extern "C" fn same_scalar(a: Borrowed, b: Borrowed) -> u32 {
        u32::from(unsafe { *a.cast::<Scalar>() == *b.cast::<Scalar>() })
    }

    pub(crate) fn bound(id: &ValueIdentity, scalar: &Scalar, value: u64, minimum: bool) -> Fields {
        unsafe { fact_bound(ptr::from_ref(id).cast(), ptr::from_ref(scalar).cast(), value, u32::from(minimum)) }
    }

    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct OperandView {
        identity: Borrowed,
        bits: u64,
        scalar: Borrowed,
        is_constant: u32,
    }
    pub(crate) fn operand(value: &Operand) -> OperandView {
        match value {
            Operand::Value(id) => OperandView {
                identity: ptr::from_ref(id).cast(),
                bits: 0,
                scalar: ptr::null(),
                is_constant: 0,
            },
            Operand::Constant(scalar, bits) => OperandView {
                identity: ptr::null(),
                bits: *bits,
                scalar: ptr::from_ref(scalar).cast(),
                is_constant: 1,
            },
        }
    }
    // The comparison subset of bootstrap.scalar_fold::BinaryOperation.
    #[repr(u32)]
    enum PredicateOperation {
        Equal = 10,
        NotEqual = 11,
        Less = 12,
        Greater = 13,
        LessEqual = 14,
        GreaterEqual = 15,
    }
    #[repr(C)]
    pub(crate) struct PredicateView {
        scalar: Borrowed,
        operation: PredicateOperation,
        left: OperandView,
        right: OperandView,
    }
    impl PredicateView {
        pub(crate) unsafe fn key(self) -> ScalarPredicate {
            let operation = match self.operation {
                PredicateOperation::Equal => Comparison::Equal,
                PredicateOperation::NotEqual => Comparison::NotEqual,
                PredicateOperation::Less => Comparison::Less,
                PredicateOperation::Greater => Comparison::Greater,
                PredicateOperation::LessEqual => Comparison::LessEqual,
                PredicateOperation::GreaterEqual => Comparison::GreaterEqual,
            };
            let scalar = unsafe { *self.scalar.cast::<Scalar>() };
            ScalarPredicate::new(operation, scalar, unsafe { operand_key(self.left) }, unsafe { operand_key(self.right) })
        }
    }
    pub(crate) unsafe extern "C" fn predicate(value: Borrowed) -> PredicateView {
        let value = unsafe { &*value.cast::<ScalarPredicate>() };
        let operation = match value.op {
            Comparison::Equal => PredicateOperation::Equal,
            Comparison::NotEqual => PredicateOperation::NotEqual,
            Comparison::Less => PredicateOperation::Less,
            Comparison::Greater => PredicateOperation::Greater,
            Comparison::LessEqual => PredicateOperation::LessEqual,
            Comparison::GreaterEqual => PredicateOperation::GreaterEqual,
        };
        PredicateView {
            scalar: ptr::from_ref(&value.scalar).cast(),
            operation,
            left: operand(&value.a),
            right: operand(&value.b),
        }
    }

    #[repr(C)]
    pub(crate) struct DomainView {
        kind: u32,
        identity: Borrowed,
        count: u32,
        distance: u32,
    }
    pub(crate) unsafe extern "C" fn domain(value: Borrowed) -> DomainView {
        let mut view = DomainView {
            kind: 0,
            identity: ptr::null(),
            count: 0,
            distance: 0,
        };
        match unsafe { &*value.cast::<IndexDomain>() } {
            IndexDomain::Fixed(count) => {
                view.kind = 1;
                view.count = *count;
            }
            IndexDomain::Upper(id, distance) => {
                view.kind = 2;
                view.identity = ptr::from_ref(id).cast();
                view.distance = *distance;
            }
            IndexDomain::ApplicationData(id) => {
                view.kind = 3;
                view.identity = ptr::from_ref(id).cast();
            }
            IndexDomain::ApplicationLength(id) => {
                view.kind = 4;
                view.identity = ptr::from_ref(id).cast();
            }
            _ => {}
        }
        view
    }

    pub(crate) unsafe fn operand_key(view: OperandView) -> Operand {
        if view.is_constant != 0 {
            Operand::Constant(unsafe { *view.scalar.cast::<Scalar>() }, view.bits)
        } else {
            Operand::Value(unsafe { *view.identity.cast::<ValueIdentity>() })
        }
    }
    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct ExpressionView {
        present: u32,
        operation: u32,
        scalar: Borrowed,
        left: OperandView,
        right: OperandView,
        definition: Borrowed,
    }
    pub(crate) fn expression(value: &super::IntegerExpression) -> ExpressionView {
        use super::{IntegerExpression, IntegerOperation};
        let IntegerExpression::Binary(op, scalar, left, right) = value else {
            return ExpressionView {
                present: 1,
                operation: 10,
                scalar: ptr::from_ref(&Scalar::U32).cast(),
                definition: ptr::from_ref(value).cast(),
                ..Default::default()
            };
        };
        let operation = match op {
            IntegerOperation::Add => 0,
            IntegerOperation::Subtract => 1,
            IntegerOperation::Multiply => 2,
            IntegerOperation::Divide => 3,
            IntegerOperation::Remainder => 4,
            IntegerOperation::And => 5,
            IntegerOperation::Or => 6,
            IntegerOperation::Xor => 7,
            IntegerOperation::ShiftLeft => 8,
            IntegerOperation::ShiftRight => 9,
        };
        ExpressionView {
            present: 1,
            operation,
            scalar: ptr::from_ref(scalar).cast(),
            left: operand(left),
            right: operand(right),
            definition: ptr::from_ref(value).cast(),
        }
    }
    // Both value and comparison conditions borrow this same original domain field.
    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct ConditionDomain {present:u32,common:u32,original:Borrowed}
    impl From<&IndexDomain> for ConditionDomain {
        fn from(domain:&IndexDomain)->Self {
            Self{present:1,common:u32::from(matches!(domain,IndexDomain::CommonRange(..))),original:ptr::from_ref(domain).cast()}
        }
    }
}

impl ScalarPredicate {
    pub(crate) fn new(mut op: Comparison, scalar: Scalar, mut a: Operand, mut b: Operand) -> Self {
        match op {
            Comparison::Greater => { op = Comparison::Less; std::mem::swap(&mut a, &mut b); }
            Comparison::GreaterEqual => { op = Comparison::LessEqual; std::mem::swap(&mut a, &mut b); }
            Comparison::Equal | Comparison::NotEqual if b < a => std::mem::swap(&mut a, &mut b),
            _ => {}
        }
        Self { op, scalar, a, b }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.ordered_tree::fact_tree_clear"]
    pub(crate) fn clear_tree(tree: Slot);
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum ValueIdentity {
    Register(Reg),
    // 资源的长度身份不随每次装载而变化；只存在于编译期。
    DataLength(usize),
    TileLength,
    // 原生位置参数入口的内容身份，与传递地址的机器寄存器分开。
    ParameterContent(usize, usize),
    // 资源叶输入与重叠载荷中的view值分开命名，不占机器参数。
    ResourceParameter(usize, usize),
    // Semantic storage input, separate from native pointer bits and parameter contents.
    ParameterStorage(usize),
    ElementComponent(usize),
    ElementParent(usize, usize),
    // Bound ordinal in the original Data.elements scope, never a machine register.
    ElementIndex(usize),
    DatasetContent(usize, usize, usize),
    // The numeric storage snapshot produced by this actual call, not a machine argument.
    MemoryValue(usize, usize),
    LoopValue(usize, usize),
    TaskResult(usize),
    TaskCompletion(Reg, usize),
    TaskWorkCompletion(u32,u32),
    // 普通调用的实际任务返回句柄所确定的来源分支。
    TaskControl(Reg),
    // 普通返回实际交接的任务来源，按原结果分量命名。
    TaskReturnSource(usize),
}
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum IndexDomain {
    Data(usize),
    Fixed(u32),
    Tile,
    DataLength(usize),
    TileLength,
    View([ValueIdentity; 3]),
    ViewLength([ValueIdentity; 3]),
    ApplicationData(ValueIdentity),
    ApplicationLength(ValueIdentity),
    // 无符号整数关系；距离按数学整数解释，不进行机器回绕。
    Upper(ValueIdentity, u32), // value + distance <= limit
    Lower(ValueIdentity, u32), // value >= base + distance
    Room(ValueIdentity), // value + base <= u32::MAX
    Sum(ValueIdentity, ValueIdentity), // value == left + right，已证明不回绕
    Offset(ValueIdentity, u32), // value == base + amount，已证明不回绕
    Shifted(ValueIdentity, ValueIdentity, u32), // value + distance <= base + limit
    Computed(IntegerExpression),
    // Selected numeric snapshots inherit common bounds, never common value identity.
    CommonRange(ValueIdentity,Scalar,Scalar,Scalar,Scalar),
    KnownBits(Scalar,Bits,Bits),
    Floating(FloatingBound),
}

// 运算关系只引用已求值的快照；常量使用实际类型与位模式。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum Operand {
    Value(ValueIdentity),
    Constant(Scalar, Bits),
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum Selector {
    Direct(Operand),
    Affine { base: ValueIdentity, scale: i128, offset: i128 },
    Prefix(Operand),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub(crate) enum IntegerOperation { Add, Subtract, Multiply, Divide, Remainder, And, Or, Xor, ShiftLeft, ShiftRight }
// Numeric facts use eight-byte alignment. Keep the same selector without
// imposing the alignment of its affine coefficients on every captured fact.
#[repr(C, packed(8))]
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct IndexSelection(pub(crate) Selector);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum IntegerExpression {
    Binary(IntegerOperation, Scalar, Operand, Operand),
    Selection(IndexSelection),
}

// Predicates retain the scalar type through substitution. Floating results
// retain unordered semantics: NaN makes !(a < b) different from a >= b.
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub(crate) struct ScalarPredicate {
    pub(crate) op: Comparison,
    pub(crate) scalar: Scalar,
    pub(crate) a: Operand,
    pub(crate) b: Operand,
}

// The existing numeric fact owns one source snapshot and its valid integer domain.
// Upper means value <= a*d+b+c/d (a >= 0); Cast names the actual F32 conversion.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub(crate) enum FloatingForm { Cast, Upper }
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub(crate) struct FloatingBound {
    pub(crate) source: ValueIdentity,
    pub(crate) lower: Bits,
    pub(crate) upper: Bits,
    pub(crate) terms: [Bits; 3],
    pub(crate) scalar: Scalar,
    pub(crate) form: FloatingForm,
}

#[derive(Clone, Copy)]
#[repr(u32)]
pub(crate) enum Fact {
    Equal(ValueIdentity, ValueIdentity),
    Index(ValueIdentity, IndexDomain),
    Minimum(ValueIdentity, Scalar, Bits),
    Maximum(ValueIdentity, Scalar, Bits),
    NonZero(ValueIdentity),
    Boolean(ValueIdentity, bool),
    Below(ValueIdentity, ValueIdentity, bool, Scalar),
    Outside(ValueIdentity,IndexDomain),
    Zero(ValueIdentity),
    NotEqual(ValueIdentity, ValueIdentity),
    Predicate(ScalarPredicate, bool),
}
impl PartialEq for Fact {
    fn eq(&self, other: &Self) -> bool {
        self.cmp(other).is_eq()
    }
}
impl Eq for Fact {}

type Key = *const c_void;

// The B store uses 144-byte keys and reads their explicitly laid-out fields.
const _: () = {
    assert!(size_of::<Fact>() == 144 && align_of::<Fact>() == 8);
    assert!(size_of::<ValueIdentity>() == 32 && align_of::<ValueIdentity>() == 8);
    assert!(size_of::<IndexDomain>() == 104 && align_of::<IndexDomain>() == 8);
    assert!(size_of::<Operand>() == 40 && align_of::<Operand>() == 8);
    assert!(size_of::<Selector>() == 80 && align_of::<Selector>() == 16);
    assert!(size_of::<IntegerExpression>() == 88 && align_of::<IntegerExpression>() == 8);
    assert!(size_of::<ScalarPredicate>() == 88 && align_of::<ScalarPredicate>() == 8);
    assert!(size_of::<FloatingBound>() == 80 && align_of::<FloatingBound>() == 8);
};

unsafe extern "C" {
    #[link_name = "bootstrap.fact_key::order_identity"]
    pub(crate) fn order_identity(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_domain"]
    fn order_domain(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_operand"]
    fn order_operand(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_selector"]
    fn order_selector(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_predicate"]
    fn order_predicate(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_expression"]
    fn order_expression(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_floating"]
    fn order_floating(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_fact<0>"]
    fn order_fact(left: Key, right: Key) -> i32;
}

macro_rules! order {
    ($key:ty, $native:ident) => {
        impl Ord for $key {
            fn cmp(&self, other: &Self) -> Ordering {
                unsafe { $native(ptr::from_ref(self).cast(), ptr::from_ref(other).cast()).cmp(&0) }
            }
        }

        impl PartialOrd for $key {
            fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
                Some(self.cmp(other))
            }
        }
    };
}

order!(ValueIdentity, order_identity);
order!(IndexDomain, order_domain);
order!(Operand, order_operand);
order!(Selector, order_selector);
order!(ScalarPredicate, order_predicate);
order!(IntegerExpression, order_expression);
order!(FloatingBound, order_floating);
order!(Fact, order_fact);

type Append = unsafe extern "C" fn(Slot, *const u8, usize);

macro_rules! numeric_codec {
    ($ty:ty, $empty:expr, $write:ident, $read:ident, $writer:literal, $reader:literal) => {
        unsafe extern "C" {
            #[link_name = $writer]
            fn $write(source: Address, output: Slot, append: Append);
            #[link_name = $reader]
            fn $read(input: Bytes, position: *mut usize, output: Slot) -> ReadStatus;
        }
        impl Native for $ty {
            fn empty() -> Self {
                $empty
            }
            unsafe fn write(&self, output: Slot) {
                unsafe { $write(address(self), output, append) }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe { $read(bytes, position, slot(output)) }
            }
        }
        contracts::codec!($ty);
    };
}

numeric_codec!(
    ValueIdentity,
    ValueIdentity::Register(0),
    write_identity, read_identity,
    "bootstrap.contract_codec::numeric_write_identity_key",
    "bootstrap.contract_codec::numeric_read_identity_key"
);
numeric_codec!(
    Operand,
    Operand::Value(ValueIdentity::Register(0)),
    write_operand, read_operand,
    "bootstrap.contract_codec::numeric_write_operand_key",
    "bootstrap.contract_codec::numeric_read_operand_key"
);
numeric_codec!(
    Selector,
    Selector::Direct(Operand::Value(ValueIdentity::Register(0))),
    write_selection, read_selection,
    "bootstrap.contract_codec::numeric_write_selection_key",
    "bootstrap.contract_codec::numeric_read_selection_key"
);
numeric_codec!(
    IntegerOperation,
    IntegerOperation::Add,
    write_integer, read_integer,
    "bootstrap.contract_codec::numeric_write_integer_key",
    "bootstrap.contract_codec::numeric_read_integer_key"
);
numeric_codec!(
    IntegerExpression,
    IntegerExpression::Binary(
        IntegerOperation::Add, Scalar::F32,
        Operand::Value(ValueIdentity::Register(0)), Operand::Value(ValueIdentity::Register(0)),
    ),
    write_expression, read_expression,
    "bootstrap.contract_codec::numeric_write_expression_key",
    "bootstrap.contract_codec::numeric_read_expression_key"
);
numeric_codec!(
    Comparison,
    Comparison::Equal,
    write_comparison, read_comparison,
    "bootstrap.contract_codec::numeric_write_comparison_key",
    "bootstrap.contract_codec::numeric_read_comparison_key"
);
numeric_codec!(
    FloatingForm,
    FloatingForm::Cast,
    write_floating_form, read_floating_form,
    "bootstrap.contract_codec::numeric_write_floating_form_key",
    "bootstrap.contract_codec::numeric_read_floating_form_key"
);
numeric_codec!(
    FloatingBound,
    FloatingBound {
        source: ValueIdentity::Register(0), lower: 0, upper: 0,
        terms: [0; 3], scalar: Scalar::F32, form: FloatingForm::Cast,
    },
    write_floating, read_floating,
    "bootstrap.contract_codec::numeric_write_floating_key",
    "bootstrap.contract_codec::numeric_read_floating_key"
);
numeric_codec!(
    ScalarPredicate,
    ScalarPredicate {
        op: Comparison::Equal, scalar: Scalar::F32,
        a: Operand::Value(ValueIdentity::Register(0)), b: Operand::Value(ValueIdentity::Register(0)),
    },
    write_predicate, read_predicate,
    "bootstrap.contract_codec::numeric_write_predicate_key",
    "bootstrap.contract_codec::numeric_read_predicate_key"
);
numeric_codec!(
    IndexDomain,
    IndexDomain::Tile,
    write_domain, read_domain,
    "bootstrap.contract_codec::numeric_write_domain",
    "bootstrap.contract_codec::numeric_read_domain"
);
numeric_codec!(
    Fact,
    Fact::NonZero(ValueIdentity::TileLength),
    write_fact, read_fact,
    "bootstrap.contract_codec::numeric_write_fact",
    "bootstrap.contract_codec::numeric_read_fact"
);

pub(crate) mod domains {
    use super::{IndexDomain, clear_tree};
    use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};
    use std::{cmp::Ordering, iter::FusedIterator, ptr};

    // B allocates the rows and owns their order. Keys have the original
    // IndexDomain layout, and a borrowed cursor keeps the allocation stable.
    #[repr(C)]
    pub(crate) struct Domains {
        records: Slot,
        root: usize,
        count: usize,
        capacity: usize,
    }

    unsafe impl Send for Domains {}
    unsafe impl Sync for Domains {}

    #[derive(Clone, Copy, Default)]
    #[repr(C)]
    struct Cursor {
        front: usize,
        back: usize,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.proof_facts::domain_tree_copy"]
        fn copy(original: &Domains, output: &mut Domains);
        #[link_name = "bootstrap.proof_facts::domain_tree_insert"]
        fn insert(tree: &mut Domains, key: &IndexDomain) -> u32;
        #[link_name = "bootstrap.proof_facts::domain_tree_contains"]
        fn contains(tree: &Domains, key: &IndexDomain) -> u32;
        #[link_name = "bootstrap.proof_facts::domain_tree_cursor"]
        fn cursor(tree: &Domains) -> Cursor;
        #[link_name = "bootstrap.proof_facts::domain_tree_next"]
        fn next(tree: &Domains, cursor: &mut Cursor, reverse: u32) -> *const IndexDomain;
        #[link_name = "bootstrap.proof_facts::domain_tree_compare"]
        fn compare(left: &Domains, right: &Domains) -> i32;
    }

    impl Domains {
        pub(crate) const fn new() -> Self {
            Self { records: ptr::null_mut(), root: 0, count: 0, capacity: 0 }
        }

        pub(crate) fn len(&self) -> usize { self.count }

        pub(crate) fn is_empty(&self) -> bool { self.count == 0 }

        pub(crate) fn clear(&mut self) {
            unsafe { clear_tree(contracts::slot(self)) }
        }

        pub(crate) fn insert(&mut self, domain: IndexDomain) -> bool {
            unsafe { insert(self, &domain) != 0 }
        }

        pub(crate) fn contains(&self, domain: &IndexDomain) -> bool {
            unsafe { contains(self, domain) != 0 }
        }

        pub(crate) fn iter(&self) -> Iter<'_> {
            Iter { tree: Some(self), position: unsafe { cursor(self) } }
        }

    }

    impl Default for Domains {
        fn default() -> Self { Self::new() }
    }

    impl Drop for Domains {
        fn drop(&mut self) { self.clear(); }
    }

    impl Clone for Domains {
        fn clone(&self) -> Self {
            let mut result = Self::new();
            unsafe { copy(self, &mut result) };
            result
        }
    }

    impl PartialEq for Domains {
        fn eq(&self, other: &Self) -> bool {
            self.count == other.count && self.cmp(other).is_eq()
        }
    }
    impl Eq for Domains {}
    impl PartialOrd for Domains {
        fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
            Some(self.cmp(other))
        }
    }
    impl Ord for Domains {
        fn cmp(&self, other: &Self) -> Ordering {
            unsafe { compare(self, other).cmp(&0) }
        }
    }

    impl Extend<IndexDomain> for Domains {
        fn extend<I: IntoIterator<Item = IndexDomain>>(&mut self, values: I) {
            for value in values { self.insert(value); }
        }
    }

    impl FromIterator<IndexDomain> for Domains {
        fn from_iter<I: IntoIterator<Item = IndexDomain>>(values: I) -> Self {
            let mut result = Self::new();
            result.extend(values);
            result
        }
    }

    impl<const N: usize> From<[IndexDomain; N]> for Domains {
        fn from(values: [IndexDomain; N]) -> Self {
            values.into_iter().collect()
        }
    }

    impl Native for Domains {
        fn empty() -> Self { Self::new() }

        unsafe fn write(&self, output: Slot) {
            unsafe { contracts::write_iter(self.iter(), self.len(), output) }
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            unsafe { contracts::read_elements(context, &mut |domain| { output.insert(domain); }) }
        }
    }

    #[derive(Clone, Default)]
    pub(crate) struct Iter<'a> {
        tree: Option<&'a Domains>,
        position: Cursor,
    }
    impl<'a> Iterator for Iter<'a> {
        type Item = &'a IndexDomain;
        fn next(&mut self) -> Option<Self::Item> {
            unsafe { next(self.tree?, &mut self.position, 0).as_ref() }
        }
    }
    impl DoubleEndedIterator for Iter<'_> {
        fn next_back(&mut self) -> Option<Self::Item> {
            unsafe { next(self.tree?, &mut self.position, 1).as_ref() }
        }
    }
    impl FusedIterator for Iter<'_> {}

    impl<'a> IntoIterator for &'a Domains {
        type Item = &'a IndexDomain;
        type IntoIter = Iter<'a>;
        fn into_iter(self) -> Self::IntoIter { self.iter() }
    }

    pub(crate) struct IntoIter {
        tree: Domains,
        position: Cursor,
    }
    impl Iterator for IntoIter {
        type Item = IndexDomain;
        fn next(&mut self) -> Option<Self::Item> {
            unsafe { next(&self.tree, &mut self.position, 0).as_ref().copied() }
        }
    }
    impl IntoIterator for Domains {
        type Item = IndexDomain;
        type IntoIter = IntoIter;
        fn into_iter(self) -> Self::IntoIter {
            let position = unsafe { cursor(&self) };
            IntoIter { tree: self, position }
        }
    }
}
