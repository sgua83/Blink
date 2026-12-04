module bootstrap.ir_call_effects;
import codec.ir_dataflow;
import codec.type_layout;

struct DependencyText { address data; usize length; };

// In key order, each row borrows a unit's original name, body and effect flag.
struct EffectUnit { DependencyText name; Span code; Span roots; Span outputs; address flag; };
extern "C" void infer_call_effects(usize count,address cursor,cfn<EffectUnit,address> next,Host ir,u32 failures) on cpu
 requires nonzero(next) requires nonzero(ir.inspect);

// Failure lowering queries its current closed effects through the same original IR.
struct EffectRead {
 address known; Host ir;
 cfn<u32,address,DependencyText> contains;
};

// A lowering cursor owns the original node, not a second IR representation.
// Direct native dependencies and their single-owner transitive selection.
struct DependencyOwner { u32 present; DependencyText name; };
struct DependencyNode { Span first; Span second; address target; };
struct DependencyStage { Span body; Span project; Span identity; Span combine; };
struct DependencyUnit { Span body; DependencyText name; };
struct DependencyWork { u32 present; Span body; };
struct DependencyHost {
 address output;
 cfn<DependencyNode,address> ensures memory(read) inspect;
 cfn<void,address,address> add;
};
struct DependencySeedHost {
 address iterator; address units; address pending; DependencyOwner owner;
 cfn<address,address> next;
 cfn<DependencyUnit,address,address> ensures memory(read) lookup;
 cfn<void,address,Span> push;
};
struct DependencyClosureHost {
 address units; address required; address pending; DependencyOwner owner;
 cfn<DependencyNode,address> ensures memory(read) inspect;
 cfn<DependencyUnit,address,address> ensures memory(read) lookup;
 cfn<u32,address,address> insert;
 cfn<void,address,Span> push;
 cfn<DependencyWork,address> pop;
};
extern "C" void collect_dependencies(Span code,DependencyHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.add);
extern "C" void collect_program_dependencies(Span stages,
 cfn<DependencyStage,address> ensures memory(read) inspect,DependencyHost host) on cpu
 requires nonzero(inspect) requires nonzero(host.inspect) requires nonzero(host.add);
extern "C" void seed_dependencies(DependencySeedHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.lookup) requires nonzero(host.push);
extern "C" void expand_dependencies(DependencyClosureHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.lookup) requires nonzero(host.insert)
 requires nonzero(host.push) requires nonzero(host.pop);

bool effect_blocks(u32 kind) on cpu;
DependencyText effect_text(Span bytes) on cpu;
i32 compare_effect_name(DependencyText left,DependencyText right) on cpu;
bool effect_call(Node source,EffectRead host,u32 explicit_errors) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.contains);
bool effect_body(Span code,EffectRead host,u32 explicit_errors) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.contains);
