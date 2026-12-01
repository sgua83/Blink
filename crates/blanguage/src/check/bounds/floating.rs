//! 同一Proof区间集合中的有限浮点次序；不拥有运行资源或另一份事实表。
use super::*;
use crate::ir::scalar_ranges::RangeInput;
#[path="floating/scalar.rs"]
mod scalar;
use scalar::FloatProofInput;
pub(super) use scalar::{CastOrigin,order,bits,interval,bitcast,cast,math,sum,negate};

unsafe extern "C" {
    #[link_name = "bootstrap.scalar_fold::float_bound_at_call"]
    fn float_bound_at_call(
        input: RangeInput, maximum: u64, source: BitRange,
        scale: f64, offset: f64, reciprocal: f64, include_numeric: u32,
    ) -> FloatBoundProjection;
    #[link_name = "bootstrap.scalar_fold::float_ranges_require_preserve"]
    fn ranges_require_preserve(scalar: u32, input: FloatProofInput, domains: *const Domains) -> bool;
}

impl Value {
    pub(in crate::check) fn requires_float_preserve(&self, component: usize) -> bool {
        let component = component % self.regs.len();
        let scalar = self.ty.components[component].0;
        let domains = self.proof.domains.get(component).map_or(std::ptr::null(), std::ptr::from_ref);
        unsafe { ranges_require_preserve(scalar as u32, FloatProofInput::value(self, component), domains) }
    }
}

impl Proof {
    pub(in crate::check) fn binary_requires_float_preserve(
        &self, scalar: Scalar, component: usize, a: &Value, b: &Value, comparison: bool,
    ) -> bool {
        a.requires_float_preserve(component) || b.requires_float_preserve(component)
            || (!comparison && unsafe {
                let input = FloatProofInput::new(self.interval_source(component), None);
                let domains = self.domains.get(component).map_or(std::ptr::null(), std::ptr::from_ref);
                ranges_require_preserve(scalar as u32, input, domains)
            })
    }
}

pub(super) fn ranges(value: &Value, component: usize) -> ScalarRanges {
    let scalar = value.ty.components[component].0;
    let ranges = value.proof.range_set(component).restrict(0, scalar.bit_mask());
    match &value.constant {
        Some(values) => { let at = order(scalar, values[component]); ranges.restrict(at, at) }
        None => ranges,
    }
}

impl Proof {
    pub(in crate::check) fn texture_sample(
        format: Option<crate::ast::TextureFormat>, coordinate: &Value, lod: &Value,
    ) -> Self {
        let Some(range) = scalar::texture_sample(format, coordinate, lod) else {
            return Self::default();
        };
        Self { ranges: vec![range; 4], ..Self::default() }
    }
}

#[repr(C)]
struct FloatBoundProjection {
    source: BitRange,
    range: scalar::NumericalRange,
}

impl FloatingBound {
    fn coefficients(self) -> [f64; 3] { self.terms.map(f64::from_bits) }

    fn project(self, input: CallInput<'_>, include_numeric: bool) -> Option<(Self, scalar::NumericalRange)> {
        let [scale, offset, reciprocal] = self.coefficients();
        let projection = unsafe {
            float_bound_at_call(
                RangeInput::records(input.intervals(), range_sets::read_record),
                self.scalar.bit_mask(), BitRange { lower: self.lower, upper: self.upper },
                scale, offset, reciprocal, u32::from(include_numeric),
            )
        };
        let BitRange { lower, upper } = projection.source;
        (lower <= upper).then_some((Self { lower, upper, ..self }, projection.range))
    }

    pub(super) fn at_call(self, bindings: &impl CallBindings) -> Option<Self> {
        let input = bindings.input(self.source)?;
        let source = input.identity()?;
        let (bound, _) = self.project(input, false)?;
        Some(Self { source, ..bound })
    }

    pub(super) fn project_at_call(
        self, bindings: &impl CallBindings,
    ) -> Option<(Option<Self>, Option<ScalarRanges>)> {
        let input = bindings.input(self.source)?;
        let include_numeric = self.form == FloatingForm::Upper;
        let (bound, range) = self.project(input, include_numeric)?;
        let mapped = input.identity().map(|source| Self { source, ..bound });
        Some((mapped, include_numeric.then(|| scalar::decoded(range))))
    }
}
type ArithmeticBorrow = *const std::ffi::c_void;

#[repr(C)]
struct ArithmeticHost {
    output: *mut Domains,
    context: ArithmeticBorrow,
    below: unsafe extern "C" fn(ArithmeticBorrow, ArithmeticBorrow, ArithmeticBorrow, ArithmeticBorrow) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.scalar_fold::float_arithmetic_proof"]
    fn produce_arithmetic(
        op: u32, scalar_code: u32, left: FloatProofInput, right: FloatProofInput,
        left_domains: *const Domains, right_domains: *const Domains, host: ArithmeticHost,
    ) -> scalar::NumericalRange;
}

unsafe extern "C" fn arithmetic_origin_below(
    context: ArithmeticBorrow, left: ArithmeticBorrow, right: ArithmeticBorrow, scalar: ArithmeticBorrow,
) -> u32 {
    let builder = unsafe { &*context.cast::<Builder<'_>>() };
    u32::from(unsafe {
        builder.integer_below(*left.cast::<ValueIdentity>(), *right.cast::<ValueIdentity>(), *scalar.cast::<Scalar>())
    })
}

pub(super) fn arithmetic(
    builder: &Builder<'_>, op: &str, a: &Value, b: &Value, count: usize, scalar: Scalar,
) -> Proof {
    let tracks_domains = scalar == Scalar::F32;
    let Some(operation) = scalar::arithmetic_operation(op) else {
        let mut proof = Proof::default();
        proof.ranges.resize_with(count, ScalarRanges::default);
        if tracks_domains { proof.domains.resize_with(count, Domains::new); }
        return proof;
    };
    let operation = operation as u32;
    let mut proof = Proof {
        ranges: Vec::with_capacity(count),
        domains: Vec::with_capacity(if tracks_domains { count } else { 0 }),
        ..Proof::default()
    };
    for component in 0..count {
        let (ai, bi) = (component % a.regs.len(), component % b.regs.len());
        let left_domains = a.proof.domains.get(ai).map_or(std::ptr::null(), std::ptr::from_ref);
        let right_domains = b.proof.domains.get(bi).map_or(std::ptr::null(), std::ptr::from_ref);
        let mut result = Domains::new();
        let range = unsafe {
            produce_arithmetic(
                operation, scalar as u32, FloatProofInput::value(a, ai), FloatProofInput::value(b, bi),
                left_domains, right_domains,
                ArithmeticHost {
                    output: &mut result, context: std::ptr::from_ref(builder).cast(), below: arithmetic_origin_below,
                },
            )
        };
        proof.ranges.push(scalar::decoded(range));
        if tracks_domains { proof.domains.push(result); }
    }
    proof
}
