module codec.condition_tree;
import codec.value_wire;

// Pure B heap-owned OutputCondition tree. Only Constant leaf nodes hold an
// opaque Rust OutputConstant pointer, managed via explicit constant callbacks.
struct Condition { u32 kind; u32 literal; Bytes name; address a; address b; address constant; };

extern "C" address make_bool_condition(u32 value) on cpu;
extern "C" address make_static_u32_condition(u32 value) on cpu;
extern "C" address make_text_condition(u32 kind, Bytes text) on cpu;
extern "C" address make_member_condition(address base, Bytes field) on cpu;
extern "C" address make_unary_condition(Bytes op, address child) on cpu;
extern "C" address make_binary_condition(Bytes op, address left, address right) on cpu;
extern "C" address make_constant_condition(address constant) on cpu;

extern "C" Condition inspect_condition(address node) on cpu;
extern "C" void set_condition_child(address parent, u32 slot, address child) on cpu;
extern "C" void set_condition_text(address node, Bytes text) on cpu;
extern "C" void rename_condition_prefix(address node, Bytes prefix, u64 end) on cpu;
extern "C" void replace_plain_condition_slot(address slot, address next) on cpu;

extern "C" void drop_condition_tree(address root, cfn<void,address> drop_constant) on cpu
    requires nonzero(drop_constant);
extern "C" void drop_plain_condition_tree(address root) on cpu;
extern "C" address clone_condition_tree(address root, cfn<address,address> clone_constant) on cpu
    requires nonzero(clone_constant);
extern "C" i32 compare_condition_trees(address left, address right,
    cfn<i32,address,address> compare_constant) on cpu requires nonzero(compare_constant);
extern "C" bool valid_utf8(Bytes text) on cpu;
