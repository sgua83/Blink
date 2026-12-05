module bootstrap.view_liveness;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.view_liveness_store;
import bootstrap.view_liveness_expression;

extern "C" address run(SignatureNode function,Host host,address query) on cpu
    requires nonzero(host.resolve) requires nonzero(host.literal);
