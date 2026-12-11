module bootstrap.ir_call_effects;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_dataflow;

struct DependencyText { address data; usize length; };

// In key order, each row borrows a unit's original name, body and effect flag.
struct EffectUnit { DependencyText name; Span code; Span roots; Span outputs; address flag; };
extern "C" void infer_call_effects(address units, usize count, Host ir, u32 failures) on cpu
    requires nonzero(ir.inspect);

// Direct dependency discovery borrows the same original IR as call effects.
struct DependencyUnit { Span body; DependencyText name; };

extern "C" void collect_dependencies(Span code, address output, Host ir,
    cfn<u32, address, DependencyText> add) on cpu
    requires nonzero(ir.inspect) requires nonzero(add);
extern "C" void collect_program_dependencies(Span stages, address output, Host ir,
    cfn<u32, address, DependencyText> add) on cpu
    requires nonzero(ir.inspect) requires nonzero(add);

extern "C" void close_dependencies(address roots, usize count, address units, address required,
    DependencyText owner, Host ir,
    cfn<DependencyUnit, address, DependencyText> ensures memory(read) lookup,
    cfn<u32, address, DependencyText> insert) on cpu
    requires nonzero(ir.inspect) requires nonzero(lookup) requires nonzero(insert);

bool effect_blocks(u32 kind) on cpu;
DependencyText effect_text(Span bytes) on cpu;
i32 compare_effect_name(DependencyText left,DependencyText right) on cpu;
bool effect_call(Node source,address known,Host ir,cfn<u32,address,DependencyText> contains,u32 explicit_errors) on cpu
 requires nonzero(ir.inspect) requires nonzero(contains);
bool effect_body(Span code,address known,Host ir,cfn<u32,address,DependencyText> contains,u32 explicit_errors) on cpu
 requires nonzero(ir.inspect) requires nonzero(contains);

