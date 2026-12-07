module bootstrap.output_proof_aliases;

struct OutputAliasInput {
    address registers;
    usize width;
    address scalar_types;
    address proof;
    address bindings;
};
extern "C" address output_aliases(OutputAliasInput input) on cpu;

