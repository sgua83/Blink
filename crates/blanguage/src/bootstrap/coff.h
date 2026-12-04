module bootstrap.coff;
import bootstrap.bindings;
import bootstrap.coff_format;

struct BindingDefinition {BindingBytes name;u64 section;u64 value;u64 function;};
struct CoffSource {
    BindingBytes name;address sections;u64 section_count;u64 bound_count;u64 definition_count;
    cfn<CoffSection,address> next_section;
    cfn<BindingDefinition,address> next_definition;
    cfn<BindingRelocation,address,u64> read_relocation;
};
struct CoffWork {
    address context;
    cfn<void,address,CoffPlan> consume;
    address imports;
};
extern "C" u32 with_output(CoffSource source,CoffWork work) on cpu
    requires nonzero(source.next_definition) requires nonzero(work.consume);
