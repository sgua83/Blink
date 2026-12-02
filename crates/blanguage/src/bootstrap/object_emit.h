module bootstrap.object_emit;
import bootstrap.bindings;
import bootstrap.unwind;

struct NativeFunctionPlan {
    u32 text_flags;
    u32 unwind_flags;
    usize pdata;
    usize xdata;
    RuntimeFunctionFields fields;
};
extern "C" NativeFunctionPlan function_sections(usize text,u32 end,u32 unwind,address record) on cpu;

enum HelperKind:u32 { Print=0; Thunk=1; };
enum HelperTarget:u32 { Section=0; Import=1; };
struct HelperInput {
    HelperKind kind; u32 scalar; usize section; BindingKey symbol;BindingBytes prefix;BindingBytes runtime;
};
struct HelperStorage { address code;address unwind;address record; };
struct HelperPatch {
    usize offset;u32 relocation;HelperTarget target;u32 tail;usize section;
    BindingBytes dll;BindingBytes name;
};
struct HelperHost {
    cfn<HelperStorage,address,u32,u32> reserve;
    cfn<void,address,HelperPatch> patch;
};
struct HelperShape {u32 code;u32 unwind;u32 local;NativeFunctionPlan sections;};

struct NativeObjectBody { usize section; usize frame; u32 stack_bytes; u32 end; u32 ready; };
struct NativeObjectAssembly { usize first_factory_frame; u32 stack_bytes; u32 ready; };
struct NativeObjectBodyHost {
    cfn<void,address,address,HelperShape> startup;
    cfn<NativeObjectBody,address,u32> inspect;
    cfn<void,address,u32,address,NativeFunctionPlan> emit;
    cfn<void,address,usize,u16,usize> factory;
};
extern "C" NativeObjectAssembly assemble_native_object(address context, usize functions, usize factories,
    u32 application, address helper_output, HelperHost helper, NativeObjectBodyHost host) on cpu
    requires nonzero(helper.reserve) requires nonzero(helper.patch)
    requires nonzero(host.startup) requires nonzero(host.inspect) requires nonzero(host.emit)
    requires nonzero(host.factory);

enum NativeTargetKind:u32 { Print=0; External=1; Function=2; };
enum NativeTargetBinding:u32 { Missing=0; Local=1; Import=2; };
struct NativeObjectPlace { usize section; NativeTargetBinding binding; };
struct NativeObjectImage { usize section; usize fields; usize frame; usize calls; address code; };
struct NativeObjectCall { usize offset; bool direct; };
struct NativeObjectField { usize offset; address target; BindingKey key; NativeTargetKind kind; };
struct NativeObjectFixupHost {
    cfn<NativeObjectImage,address,usize> image;
    cfn<NativeObjectField,address,usize,usize> field;
    cfn<NativeObjectCall,address,usize,usize> call_site;
    cfn<void,address,usize,usize,bool> record_call;
    HelperHost helper;
    cfn<void,address,address,address,HelperShape> publish;
    cfn<NativeObjectPlace,address,address> function;
    cfn<void,address,usize,usize,u16,usize> section;
    cfn<void,address,usize,usize,u16,address> symbol;
};
extern "C" address bind_native_object_fixups(address context, usize images, usize section, address helper_output,
    BindingBytes prefix, BindingBytes runtime,
    NativeObjectFixupHost host) on cpu
    requires nonzero(host.image) requires nonzero(host.field)
    requires nonzero(host.call_site) requires nonzero(host.record_call)
    requires nonzero(host.helper.reserve) requires nonzero(host.helper.patch)
    requires nonzero(host.publish) requires nonzero(host.function)
    requires nonzero(host.section) requires nonzero(host.symbol);
