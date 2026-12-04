//! Synchronous POD numerical calls; Proof, Value and ScalarRanges stay native.
use super::*;
use crate::ast::TextureFormat;
use crate::builtin_types::ScalarBinaryOp;
#[repr(C)]
struct TextureSampleInput {
    x: ProofComponentInput,
    y: ProofComponentInput,
    z: ProofComponentInput,
    lod: ProofComponentInput,
    has_z: u32,
}
#[repr(C)]
pub(super) struct NumericalRange { lower: Bits, upper: Bits, state: u32 }
pub(super) fn decoded(value: NumericalRange) -> ScalarRanges {
    match value.state {
        1 => ScalarRanges::interval(value.lower, value.upper),
        2 => ScalarRanges::empty(),
        _ => ScalarRanges::default(),
    }
}
unsafe extern "C" {
    #[link_name="bootstrap.float_ranges::float_order"] fn source_order(width:u32,value:Bits)->Bits;
    #[link_name="bootstrap.float_ranges::float_interval"] fn source_interval(width:u32,lower:f64,upper:f64)->NumericalRange;
    #[link_name = "bootstrap.float_proofs::float_math"]
    fn source_math(operation: u32, scalar: u32, left: ProofComponentInput, right: ProofComponentInput) -> NumericalRange;
    #[link_name = "bootstrap.float_proofs::float_sum_range"]
    fn source_sum(scalar: u32, input: ProofComponentInput, maximum: Bits) -> NumericalRange;
    #[link_name = "bootstrap.float_proofs::texture_sample_range"]
    fn source_texture_sample(format: TextureFormat, input: TextureSampleInput) -> NumericalRange;
    #[link_name = "bootstrap.float_proofs::float_negate"]
    fn source_negate(scalar: u32, input: ProofComponentInput) -> NumericalRange;
}
pub(in crate::check::bounds) fn order(scalar:Scalar,value:Bits)->Bits {unsafe{source_order(scalar.bit_width(),value)}}
pub(in crate::check::bounds) fn interval(scalar:Scalar,lower:f64,upper:f64)->ScalarRanges {decoded(unsafe{source_interval(scalar.bit_width(),lower,upper)})}
pub(super) fn arithmetic_operation(op: &str) -> Option<ScalarBinaryOp> {
    match op {
        "+" => Some(ScalarBinaryOp::Add),
        "-" => Some(ScalarBinaryOp::Subtract),
        "*" => Some(ScalarBinaryOp::Multiply),
        "/" => Some(ScalarBinaryOp::Divide),
        _ => None,
    }
}
pub(in crate::check::bounds) fn math(op: MathOp, args: &[Value], component: usize) -> ScalarRanges {
    let input = |value: &Value| ProofComponentInput::value(value, component % value.regs.len());
    let scalar = args[0].ty.components[0].0;
    let right = args.get(1).map_or_else(ProofComponentInput::default, input);
    decoded(unsafe { source_math(op as u32, scalar as u32, input(&args[0]), right) })
}
pub(in crate::check::bounds) fn sum(input:&Proof,component:usize,scalar:Scalar,maximum:Bits)->ScalarRanges {
    let input = ProofComponentInput::new(input.interval_source(component), None);
    decoded(unsafe { source_sum(scalar as u32, input, maximum) })
}
pub(super) fn texture_sample(format: Option<TextureFormat>, coordinate: &Value, lod: &Value) -> Option<ScalarRanges> {
    let format = format?;
    let z = (coordinate.regs.len() == 3).then(|| ProofComponentInput::value(coordinate, 2));
    let input = TextureSampleInput {
        x: ProofComponentInput::value(coordinate, 0),
        y: ProofComponentInput::value(coordinate, 1),
        has_z: u32::from(z.is_some()),
        z: z.unwrap_or_default(),
        lod: ProofComponentInput::value(lod, 0),
    };
    let range = unsafe { source_texture_sample(format, input) };
    (range.state == 1).then(|| decoded(range))
}

pub(in crate::check::bounds) fn negate(value: &Value, component: usize) -> ScalarRanges {
    let scalar = value.ty.components[component].0;
    decoded(unsafe { source_negate(scalar as u32, ProofComponentInput::value(value, component)) })
}
