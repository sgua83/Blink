module bootstrap.proof_arithmetic;

import bootstrap.value_proof_capture;
import bootstrap.proof_columns;

extern "C" void proof_math(
    u32 op,
    ValueProofSource left,
    u32 has_right,
    ValueProofSource right,
    address output
) on cpu;

extern "C" void proof_unary(
    u32 op,
    ValueProofSource value,
    address output
) on cpu;

extern "C" void proof_texture_sample(
    u32 has_format,
    u32 format,
    ValueProofSource coordinate,
    ValueProofSource lod,
    address output
) on cpu;

extern "C" bool proof_float_preserve_value(
    ValueProofSource value,
    usize component
) on cpu;

extern "C" bool proof_float_preserve_result(
    address proof,
    u32 scalar,
    usize component
) on cpu;

extern "C" void proof_written_integer_bits(
    address proof,
    usize component,
    u32 scalar,
    u64 mask,
    u64 kept,
    u64 ordered,
    address output
) on cpu;

extern "C" void proof_float_arithmetic(
    address op_ptr,
    usize op_len,
    u32 scalar,
    usize count,
    ValueProofSource left,
    ValueProofSource right,
    address below_ctx,
    cfn<bool, address, address, address, address> below_fn,
    address output
) on cpu requires nonzero(below_fn);

extern "C" void proof_float_sum_range(
    address input,
    usize component,
    u32 scalar,
    u64 maximum,
    address output
) on cpu;

extern "C" void proof_shift_known_bits(
    ValueProofSource left,
    ValueProofSource right,
    u32 scalar,
    u32 is_left,
    usize count,
    address output
) on cpu;

extern "C" void proof_bitwise_known_bits(
    u32 bw_code,
    ValueProofSource left,
    ValueProofSource right,
    u32 scalar,
    usize count,
    address output
) on cpu;

extern "C" void proof_observe_integer_binary(
    u32 op_code,
    ValueProofSource left,
    ValueProofSource right,
    ValueProofSource result,
    address result_proof,
    address facts_out
) on cpu;

extern "C" void proof_observe_integer_binary_op(
    address op_ptr,
    usize op_len,
    ValueProofSource left,
    ValueProofSource right,
    ValueProofSource result,
    address result_proof,
    address facts_out
) on cpu;
