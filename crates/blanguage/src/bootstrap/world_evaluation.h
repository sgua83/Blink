module bootstrap.world_evaluation;

// The invocation header belongs to the evaluation stack and precedes the typed payload.
struct EvaluationLink {
    address parent;
    address output;
};

extern "C" void enter_pending(address top,address pending,address output) on cpu;
extern "C" void discard_pending(address frame,cfn<void,address> release) on cpu
    requires nonzero(release);
extern "C" void run(address top,address root,address output,address context,
    cfn<u32,address,address,address> poll,cfn<void,address> release) on cpu
    requires nonzero(poll) requires nonzero(release);
extern "C" void drain(address top,cfn<void,address> release) on cpu
    requires nonzero(release);
