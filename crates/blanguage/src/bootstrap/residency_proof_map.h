module bootstrap.residency_proof_map;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.residency_store;
import codec.value_wire;

struct ProofMapOps {
    u64 size;
    cfn<void,address,address> clone;
    cfn<void,address> drop;
    cfn<i32,address,address> compare;
    cfn<void,address,address> write;
    cfn<ReadStatus,address,address> read;
    cfn<void,address,address> normalize;
};

struct ProofMapRow {
    IdentityKey key;
    address value;
};

struct ResidencyOutputKind {
    u32 tag;
    u32 pad;
    u64 parameter;
};

struct ResidencyOutput {
    Rows function;
    ResidencyOutputKind kind;
    Rows fields;
    address arguments;
    OrderedTree bindings;
};

extern "C" void residency_name_drop(address name_ptr) on cpu;
extern "C" void residency_name_clone(address src_ptr, address dst_ptr) on cpu;
extern "C" void residency_name_from_bytes(address data, u64 len, address dst_ptr) on cpu;
extern "C" i32 residency_name_compare(address left_ptr, address right_ptr) on cpu;
extern "C" void residency_name_write(address name_ptr, address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus residency_name_read(Bytes input, inout u64 position, address dst_ptr) on cpu;

u64 proof_map_row_stride() on cpu;
extern "C" void proof_map_drop(address tree_ptr, cfn<void,address> drop_val) on cpu requires nonzero(drop_val);
extern "C" void proof_map_clone(address src_ptr, address dst_ptr, ProofMapOps ops) on cpu
    requires nonzero(ops.clone);
extern "C" i32 proof_map_compare(address left_ptr, address right_ptr, ProofMapOps ops) on cpu
    requires nonzero(ops.compare);
extern "C" address proof_map_get(address tree_ptr, address key_ptr) on cpu;
extern "C" void proof_map_insert_clone(address tree_ptr, address key_ptr, address val_src, ProofMapOps ops) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop);
extern "C" void proof_map_insert_move(address tree_ptr, address key_ptr, address val_src, ProofMapOps ops) on cpu
    requires nonzero(ops.drop);
extern "C" void proof_map_normalize(address normal, address tree_ptr, ProofMapOps ops) on cpu
    requires nonzero(ops.normalize);
extern "C" void proof_map_write(address tree_ptr, address output, ProofMapOps ops,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(ops.write) requires nonzero(append);
extern "C" ReadStatus proof_map_read(Bytes input, inout u64 position, address context, address tree_ptr,
    ProofMapOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.read);

extern "C" void residency_output_drop(address out_ptr, cfn<void,address> drop_shared_args,
    cfn<void,address> drop_proof) on cpu
    requires nonzero(drop_shared_args) requires nonzero(drop_proof);
extern "C" void residency_output_clone(address src_ptr, address dst_ptr,
    cfn<void,address,address> clone_shared_args, ProofMapOps proof_ops) on cpu
    requires nonzero(clone_shared_args) requires nonzero(proof_ops.clone);
extern "C" i32 residency_output_compare(address left_ptr, address right_ptr,
    cfn<address,address> shared_args_tree, ResidencyOutputOps output_ops, ProofMapOps proof_ops) on cpu
    requires nonzero(shared_args_tree) requires nonzero(output_ops.compare) requires nonzero(proof_ops.compare);
extern "C" void residency_output_normalize(address normal, address out_ptr,
    cfn<address,address> make_mut_shared_args, ResidencyOutputOps output_ops, ProofMapOps proof_ops) on cpu
    requires nonzero(make_mut_shared_args) requires nonzero(output_ops.drop)
    requires nonzero(output_ops.compare) requires nonzero(output_ops.normalize)
    requires nonzero(proof_ops.normalize);
extern "C" void residency_output_write(address out_ptr, address output,
    cfn<address,address> shared_args_tree, ResidencyOutputOps output_ops, ProofMapOps proof_ops,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(shared_args_tree) requires nonzero(output_ops.write)
    requires nonzero(proof_ops.write) requires nonzero(append);
extern "C" ReadStatus residency_output_read(Bytes input, inout u64 position, address context, address out_ptr,
    cfn<void,address,address> wrap_shared_args, cfn<void,address> drop_shared_args,
    ResidencyOutputOps output_ops, ProofMapOps proof_ops, inout u32 invalid_reference) on cpu
    requires nonzero(wrap_shared_args) requires nonzero(drop_shared_args)
    requires nonzero(output_ops.drop) requires nonzero(output_ops.compare) requires nonzero(output_ops.read)
    requires nonzero(proof_ops.drop) requires nonzero(proof_ops.read);
