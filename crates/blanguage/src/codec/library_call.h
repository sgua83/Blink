module codec.library_call;

struct LibraryText { address data; usize length; };
struct LibraryBuffer { address data; u32 count; };
struct LibraryShape { usize buffers; usize uniforms; };
struct LibraryBinding {
    address layout; LibraryText name; u32 bytes; u32 stride; u32 reads; u32 writes;
};
struct LibraryUniform { address layout; LibraryText name; usize components; u32 bytes; };
struct LibraryResult { address native; address host; };
struct LibrarySpan { address data; usize count; };
struct LibraryInvocation {
    address state;
    cfn<LibraryBinding,address,usize> binding;
    cfn<void,address,usize,usize,address,address> copy;
};
struct LibraryInputs { LibrarySpan buffers; LibrarySpan values; LibrarySpan outputs; };
struct LibraryHost {
    cfn<LibraryShape,address> shape;
    cfn<LibraryBinding,address,usize> binding;
    cfn<LibraryUniform,address,usize> uniform;
    cfn<void,address,address,address> decode;
    cfn<void,address,usize,usize,address,address> copy;
    cfn<address,LibraryInvocation,address,LibraryInputs> execute;
    cfn<address,u32,address,address,usize,address> open;
    cfn<void,address> drop;
    cfn<i32,address,address,usize> report;
};

extern "C" i32 create_library(u32 backend,address cpu,address gpu,address factories,usize factory_count,
    address output,address message,usize capacity,LibraryHost host) on cpu
    requires nonzero(host.open) requires nonzero(host.report);
extern "C" void destroy_library(address loaded,LibraryHost host) on cpu requires nonzero(host.drop);
extern "C" LibraryResult run_library_values(address loaded,address buffers,usize count,address values,
    usize value_count,LibraryHost host) on cpu requires nonzero(host.shape) requires nonzero(host.binding)
    requires nonzero(host.copy) requires nonzero(host.execute);
extern "C" i32 run_library_packed(address loaded,address buffers,address uniforms,address message,usize capacity,
    LibraryHost host) on cpu requires nonzero(host.shape) requires nonzero(host.binding)
    requires nonzero(host.uniform) requires nonzero(host.decode) requires nonzero(host.copy)
    requires nonzero(host.execute) requires nonzero(host.report);
extern "C" void read_library_page(LibraryInvocation invocation,usize index,usize start,address target,usize bytes) on cpu
    requires nonzero(invocation.binding) requires nonzero(invocation.copy);
struct LibraryStorage { address words; address error; };
extern "C" address prepare_library_inputs(LibraryInvocation invocation,address context,
    cfn<LibraryStorage,address,usize,u32> allocate) on cpu
    requires nonzero(invocation.binding) requires nonzero(invocation.copy) requires nonzero(allocate);
extern "C" void publish_library_outputs(LibraryInvocation invocation,address context,u32 compact,
    cfn<address,address,usize> data) on cpu
    requires nonzero(invocation.binding) requires nonzero(invocation.copy) requires nonzero(data);

extern "C" i32 library_status(LibraryText value,address output,usize capacity,i32 code) on cpu;
