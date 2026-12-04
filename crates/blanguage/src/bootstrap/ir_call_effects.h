module bootstrap.ir_call_effects;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;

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

// Direct dependency discovery borrows the same original IR as call effects.
struct DependencyOwner { u32 present; DependencyText name; };
struct DependencyUnit { Span body; DependencyText name; };
struct DependencyVisit {
 address output;
 Host ir;
 cfn<void,address,DependencyText> add;
};

extern "C" void collect_dependencies(Span code,DependencyVisit visit) on cpu
 requires nonzero(visit.ir.inspect) requires nonzero(visit.add);
extern "C" void collect_program_dependencies(Span stages,DependencyVisit visit) on cpu
 requires nonzero(visit.ir.inspect) requires nonzero(visit.add);

struct DependencySeedHost {
 address iterator;
 address units;
 DependencyOwner owner;
 cfn<DependencyText,address> next;
 cfn<DependencyUnit,address,DependencyText> ensures memory(read) lookup;
};
struct DependencyClosureHost {
 address units;
 address required;
 DependencyOwner owner;
 Host ir;
 cfn<DependencyUnit,address,DependencyText> ensures memory(read) lookup;
 cfn<u32,address,DependencyText> insert;
};

extern "C" ReadList seed_dependencies(DependencySeedHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.lookup);
extern "C" void expand_dependencies(inout ReadList pending,DependencyClosureHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.lookup) requires nonzero(host.insert);
extern "C" void release_dependencies(address data,usize capacity) on cpu;

bool effect_blocks(u32 kind) on cpu;
DependencyText effect_text(Span bytes) on cpu;
i32 compare_effect_name(DependencyText left,DependencyText right) on cpu;
bool effect_call(Node source,EffectRead host,u32 explicit_errors) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.contains);
bool effect_body(Span code,EffectRead host,u32 explicit_errors) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.contains);
