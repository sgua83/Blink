module bootstrap.native_import;
import bootstrap.bindings;

struct NativeImportInput {BindingBytes dll;BindingBytes name;BindingBytes runtime;};
struct NativeImportPlan {u64 slot_start;u64 slot_end;u64 member;u64 hint;u64 sections;u64 error;};
struct NativeImportBody {NativeImportInput input;NativeImportPlan plan;};
struct NativeImportMemberName {address bytes;u64 length;u64 slot_start;u64 slot_end;};
struct NativeImportView {
    NativeImportMemberName name;address sections;u64 count;BindingBytes module;BindingDefinition slot;
};
// The caller's empty slot is null. Stored keys borrow the same input as the original relocations.
extern "C" bool collect_import(address owner,BindingKey key) on cpu;
extern "C" void release_imports(address storage) on cpu;
// Successful receivers take the member name. The physical sections are borrowed only during the call.
extern "C" u64 build_members(address storage,BindingBytes runtime,address context,
    cfn<bool,address,NativeImportView> emit) on cpu requires nonzero(emit);
extern "C" void release_member(address bytes) on cpu;
extern "C" void encode_section(NativeImportInput input,NativeImportPlan plan,u64 section,u64 length,address output) on cpu;
