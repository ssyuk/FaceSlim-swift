// TPS.metal — GPU evaluation of the thin-plate spline and the warp resample.
//
// The CPU path in FaceSlimCore/Pipeline/TPS.swift is the reference. These
// kernels reproduce it exactly:
//   * the same kernel function, 0.5 * r^2 * log(r^2)
//   * the same affine tail
//   * the same coarse-grid-then-upsample structure
//   * the same bicubic resample with A = -0.75 and reflect-101 borders
//
// The linear solve stays on the CPU: the control-point count is ~60-140, so a
// GPU solve would cost more in setup than it saves, and keeping one solver
// keeps the two paths bit-comparable.

#include <metal_stdlib>
using namespace metal;

struct TPSUniforms {
    uint  controlPointCount;
    uint  gridWidth;
    uint  gridHeight;
    uint  outputWidth;
    uint  outputHeight;
    uint  gridStep;
    uint  _padding0;
    uint  _padding1;
};

// Matches ThinPlateSpline.kernel: r^2 * log(r) == 0.5 * r^2 * log(r^2).
inline float tps_kernel(float distanceSquared) {
    if (distanceSquared <= 0.0f) {
        return 0.0f;
    }
    return 0.5f * distanceSquared * log(distanceSquared);
}

/// Evaluates the spline on the coarse lattice, one thread per lattice point.
kernel void tps_evaluate_grid(device const float2 *controlPoints [[buffer(0)]],
                              device const float  *weightsX      [[buffer(1)]],
                              device const float  *weightsY      [[buffer(2)]],
                              device const float3 *affine        [[buffer(3)]],  // [0]=x, [1]=y
                              constant TPSUniforms &uniforms     [[buffer(4)]],
                              device float *outDX                [[buffer(5)]],
                              device float *outDY                [[buffer(6)]],
                              uint2 gid                          [[thread_position_in_grid]])
{
    if (gid.x >= uniforms.gridWidth || gid.y >= uniforms.gridHeight) {
        return;
    }

    const float2 point = float2(float(gid.x * uniforms.gridStep),
                                float(gid.y * uniforms.gridStep));

    const float3 ax = affine[0];
    const float3 ay = affine[1];
    float dx = ax.x + ax.y * point.x + ax.z * point.y;
    float dy = ay.x + ay.y * point.x + ay.z * point.y;

    for (uint i = 0; i < uniforms.controlPointCount; ++i) {
        const float2 delta = point - controlPoints[i];
        const float phi = tps_kernel(dot(delta, delta));
        if (phi == 0.0f) {
            continue;
        }
        dx += weightsX[i] * phi;
        dy += weightsY[i] * phi;
    }

    const uint index = gid.y * uniforms.gridWidth + gid.x;
    outDX[index] = dx;
    outDY[index] = dy;
}

// ── Resampling ───────────────────────────────────────────────────────────

// BorderMode.reflect101: gfedcb|abcdefgh|gfedcba, edge not repeated.
inline int reflect101(int index, int extent) {
    if (extent <= 1) {
        return 0;
    }
    const int period = 2 * extent - 2;
    int value = index % period;
    if (value < 0) {
        value += period;
    }
    return value < extent ? value : period - value;
}

// Resize.cubicCoefficients with A = -0.75, matching OpenCV.
inline void cubic_weights(float x, thread float *w) {
    const float a = -0.75f;
    w[0] = ((a * (x + 1.0f) - 5.0f * a) * (x + 1.0f) + 8.0f * a) * (x + 1.0f) - 4.0f * a;
    w[1] = ((a + 2.0f) * x - (a + 3.0f)) * x * x + 1.0f;
    w[2] = ((a + 2.0f) * (1.0f - x) - (a + 3.0f)) * (1.0f - x) * (1.0f - x) + 1.0f;
    w[3] = 1.0f - w[0] - w[1] - w[2];
}

/// Bicubic remap with reflect-101 borders.
///
/// The source coordinate is quantised to 1/32 of a pixel first, because
/// cv2.remap converts its maps to fixed point (INTER_BITS = 5) before
/// interpolating. Skipping that leaves a several-level bias on every warped
/// pixel, so the CPU path does it too and the two must agree.
kernel void tps_remap_bicubic(texture2d<float, access::sample> source [[texture(0)]],
                              texture2d<float, access::write>  destination [[texture(1)]],
                              device const float *mapX  [[buffer(0)]],
                              device const float *mapY  [[buffer(1)]],
                              constant TPSUniforms &uniforms [[buffer(2)]],
                              uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= uniforms.outputWidth || gid.y >= uniforms.outputHeight) {
        return;
    }
    const uint index = gid.y * uniforms.outputWidth + gid.x;

    const float sx = mapX[index];
    const float sy = mapY[index];

    // Remap.quantize: round-half-to-even at 1/32, then split.
    const int fixedX = int(rint(sx * 32.0f));
    const int fixedY = int(rint(sy * 32.0f));
    const int baseX = fixedX >> 5;
    const int baseY = fixedY >> 5;
    const float fracX = float(fixedX & 31) / 32.0f;
    const float fracY = float(fixedY & 31) / 32.0f;

    float wx[4];
    float wy[4];
    cubic_weights(fracX, wx);
    cubic_weights(fracY, wy);

    const int width  = int(source.get_width());
    const int height = int(source.get_height());

    float4 total = float4(0.0f);
    for (int row = 0; row < 4; ++row) {
        const int y = reflect101(baseY - 1 + row, height);
        float4 rowTotal = float4(0.0f);
        for (int column = 0; column < 4; ++column) {
            const int x = reflect101(baseX - 1 + column, width);
            rowTotal += wx[column] * source.read(uint2(uint(x), uint(y)));
        }
        total += wy[row] * rowTotal;
    }

    destination.write(clamp(total, 0.0f, 1.0f), gid);
}
