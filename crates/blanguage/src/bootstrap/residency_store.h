module bootstrap.residency_store;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.condition_evaluation;
import bootstrap.residency_input_store;
import codec.value_wire;

enum ResidencyOriginTag:u32 { Cpu=0; Gpu=1; Input=2; Output=3; TaskTransfer=4; };

struct ResidencyPrefix {
    address residency;
    u64 fields;
};

struct ResidencyOutputOps {
    u64 size;
    cfn<void,address,address> clone;
    cfn<void,address> drop;
    cfn<i32,address,address> compare;
    cfn<void,address,address> write;
    cfn<ReadStatus,address,address> read;
    cfn<void,address,address> normalize;
};

struct ResidencyOriginsNode {
    u32 tag;
    u32 pad;
    OrderedTree origins;
};

struct ResidencySelectedNode {
    u32 tag;
    u32 pad;
    EvaluatedCondition when;
    address yes;
    address no;
};

struct ResidencyOriginPayload {
    u32 tag;
    u32 pad;
    ResidencyInput input;
    address output;
};

struct ResidencyArgumentPayload {
    ResidencyInput key;
    address value;
};

u64 origin_row_stride() on cpu;
u64 argument_row_stride() on cpu;

extern "C" address residency_unknown() on cpu;
extern "C" address residency_concrete(ResidencyOriginTag tag) on cpu;
extern "C" address residency_from_input(address input) on cpu;
extern "C" address residency_from_output(address output_src, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.clone);
extern "C" address residency_make_selected(address when_cond, address yes, address no) on cpu;
extern "C" void residency_drop(address root, cfn<void,address> drop_output) on cpu
    requires nonzero(drop_output);
extern "C" address residency_clone(address root, u64 out_size, cfn<void,address,address> clone_output,
    cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(clone_output) requires nonzero(cmp_output);
extern "C" i32 residency_compare(address left, address right, cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(cmp_output);
extern "C" void residency_extend_origins(address dst_node, address src_node, u64 out_size,
    cfn<void,address,address> clone_output, cfn<i32,address,address> cmp_output) on cpu
    requires nonzero(clone_output) requires nonzero(cmp_output);
extern "C" void residency_insert_concrete_origin(address origins_tree, ResidencyOriginTag tag, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare);
extern "C" void residency_insert_input_origin(address origins_tree, address input, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare);
extern "C" u32 residency_is_unbound(address root) on cpu;
extern "C" void residency_write(address root, address output, ResidencyOutputOps ops,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(ops.write) requires nonzero(append);
extern "C" ReadStatus residency_read(Bytes input, inout u64 position, address context, inout address output,
    ResidencyOutputOps ops, inout u32 invalid_reference) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(ops.read);
extern "C" void residency_normalize(address normal, inout address root, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(ops.normalize);

extern "C" void residency_arguments_drop(address tree_ptr, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop);
extern "C" void residency_arguments_clone(address source_ptr, address output_ptr, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare);
extern "C" i32 residency_arguments_compare(address left_ptr, address right_ptr, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.compare);
extern "C" void residency_arguments_insert(address tree_ptr, address input, address residency_owned, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop);
extern "C" address residency_arguments_get(address tree_ptr, address input) on cpu;
extern "C" ResidencyPrefix residency_arguments_find_prefix(address tree_ptr, address input) on cpu;
extern "C" void residency_arguments_write(address tree_ptr, address output, ResidencyOutputOps ops,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(ops.write) requires nonzero(append);
extern "C" ReadStatus residency_arguments_read(Bytes input, inout u64 position, address context, address tree_ptr,
    ResidencyOutputOps ops, inout u32 invalid_reference) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(ops.read);
extern "C" void residency_arguments_normalize(address normal, address tree_ptr, ResidencyOutputOps ops) on cpu
    requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(ops.normalize);
