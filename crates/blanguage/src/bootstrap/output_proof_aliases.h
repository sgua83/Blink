module bootstrap.output_proof_aliases;

struct OutputAliasInput {
    address registers;
    usize width;
    address scalar_types;
    address origins;
    address ranges;
    usize range_count;
    address nonzero;
    usize nonzero_count;
    address domains;
    usize domain_count;
    address conditions;
    address bindings;
};
extern "C" address output_aliases(OutputAliasInput input) on cpu;

