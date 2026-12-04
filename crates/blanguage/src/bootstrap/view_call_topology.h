module bootstrap.view_call_topology;

struct CallRange { usize first; usize end; };
struct CallGraph { address rows; address callees; usize count; };
struct CallWork { address states; address visits; address active; };

struct CallReader { usize caller; usize site; };
struct CallComponent { usize group; u64 recursive; };
extern "C" void index_call_readers(CallGraph graph, address sites, address ranges, address readers) on cpu;
struct ViewDependency { usize producer; usize consumer; };
struct CallPlan { usize groups; usize edges; };
extern "C" CallPlan plan_call_components(CallGraph graph, CallWork work, address components, address dependencies) on cpu;
