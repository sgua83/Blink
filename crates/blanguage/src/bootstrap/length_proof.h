module bootstrap.length_proof;

struct LengthProofInput {
    address origins;
    usize origin_count;
    address ranges;
    usize range_count;
};

struct LengthProofPath { address facts; address roots; };

extern "C" bool equal_length_proofs(LengthProofInput left,LengthProofInput right,address context,
    cfn<LengthProofPath,address> required) on cpu requires nonzero(required);
