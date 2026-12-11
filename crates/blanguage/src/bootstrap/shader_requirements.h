module bootstrap.shader_requirements;
import codec.ir_dataflow;
import codec.type_layout;

// Ordinary stages borrow their full code in the first span. Prepared collectives
// borrow the invariant, identity, project, and combine spans in emission order.
struct ShaderInstructions { array<Span,4> parts; };

// The bits select the stored low word and, for a wide value, the stored high word.
struct ShaderSubgroups {
 SubgroupFlags capabilities; u32 builtins; u32 maximal_reconvergence;
};
struct ShaderCodeRequirements {
 ShaderSubgroups subgroups; u32 atomic64; u32 float_preserve;
};
extern "C" ShaderCodeRequirements shader_code_requirements(
 Node operation,ShaderInstructions code,Span registers,u32 requested,bool subgroups,Host host) on cpu
 requires nonzero(host.inspect);

struct ShaderRayQueries { Span rows; u32 position_fetch; };
extern "C" ShaderRayQueries shader_ray_queries(RayCode code,Host source) on cpu
 requires nonzero(source.inspect);
extern "C" void release_ray_queries(address rows) on cpu;

extern "C" ExecutionBuffers program_requirements(
 Span stages,Span buffers,Span uniforms,u32 requested,u32 query,
 Host registers,cfn<void,address,address,cfn<void,address,u32>> locals,
 address out_requirements) on cpu
 requires nonzero(registers.inspect) requires nonzero(locals);


// The original program's buffers and type storage are borrowed synchronously.
extern "C" u32 shader_pages_fit(Span buffers,u32 bytes,Host host) on cpu requires nonzero(host.inspect);
