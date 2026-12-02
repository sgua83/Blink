module bootstrap.source_bind;
import bootstrap.ast_storage;
import bootstrap.signatures;
import codec.number_text;
import bootstrap.generic_bindings;
import codec.value_format;

// The B traversal retains one cursor per active native frame.
// A shape request leaves the whole walk at the original World query.
struct BindingCursor {
    u64 offset;
    Slice arguments;
    u64 index;
    u32 mode;
    u32 stage;
};
struct BindingRequest { u32 kind; u64 reference; };
struct BindingSlot { BindingCursor cursor; u64 depth; };
struct BindingHost {
    cfn<void,address,u64> reserve;
    cfn<u32,address,TypeRef> check;
    cfn<void,address,u32> append_value;
    cfn<void,address,u64> begin_contracts;
    cfn<void,address,PredicateRef,u64> append_predicate;
    cfn<void,address,Text,u32,Optional<u32>,u32> construct;
    cfn<void,address,address> clone_actual;
    cfn<void,address,u32,u32,u32,Optional<u32>> wrap;
    cfn<BindingSlot,address> current;
    cfn<void,address,BindingCursor> save;
    cfn<void,address,BindingCursor> descend;
    cfn<void,address> append_child;
};
extern "C" BindingCursor type_start(StorageView storage,u64 offset) on cpu;
extern "C" BindingCursor arguments_start(Slice arguments) on cpu;
extern "C" BindingRequest bind_source(address context,StorageView storage,BindingView bindings,u32 resolved,BindingHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.check) requires nonzero(host.append_value)
    requires nonzero(host.begin_contracts) requires nonzero(host.append_predicate) requires nonzero(host.construct)
    requires nonzero(host.clone_actual) requires nonzero(host.wrap)
    requires nonzero(host.current) requires nonzero(host.save) requires nonzero(host.descend) requires nonzero(host.append_child);

// parameters is present only for a cfn signature. returned remains a runtime
// output name only in initialized/cleanup conditions, as in the source contract.

struct SourceContractHost {
    cfn<ConditionFields,address,ConditionTag> condition;
    cfn<PredicateFields,address,PredicateTag> predicate;
    cfn<void,address,address,u64> text;
    cfn<Interval,address> interval;
    cfn<void,address,u64> reserve;
    cfn<void,address,u32,u32> access;
};
extern "C" void predicate(SignatureNode source,BindingView bindings,Optional<u64> parameters,address target,SourceContractHost host) on cpu
    requires nonzero(host.condition) requires nonzero(host.predicate) requires nonzero(host.text)
    requires nonzero(host.interval) requires nonzero(host.reserve) requires nonzero(host.access);

extern "C" bool runtime_contract(SignatureNode source, BindingView bindings) on cpu;

// An unrecognized or unrepresentable name returns the maximum u64 index.
extern "C" u64 positional_index(address bytes,u64 length) on cpu;
