module bootstrap.proof_origins;
import codec.value_wire;

bool origin_list_contains(address list,address identity) on cpu;
address origin_list_entry(address list,usize index) on cpu;
extern "C" void origin_list_insert(address list,usize index,address identity) on cpu;
extern "C" void origin_list_append(address list,address records,usize count) on cpu;
extern "C" void origin_list_copy(address original,address output) on cpu;
extern "C" void origin_list_promote(address list,address identity) on cpu;
extern "C" void origin_list_keep_common(address list,address other) on cpu;
extern "C" void origin_list_truncate(address list,usize length) on cpu;

extern "C" void origin_rows_push(address rows,address list) on cpu;
extern "C" void origin_rows_resize(address rows,usize length) on cpu;
address origin_row(address rows,usize index) on cpu;
enum RegisterOriginOrder:u32 { Preserve=0; Primary=1; Missing=2; };
extern "C" void origin_rows_bind_registers(address rows,address registers,usize width,usize register_count,
                                            RegisterOriginOrder order) on cpu;
extern "C" void origin_rows_copy(address original,address output) on cpu;
extern "C" void origin_rows_replace_field(address output,usize index,address original,usize source) on cpu;
extern "C" void origin_rows_move_field(address output,usize index,address original,usize source) on cpu;
extern "C" void origin_rows_merge_first(address output,address original) on cpu;
extern "C" void origin_rows_clear(address rows) on cpu;

extern "C" void write_origin_list(address list,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);

extern "C" ReadStatus read_origin_list(Bytes input,inout u64 position,address list) on cpu;

extern "C" void write_origin_rows(address rows,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);

extern "C" ReadStatus read_origin_rows(Bytes input,inout u64 position,address rows) on cpu;

enum ProofAddressPriority:u32 { Bound=0; Original=1; };
enum ProofAddressSource:u32 { Bound=0; Original=1; };
struct ProofAddressHost {
    cfn<address,address,usize> original;
    cfn<address,address,address> bound;
    cfn<void,address,usize,address,ProofAddressSource> write;
};
extern "C" void select_proof_addresses(address rows, usize addresses, ProofAddressPriority priority,
    address context, ProofAddressHost host) on cpu
    requires nonzero(host.original) requires nonzero(host.bound) requires nonzero(host.write);
