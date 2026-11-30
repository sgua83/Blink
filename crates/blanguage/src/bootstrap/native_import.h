module bootstrap.native_import;
import bootstrap.bindings;

struct NativeImportInput {BindingBytes dll;BindingBytes name;BindingBytes runtime;};
struct NativeImportPlan {u64 slot_start;u64 slot_end;u64 member;u64 hint;u64 sections;u64 error;};
struct NativeImportBody {NativeImportInput input;NativeImportPlan plan;};
struct NativeImportMemberName {address bytes;u64 length;u64 slot_start;u64 slot_end;u64 error;};
extern "C" NativeImportMemberName build_member(NativeImportInput input,address context,
    cfn<void,address,address,u64,BindingBytes,BindingDefinition> emit) on cpu requires nonzero(emit);
extern "C" void release_member(address bytes) on cpu;
extern "C" void encode_section(NativeImportInput input,NativeImportPlan plan,u64 section,u64 length,address output) on cpu;
