module blink.windows.gpu_dependencies;
import blink.windows.native_rows;
import blink.windows.vulkan_fence;

struct SubmissionEntry { u64 sequence; address source; address fence; address state; };
struct SubmissionDependencies { SubmissionEntry first; Rows rows; };
struct SubmissionState { SubmissionDependencies dependencies; u32 pending; };
enum SubmissionObserve : u32 { Poll = 0; Wait = 1; Recorded = 2; };
struct SubmissionObservation { i32 status; u32 known; u32 waited; };
struct SubmissionHost {
    cfn<i32,address> wait;
    cfn<FenceObservation,address> poll;
    cfn<u32,address> queue_lost;
    cfn<void,address> release;
    cfn<void,address> release_resources;
};

// An attached source owns one strong reference until its entry is removed.
extern "C" void insert_submission_dependency(address owner, SubmissionEntry entry, u32 owned,
    cfn<void,address> retain, cfn<void,address> release)
    on cpu requires nonzero(retain) requires nonzero(release);
extern "C" SubmissionObservation observe_submission(SubmissionEntry entry, SubmissionObserve mode, SubmissionHost host)
    on cpu requires nonzero(host.wait) requires nonzero(host.poll) requires nonzero(host.queue_lost)
    requires nonzero(host.release) requires nonzero(host.release_resources);
extern "C" SubmissionObservation observe_submission_dependencies(address owner, SubmissionObserve mode, SubmissionHost host)
    on cpu requires nonzero(host.wait) requires nonzero(host.poll) requires nonzero(host.queue_lost)
    requires nonzero(host.release) requires nonzero(host.release_resources);
extern "C" SubmissionObservation prepare_submission_dependencies(address owner, SubmissionHost host)
    on cpu requires nonzero(host.wait) requires nonzero(host.poll) requires nonzero(host.queue_lost)
    requires nonzero(host.release) requires nonzero(host.release_resources);extern "C" void drop_submission_dependencies(address owner, cfn<void,address> release)
    on cpu requires nonzero(release);

// A submitted point owns its dependency graph until the first terminal publication.
// The owner retains stable source, fence and state addresses until each reference ends.
extern "C" void attach_submission_dependencies(address state, address owner) on cpu;
extern "C" void finish_submission(SubmissionEntry entry, u32 queue_lost,
    cfn<void,address> release, cfn<void,address> release_resources)
    on cpu requires nonzero(release) requires nonzero(release_resources);
