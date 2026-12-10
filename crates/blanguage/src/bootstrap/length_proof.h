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
extern "C" bool equal_length_proof_records(address left_proof,address right_proof,address context,
    cfn<LengthProofPath,address> required) on cpu requires nonzero(required);
extern "C" void build_equality_roots(address facts,address roots) on cpu;
