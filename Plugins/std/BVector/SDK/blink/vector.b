module blink.vector;

f32 dot3(float3 left, float3 right) on compute {
    return (left.x * right.x + left.y * right.y) + left.z * right.z;
}

float3 cross3(float3 left, float3 right) on compute {
    return float3(
        left.y * right.z - left.z * right.y,
        left.z * right.x - left.x * right.z,
        left.x * right.y - left.y * right.x
    );
}

void dot3_many(read dataset<float3> left, read dataset<float3> right, write dataset<f32> output) on compute
    requires same_length(left,output)
    requires same_length(right,output) {
    parallel (value in output) {
        value = dot3(left[index()], right[index()]);
    }
}

void dot3_batch(inout dataset<BVectorDot> items) on compute {
    parallel (item in items) {
        item.dot = dot3(item.left, item.right);
    }
}
