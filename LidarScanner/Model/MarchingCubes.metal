#include <metal_stdlib>
using namespace metal;

// GPU marching cubes over the same tables as the CPU implementation (MarchingCubes.swift,
// Paul Bourke's tables). Grid samples are x-major: values[(x * n + y) * n + z]. Two passes:
// the count pass sums the triangle count per cell, the fill pass reserves a contiguous slot
// per cell with an atomic cursor and writes the interpolated triangle soup directly.
//
// Vertices are not welded across cells: STL output is a triangle soup anyway, and skipping
// the shared-edge bookkeeping is what keeps both kernels exact-allocating and branch-light.
// Vertices are stored as three raw floats per vertex because Metal's float3 in the device
// address space strides 16 bytes, which would not match the Swift SIMD3<Float> side.

namespace {

inline uint valueIndex(uint3 corner, uint n) {
    return (corner.x * n + corner.y) * n + corner.z;
}

// Corner offsets in the same order as MarchingCubes.corners on the CPU side.
inline uint3 cornerOffset(uint index) {
    switch (index) {
        case 0: return uint3(0, 0, 0);
        case 1: return uint3(1, 0, 0);
        case 2: return uint3(1, 1, 0);
        case 3: return uint3(0, 1, 0);
        case 4: return uint3(0, 0, 1);
        case 5: return uint3(1, 0, 1);
        case 6: return uint3(1, 1, 1);
        default: return uint3(0, 1, 1);
    }
}

inline uint caseIndexForCell(uint3 cell, uint n, device const float *values, float isovalue) {
    uint caseIndex = 0;
    for (uint c = 0; c < 8; ++c) {
        uint3 corner = cell + cornerOffset(c);
        if (values[valueIndex(corner, n)] < isovalue) { caseIndex |= 1u << c; }
    }
    return caseIndex;
}

} // namespace

kernel void marchingCubesCount(device const float *values [[buffer(0)]],
                               device const uchar *triangleCounts [[buffer(1)]],
                               device atomic_uint *triangleTotal [[buffer(2)]],
                               constant uint &n [[buffer(3)]],
                               constant float &isovalue [[buffer(4)]],
                               uint gid [[thread_position_in_grid]]) {
    uint side = n - 1;
    if (gid >= side * side * side) { return; }
    uint3 cell = uint3(gid / (side * side), gid / side % side, gid % side);
    uint caseIndex = caseIndexForCell(cell, n, values, isovalue);
    atomic_fetch_add_explicit(triangleTotal, triangleCounts[caseIndex], memory_order_relaxed);
}

kernel void marchingCubesFill(device const float *values [[buffer(0)]],
                              device const uchar *triangleTable [[buffer(1)]],
                              device const uchar *triangleCounts [[buffer(2)]],
                              device const uchar *edgeCorners [[buffer(3)]],
                              device float *vertices [[buffer(4)]],
                              device uint *indices [[buffer(5)]],
                              device atomic_uint *triangleCursor [[buffer(6)]],
                              constant uint &n [[buffer(7)]],
                              constant float &isovalue [[buffer(8)]],
                              constant float &lower [[buffer(9)]],
                              constant float &step [[buffer(10)]],
                              uint gid [[thread_position_in_grid]]) {
    uint side = n - 1;
    if (gid >= side * side * side) { return; }
    uint3 cell = uint3(gid / (side * side), gid / side % side, gid % side);
    uint caseIndex = caseIndexForCell(cell, n, values, isovalue);
    uint triangleCount = triangleCounts[caseIndex];
    if (triangleCount == 0) { return; }

    // `base` counts triangles, so its slice of the index buffer starts at base * 3.
    uint base = atomic_fetch_add_explicit(triangleCursor, triangleCount, memory_order_relaxed);
    uint vertexBase = base * 3;
    for (uint t = 0; t < triangleCount * 3; ++t) {
        uint edge = triangleTable[caseIndex * 15 + t];
        uint3 pa = cell + cornerOffset(edgeCorners[edge * 2]);
        uint3 pb = cell + cornerOffset(edgeCorners[edge * 2 + 1]);
        // Canonicalize edge direction so neighboring cells interpolate shared edges identically.
        if (any(pa > pb)) {
            uint3 tmp = pa;
            pa = pb;
            pb = tmp;
        }
        float va = values[valueIndex(pa, n)], vb = values[valueIndex(pb, n)];
        float fraction = va == vb ? 0.5f : (isovalue - va) / (vb - va);
        float3 point = float3(pa) + (float3(pb) - float3(pa)) * fraction;
        float3 position = lower + point * step;
        uint vertexID = vertexBase + t;
        vertices[vertexID * 3 + 0] = position.x;
        vertices[vertexID * 3 + 1] = position.y;
        vertices[vertexID * 3 + 2] = position.z;
        indices[base * 3 + t] = vertexID;
    }
}
