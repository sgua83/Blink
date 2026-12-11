module bootstrap.residency_algebra;
import bootstrap.residency_store;

extern "C" address build_residency_conditional(address when, address yes, address no,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible);

extern "C" void join_residency_into(inout address left, address right,
    ResidencyOutputOps ops, cfn<u32,address> possible) on cpu
    requires nonzero(ops.clone) requires nonzero(ops.drop) requires nonzero(ops.compare) requires nonzero(possible);
