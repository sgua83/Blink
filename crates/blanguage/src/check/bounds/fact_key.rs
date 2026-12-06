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
