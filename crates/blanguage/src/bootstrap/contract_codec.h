module bootstrap.contract_codec;
import codec.value_wire;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import codec.scalar_ranges;

enum ContractElementFactsKind : u32 {
    Unknown=0; Known=1; Cleanup=2; Common=3; Selected=4; Input=5;
};
// Shared with the C-layout Returned enum used by semantic checking.
struct ContractReturned { u32 tag; address payload; };
extern "C" void numeric_write_identity_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_identity_key(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_operand_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_operand_key(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_selection_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_selection_key(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_integer_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_integer_key(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_expression_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_expression_key(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_comparison_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_comparison_key(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_floating_form_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_floating_form_key(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_floating_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_floating_key(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_predicate_key(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_predicate_key(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_domain(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_domain(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_fact(address source,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_fact(Bytes input,inout u64 position,address output) on cpu;
extern "C" void numeric_write_ranges(address intervals,u64 count,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus numeric_read_ranges(Bytes input,inout u64 position,address output) on cpu;
// Temporary input descriptions used by the ordinary public contract encoder.
extern "C" void start_contract_normalizer(address owner) on cpu;
extern "C" void drop_contract_normalizer(address owner) on cpu;
extern "C" void describe_contract_scalar(address owner,u64 register,address scalar) on cpu;
extern "C" void describe_contract_input(address owner,u64 root,u64 length) on cpu;
extern "C" void describe_contract_length(address owner,address root,address length) on cpu;
extern "C" address described_contract_integer(address owner,address identity,address unsigned32) on cpu;
extern "C" u32 described_contract_boolean(address owner,address identity) on cpu;
extern "C" address described_contract_length(address owner,address identity) on cpu;
struct PublicInitializationSpan { address data; usize count; usize stride; };
struct PublicInitializationFields { address origin; address borrow; address condition; };
struct PublicInitializationHost {
    cfn<PublicInitializationFields,address> project;
    cfn<void,address,address> origin;
    cfn<void,address,address> borrow;
    cfn<void,address,address> condition;
};
extern "C" void normalize_public_initialization(PublicInitializationSpan values,address normal,
    PublicInitializationHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.origin)
    requires nonzero(host.borrow) requires nonzero(host.condition);
extern "C" void write_origin_list(address list,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" ReadStatus read_origin_list(Bytes input,inout u64 position,address list) on cpu;
extern "C" void write_origin_rows(address rows,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" ReadStatus read_origin_rows(Bytes input,inout u64 position,address rows) on cpu;
