module bootstrap.view_liveness_expression;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.view_liveness_store;

struct Host {
    cfn<Optional<SignatureNode>,address,Bytes> resolve;
    cfn<Optional<u32>,address,ExprRef> literal;
};
struct Analysis { address query; address state; };

u64 item(StorageView storage,Slice values,u64 index) on cpu;
Bytes text(StorageView storage,Text value) on cpu;

address location(cfn<Optional<u32>,address,ExprRef> literal,address query,StorageView storage,ExprRef expr) on cpu
    requires nonzero(literal);
void point(Analysis context,Span span,address before,address after) on cpu;
address expression(Host host,Analysis context,StorageView storage,ExprRef expr,address after,address outputs) on cpu
    requires nonzero(host.resolve) requires nonzero(host.literal);
address address_use(Host host,Analysis context,StorageView storage,ExprRef expr,address after,address outputs) on cpu
    requires nonzero(host.resolve) requires nonzero(host.literal);
