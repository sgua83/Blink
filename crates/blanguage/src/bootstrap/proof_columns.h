module bootstrap.proof_columns;
import bootstrap.ordered_tree;

struct ProofColumn { address rows; usize count; usize capacity; };
// The compiler borrows the original columns and keeps their ownership in this record.
struct ProofRecord {
    OrderedTree origins;
    OrderedTree conditions;
    ProofColumn ranges;
    ProofColumn nonzero;
    ProofColumn domains;
    ProofColumn views;
    ProofColumn addresses;
};

struct ProofRecordColumns {
    address origins;
    address conditions;
    address ranges;
    address nonzero;
    address domains;
    address views;
    address addresses;
};

ProofRecordColumns proof_record_columns(address proof) on cpu;
void initialize_proof_record(address proof) on cpu;

enum ProofColumnKind:u32 { Nonzero=0; Domains=1; };

extern "C" void proof_column_reserve(address owner, usize width, usize stride) on cpu requires nonzero(stride);
extern "C" address proof_column_tail(address owner, usize additional, usize stride) on cpu requires nonzero(stride);
extern "C" void proof_column_commit(address owner, usize additional) on cpu;
void proof_column_release_storage(address owner) on cpu;

extern "C" address proof_column_resize(address owner, ProofColumnKind kind, usize width) on cpu;
extern "C" void proof_column_push(address owner, address source, usize stride) on cpu requires nonzero(stride);
extern "C" void proof_column_copy(address source, address output, ProofColumnKind kind) on cpu;
extern "C" void proof_column_repeat(address output, ProofColumnKind kind, address source, usize width) on cpu;
extern "C" void proof_column_clear(address owner, ProofColumnKind kind) on cpu;

struct ProofOwnedRows {
    usize stride;
    cfn<void,address> empty;
    cfn<void,address,address> copy;
    cfn<void,address> drop;
};

struct ProofStorageRows { ProofOwnedRows views; ProofOwnedRows addresses; };

extern "C" void proof_owned_column_resize(address owner, usize width, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.empty) requires nonzero(rows.drop);
extern "C" void proof_owned_column_copy(address source, address output, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.copy);
void proof_owned_column_copy_row(address owner, usize component, address output, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.copy) requires nonzero(rows.empty);
void proof_owned_column_reset_row(address owner, usize component, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.empty) requires nonzero(rows.drop);
void proof_owned_column_replace_row(address owner, usize component, address output, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.copy) requires nonzero(rows.empty) requires nonzero(rows.drop);
void proof_owned_column_move_row(address owner, usize component, address output, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.empty) requires nonzero(rows.drop);
extern "C" void proof_owned_column_repeat(address output, address source, usize width, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.copy);
extern "C" void proof_owned_column_clear(address owner, ProofOwnedRows rows) on cpu
    requires nonzero(rows.stride) requires nonzero(rows.empty) requires nonzero(rows.drop);
