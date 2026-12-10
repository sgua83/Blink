module bootstrap.generic_specialize;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.instance_domain;
import bootstrap.names;
import bootstrap.generic_match;

extern "C" SpecializeCursor specialize_start(SignatureNode function,u64 actual_count,Optional<u64> explicit_count) on cpu;
extern "C" Need specialize_step(address root,address state,Host host,address context) on cpu
    requires nonzero(host.actual) requires nonzero(host.explicit_argument) requires nonzero(host.push_type);
