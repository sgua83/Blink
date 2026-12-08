module blink.vector;

f32 dot3(float3 left, float3 right) on compute;
float3 cross3(float3 left, float3 right) on compute;
void dot3_many(read dataset<float3> left, read dataset<float3> right, write dataset<f32> output) on compute
    requires same_length(left,output)
    requires same_length(right,output);

struct BVectorDot { float3 left; float3 right; f32 dot; };

void dot3_batch(inout dataset<BVectorDot> items) on compute;
