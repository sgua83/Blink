module bootstrap.predicate_cases_domains;

import bootstrap.predicate_cases_types;

void impl_index_domains_below(address domains, address output, u32 strict) on cpu;
void impl_arithmetic_index_domains(ArithmeticIndexSide left, ArithmeticIndexSide right,
    address output, u32 operation) on cpu;
u32 impl_proof_length_relation(IdentityRecords index_origins, address index_domains,
    IdentityRecords length_origins, address length_domains, u32 strict) on cpu;
