module bootstrap.proof_integer_ops;

import bootstrap.value_proof_capture;

extern "C" bool proof_same_component(
    ValueProofSource left,
    usize left_index,
    ValueProofSource right,
    usize right_index
) on cpu;

extern "C" bool proof_component_nonzero(
    ValueProofSource value,
    usize component
) on cpu;

extern "C" void proof_integer_arithmetic(
    u32 op_code,
    address op_ptr,
    usize op_len,
    ValueProofSource left,
    ValueProofSource right,
    usize count,
    address origins_out,
    address output
) on cpu;

extern "C" void proof_tile_sum_integer(
    address input,
    usize component,
    u32 scalar,
    u32 minimum,
    u32 maximum,
    u32 has_nonzero,
    u32 nonzero,
    address output
) on cpu;

extern "C" u32 proof_numeric_intervals(
    u32 scalar,
    address pairs,
    usize count,
    address output
) on cpu;
