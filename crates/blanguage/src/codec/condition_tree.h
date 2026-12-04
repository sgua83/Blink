module codec.condition_tree;
import codec.value_format;
import codec.value_wire;

struct ConditionConstruction {
    cfn<ConditionFields,address,ConditionTag> fields;
    cfn<void,address,Bytes> text;
    cfn<void,address,address> constant;
};
extern "C" void copy_ast_condition(address source,address output,cfn<Condition,address> inspect,
    ConditionConstruction host) on cpu requires nonzero(inspect) requires nonzero(host.fields)
    requires nonzero(host.text) requires nonzero(host.constant);
extern "C" bool condition_from_expression(address source,address output,cfn<Expression,address> inspect,
    ConditionConstruction host) on cpu requires nonzero(inspect) requires nonzero(host.fields)
    requires nonzero(host.text);
extern "C" i32 compare_ast_conditions(address left,address right,cfn<Condition,address> inspect,
    cfn<i32,address,address> compare_constant) on cpu requires nonzero(inspect) requires nonzero(compare_constant);
