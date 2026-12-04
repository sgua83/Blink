module blink.windows.gpu_dependencies;
import blink.windows.native_rows;

struct SubmissionEntry { u64 sequence; address source; };
struct SubmissionDependencies { SubmissionEntry first; Rows rows; };
enum DependencyObservation : u32 { Waiting = 0; Complete = 1; Failed = 2; };

// An attached source owns one strong reference until its entry is removed.
extern "C" void insert_submission_dependency(address owner, SubmissionEntry entry, u32 owned,
    cfn<void,address> retain, cfn<void,address> release)
    on cpu requires nonzero(retain) requires nonzero(release);
extern "C" DependencyObservation observe_submission_dependencies(address owner, address context,
    cfn<DependencyObservation,address,address,u32> observe) on cpu requires nonzero(observe);
extern "C" DependencyObservation prepare_submission_dependencies(address owner, address context,
    cfn<DependencyObservation,address,address,u32> observe, cfn<void,address> release)
    on cpu requires nonzero(observe) requires nonzero(release);
extern "C" void drop_submission_dependencies(address owner, cfn<void,address> release)
    on cpu requires nonzero(release);

// take publishes the source's terminal result and transfers its entries, once.
// retire releases the already published source's physical resources and reference.
extern "C" void retire_submission_dependencies(address owner, i32 result,
    cfn<u32,address,i32,address> take, cfn<void,address> release, cfn<void,address> retire)
    on cpu requires nonzero(take) requires nonzero(release) requires nonzero(retire);
