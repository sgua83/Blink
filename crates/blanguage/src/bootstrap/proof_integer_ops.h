module bootstrap.proof_integer_ops;

import bootstrap.value_proof_capture;

struct TileNonzeroOption { u32 present; u32 value; };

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

extern "C" void proof_tile_sum(
    address input,
    address length_proof,
    address scalar_fields,
    usize scalar_stride,
    usize width,
    address nonzero_ctx,
    cfn<TileNonzeroOption, address, usize, u32> nonzero_fn,
    address output
) on cpu requires nonzero(nonzero_fn);

extern "C" u32 proof_numeric_intervals(
    u32 scalar,
    address pairs,
    usize count,
    address output
) on cpu;
