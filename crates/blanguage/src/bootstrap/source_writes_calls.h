module bootstrap.source_writes_calls;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.c_function;
import bootstrap.names;
import bootstrap.condition_evaluation;
import bootstrap.source_call;
import bootstrap.generic_bindings;
import bootstrap.numeric_literal;
import bootstrap.source_writes_core;

enum CallAction:u32 {
    Finish=0; Local=1; Target=2; BadSignature=3; Instance=4;
    ReadOnly=5; Contents=6; Position=7; External=8; Visit=9;
    LengthProblem=10; Factory=11; FactoryEffects=12; Generator=13; ReadPlace=14;
};
struct IndirectSignature { address function; u64 parameters; u32 typed; u32 writes_memory; };
struct EffectCallHost {
    address context;
    cfn<u32,address,NameBytes> declared_type;
    cfn<EffectResolution,address,NameBytes,address> function;
    BindingView bindings;
    cfn<Access,address,u64> ensures memory(read) parameter;
    EffectBindingTable locals;
    ExpressionBindings uses;
    address current;
    cfn<u32,address,NameBytes> ensures memory(read) empty_extent;
};
enum WriteCallForm:u32 { Named=0; Specialized=1; Cooperative=2; Indirect=3; };
struct WriteCallSource {
    WriteCallForm form;
    bootstrap.ast_storage::Text text;
    Optional<Slice> types;
    Slice arguments;
    ExprRef callee;
};
struct CallCursor {
    u64 index; u64 parameter; u32 phase; u32 signature; Access default_access;
    SignatureNode declaration;
    WriteCallSource syntax;
    u32 instantiated;
    u32 read_only;
};
struct CallStep {
    CallAction action;
    ExprRef value;
    NameBytes name;
    Span span;
    Literal literal;
    Optional<Slice> types;
    Slice arguments;
    Access access;
    u32 contents;
    u32 local;
};
extern "C" u32 impl_can_close_factory_effect(SignatureNode declaration) on cpu;
extern "C" CallCursor impl_start_call(SignatureNode source) on cpu;
extern "C" CallStep impl_call_step(SignatureNode source,inout CallCursor cursor,u32 previous,
    IndirectSignature signature, EffectCallHost host) on cpu
    requires nonzero(host.declared_type) requires nonzero(host.function)
    requires nonzero(host.parameter) requires nonzero(host.uses.mutable_name) requires nonzero(host.empty_extent);
