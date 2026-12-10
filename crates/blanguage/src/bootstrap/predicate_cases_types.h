module bootstrap.predicate_cases_types;

import bootstrap.scalar_fold;
import bootstrap.fact_key;
import bootstrap.proof_range_storage;

struct ComparisonSource { address identity; address domains; };
struct ComparisonRanges { ComparisonSource source; RangeRecords ranges; };
struct ComparisonOperands { ComparisonRanges left; ComparisonRanges right; address scalar; u32 same; };
struct ComparisonCases { address no; address yes; };
struct IdentityRecords { address records; usize count; };
struct CallComparisonInput {
    address identity;
    IdentityRecords origins;
    address domains;
    RangeRecords ranges;
};
struct IndexConditionInput { address operand; address domains; RangeRecords ranges; u32 nonzero; };
struct ArithmeticIndexSide {
    address domains;
    address identity;
    IdentityRecords origins;
    ProofComponentInput component;
    u32 scalar;
    u32 nonzero;
};
struct ComparisonDomain { u32 present; u32 common; address original; };

address physical_key(address value) on cpu;
address domain_field(address domain, u64 offset) on cpu;
address identity_at(IdentityRecords identities, usize at) on cpu;
bool same_origin(IdentityRecords left, IdentityRecords right) on cpu;
bool origins_contain(IdentityRecords origins, address target) on cpu;
void write_domain_identity(address out, DomainKind kind, address id) on cpu;
void write_domain_pair(address out, DomainKind kind, address first, address second, u32 distance) on cpu;
bool project_domain_key(address domain, u32 strict, address out) on cpu;
