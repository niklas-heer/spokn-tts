/// The Metal source of the codec, which turns sound codes into two spectra. It works on many moments at once.
enum CodecKernels {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

constant int LANES = 32;
constant float LOW = -1e9f;

static inline simdgroup_float8x8 widened(thread simdgroup_half8x8& m) {
    simdgroup_float8x8 result;
    // Every thread of the simdgroup holds two of the 64 numbers.
    reinterpret_cast<thread float2&>(result.thread_elements()) = float2(reinterpret_cast<thread half2&>(m.thread_elements()));
    return result;
}
static inline float4 gelu(float4 x) {
    // The error function, by Abramowitz and Stegun 7.1.26. Its error is below 2e-7.
    float4 z = abs(x) * 0.7071067811865476f, t = 1.0f / (1.0f + 0.3275911f * z);
    float4 tail = t * (0.254829592f + t * (-0.284496736f + t * (1.421413741f + t * (-1.453152027f + t * 1.061405429f)))) * exp(-z * z);
    return select(0.5f * x * tail, x - 0.5f * x * tail, x > 0);
}

struct CodeParams { ulong table, bias; uint n; };
/// The first code of every moment, as a vector.
kernel void sounds(device const uchar* file [[buffer(0)]], constant CodeParams& p [[buffer(1)]], device const int* codes [[buffer(2)]],
                   device float4* y [[buffer(3)]], uint2 at [[thread_position_in_grid]]) {
    device const half4* table = (device const half4*)(file + p.table);
    y[at.y * 192 + at.x] = float4(table[codes[at.y * 10] * 192 + at.x]) + ((device const float4*)(file + p.bias))[at.x];
}
struct DetailParams { ulong tables[9]; ulong bias; uint n; };
/// Adds what the other nine codes say.
kernel void details(device const uchar* file [[buffer(0)]], constant DetailParams& p [[buffer(1)]], device const int* codes [[buffer(2)]],
                    device float4* y [[buffer(3)]], uint2 at [[thread_position_in_grid]]) {
    float4 x = y[at.y * 256 + at.x] + ((device const float4*)(file + p.bias))[at.x];
    for (int c = 0; c < 9; c++) x += float4(((device const half4*)(file + p.tables[c]))[codes[at.y * 10 + c + 1] * 256 + at.x]);
    y[at.y * 256 + at.x] = x;
}

struct ProductParams { ulong weight, bias, scale; uint rows, width, n, stride, outStride, hasBias, gelu, adds; };
/// Writes a tile of 16 moments by 16 results, with whatever follows the product.
static inline void write(thread simdgroup_float8x8* sums, bool both, threadgroup float* tile, device const uchar* file, constant ProductParams& p, device float* y, uint t, uint r, uint lane) {
    simdgroup_store(sums[0], tile, 16); simdgroup_store(sums[1], tile + 8, 16);
    if (both) { simdgroup_store(sums[2], tile + 128, 16); simdgroup_store(sums[3], tile + 136, 16); }
    simdgroup_barrier(mem_flags::mem_threadgroup);
    for (uint i = lane; i < (both ? 64 : 32); i += LANES) {
        uint row = i / 4, column = i % 4;
        float4 v = ((threadgroup float4*)tile)[i];
        if (p.hasBias) v += ((device const float4*)(file + p.bias))[r / 4 + column];
        if (p.gelu) v = gelu(v);
        device float4* out = (device float4*)(y + (t + row) * p.outStride + r) + column;
        if (p.adds) *out += p.scale ? v * ((device const float4*)(file + p.scale))[r / 4 + column] : v; else *out = v;
    }
}
/// A matrix times up to 16 vectors. Every simdgroup makes one tile.
kernel void product(device const uchar* file [[buffer(0)]], constant ProductParams& p [[buffer(1)]], device const float* x [[buffer(2)]], device float* y [[buffer(3)]],
                    threadgroup float* tiles [[threadgroup(0)]],
                    uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint r = (group * simds + simd) * 16;
    if (r >= p.rows) return;
    device const half* w = (device const half*)(file + p.weight) + r * p.width;
    bool both = p.n > 8;
    simdgroup_float8x8 sums[4] = { simdgroup_float8x8(0), simdgroup_float8x8(0), simdgroup_float8x8(0), simdgroup_float8x8(0) };
    for (uint k = 0; k < p.width; k += 8) {
        simdgroup_half8x8 m0, m1;
        simdgroup_load(m0, w + k, p.width, ulong2(0), true);
        simdgroup_load(m1, w + 8 * p.width + k, p.width, ulong2(0), true);
        simdgroup_float8x8 w0 = widened(m0), w1 = widened(m1), v;
        simdgroup_load(v, x + k, p.stride);
        simdgroup_multiply_accumulate(sums[0], v, w0, sums[0]);
        simdgroup_multiply_accumulate(sums[1], v, w1, sums[1]);
        if (both) {
            simdgroup_load(v, x + 8 * p.stride + k, p.stride);
            simdgroup_multiply_accumulate(sums[2], v, w0, sums[2]);
            simdgroup_multiply_accumulate(sums[3], v, w1, sums[3]);
        }
    }
    write(sums, both, tiles + simd * 256, file, p, y, 0, r, lane);
}
/// A matrix times many vectors. Four simdgroups share what they read, as reading limits the speed.
kernel void products(device const uchar* file [[buffer(0)]], constant ProductParams& p [[buffer(1)]], device const float* x [[buffer(2)]], device float* y [[buffer(3)]],
                     threadgroup float* tiles [[threadgroup(0)]], threadgroup float4* inputs [[threadgroup(1)]], threadgroup float4* weights [[threadgroup(2)]],
                     uint group [[threadgroup_position_in_grid]], uint i [[thread_index_in_threadgroup]], uint simd [[simdgroup_index_in_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint across = (p.n + 31) / 32, r = group / across * 32, t = group % across * 32, down = simd / 2 * 16, right = simd % 2 * 16;
    device const half4* w = (device const half4*)(file + p.weight) + (r + i / 4) * p.width / 4 + i % 4;
    device const float4* input = (device const float4*)x + (t + i / 4) * p.stride / 4 + i % 4;
    threadgroup const float* a = (threadgroup const float*)inputs + down * 16;
    threadgroup const float* b = (threadgroup const float*)weights + right * 16;
    simdgroup_float8x8 sums[4] = { simdgroup_float8x8(0), simdgroup_float8x8(0), simdgroup_float8x8(0), simdgroup_float8x8(0) };
    for (uint k = 0; k < p.width; k += 16) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        inputs[i] = input[k / 4];
        weights[i] = float4(w[k / 4]);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (int c = 0; c < 16; c += 8) {
            simdgroup_float8x8 a0, a1, b0, b1;
            simdgroup_load(a0, a + c, 16); simdgroup_load(a1, a + 128 + c, 16);
            simdgroup_load(b0, b + c, 16, ulong2(0), true); simdgroup_load(b1, b + 128 + c, 16, ulong2(0), true);
            simdgroup_multiply_accumulate(sums[0], a0, b0, sums[0]); simdgroup_multiply_accumulate(sums[1], a0, b1, sums[1]);
            simdgroup_multiply_accumulate(sums[2], a1, b0, sums[2]); simdgroup_multiply_accumulate(sums[3], a1, b1, sums[3]);
        }
    }
    if (r + right < p.rows) write(sums, true, tiles + simd * 256, file, p, y, t + down, r + right, lane);
}

struct NormParams { ulong weight, bias, taps, shift; uint width, n; float eps; };
static inline void normalize(thread float4* v, int count, device const uchar* file, constant NormParams& p, device float4* y, uint t, uint lane) {
    float4 sum = 0, square = 0;
    for (int k = 0; k < count; k++) sum += v[k];
    float mean = simd_sum(sum.x + sum.y + sum.z + sum.w) / p.width;
    for (int k = 0; k < count; k++) { v[k] -= mean; square += v[k] * v[k]; }
    float scale = rsqrt(simd_sum(square.x + square.y + square.z + square.w) / p.width + p.eps);
    device const float4* w = (device const float4*)(file + p.weight) + lane;
    device const float4* b = (device const float4*)(file + p.bias) + lane;
    for (int k = 0; k < count; k++) y[t * p.width / 4 + k * LANES + lane] = v[k] * scale * w[k * LANES] + b[k * LANES];
}
kernel void norm(device const uchar* file [[buffer(0)]], constant NormParams& p [[buffer(1)]], device const float4* x [[buffer(2)]], device float4* y [[buffer(3)]],
                 uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint t = group * simds + simd;
    if (t >= p.n) return;
    float4 v[10]; int count = p.width / 128;
    for (int k = 0; k < count; k++) v[k] = x[t * p.width / 4 + k * LANES + lane];
    normalize(v, count, file, p, y, t, lane);
}
/// Every channel looks at its own last seven moments. Then the moment is normalized.
kernel void glance(device const uchar* file [[buffer(0)]], constant NormParams& p [[buffer(1)]], device const float4* x [[buffer(2)]], device float4* y [[buffer(3)]], device const float4* past [[buffer(4)]],
                   uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint t = group * simds + simd;
    if (t >= p.n) return;
    float4 v[6];
    device const float* taps = (device const float*)(file + p.taps);
    for (int k = 0; k < 6; k++) {
        uint column = k * LANES + lane;
        device const float* w = taps + column * 28;
        float4 sum = ((device const float4*)(file + p.shift))[column];
        for (uint j = 0; j < 7; j++) sum += (t + j < 6 ? past[(t + j) * 192 + column] : x[(t + j - 6) * 192 + column]) * float4(w[j], w[7 + j], w[14 + j], w[21 + j]);
        v[k] = sum;
    }
    normalize(v, 6, file, p, y, t, lane);
}
/// Keeps the last six moments for the next piece.
kernel void keep(constant uint& n [[buffer(1)]], device const float4* x [[buffer(2)]], device float4* past [[buffer(3)]], uint i [[thread_position_in_grid]]) {
    float4 v[6];
    for (uint j = 0; j < 6; j++) { uint at = j + n; v[j] = at < 6 ? past[at * 192 + i] : x[(at - 6) * 192 + i]; }
    for (uint j = 0; j < 6; j++) past[j * 192 + i] = v[j];
}
/// Turns one moment into two, each with half of the numbers.
kernel void unfold(constant uint& width [[buffer(1)]], device const float2* x [[buffer(2)]], device float* y [[buffer(3)]], uint2 at [[thread_position_in_grid]]) {
    float2 v = x[at.y * width + at.x];
    y[2 * at.y * width + at.x] = v.x; y[(2 * at.y + 1) * width + at.x] = v.y;
}

struct LookParams { uint heads, context, size, position, n; };
/// Puts keys and values into the ring of the layer and turns queries and keys by their position.
kernel void turn(constant LookParams& p [[buffer(1)]], device float2* x [[buffer(2)]], device half2* keys [[buffer(3)]], device half2* values [[buffer(4)]], uint2 at [[thread_position_in_grid]]) {
    uint head = at.x / 32, i = at.x % 32, position = p.position + at.y, row = at.y * p.heads * 96, slot = (head * p.size + position % p.size) * 32 + i;
    float c, s = sincos(float(position) * exp(-float(i) / 32.0f * 9.210340371976184f), c);
    device float2& q = x[row + at.x];
    float2 k = x[row + p.heads * 32 + at.x];
    q = float2(q.x * c - q.y * s, q.x * s + q.y * c);
    keys[slot] = half2(k.x * c - k.y * s, k.x * s + k.y * c);
    values[slot] = half2(x[row + p.heads * 64 + at.x]);
}
constant uint SPAN = 512;
/// One threadgroup per head and eight queries.
kernel void look(constant LookParams& p [[buffer(1)]], device const float* x [[buffer(2)]], device const half* keys [[buffer(3)]], device const half* values [[buffer(4)]], device float* y [[buffer(5)]],
                 threadgroup float* scores [[threadgroup(0)]], threadgroup float* sums [[threadgroup(1)]],
                 uint group [[threadgroup_position_in_grid]], uint i [[thread_index_in_threadgroup]], uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint head = group % p.heads, block = group / p.heads, width = p.heads * 64;
    uint first = p.position + block * 8, low = (first + 1 > p.context ? first + 1 - p.context : 0) & ~7u;
    uint count = (min(first + 8, p.position + p.n) - low + 7) / 8;
    device const float* queries = x + block * 8 * width * 3 + head * 64;
    simdgroup_float8x8 q[8], out[8];
    for (int c = 0; c < 8; c++) { simdgroup_load(q[c], queries + c * 8, width * 3); out[c] = simdgroup_float8x8(0); }
    for (uint b = simd; b < count; b += simds) {
        device const half* k = keys + (head * p.size + (low + b * 8) % p.size) * 64;
        simdgroup_float8x8 s(0);
        for (int c = 0; c < 8; c++) { simdgroup_half8x8 m; simdgroup_load(m, k + c * 8, 64, ulong2(0), true); simdgroup_multiply_accumulate(s, q[c], widened(m), s); }
        simdgroup_store(s, scores + b * 8, SPAN);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint r = simd; r < 8; r += simds) {
        threadgroup float* row = scores + r * SPAN;
        uint last = first + r, from = last + 1 > p.context ? last + 1 - p.context : 0;
        float best = LOW, total = 0;
        for (uint k = lane; k < count * 8; k += LANES) { uint at = low + k; row[k] = at >= from && at <= last ? row[k] * 0.125f : LOW; best = max(best, row[k]); }
        best = simd_max(best);
        for (uint k = lane; k < count * 8; k += LANES) { row[k] = exp(row[k] - best); total += row[k]; }
        total = 1 / simd_sum(total);
        for (uint k = lane; k < count * 8; k += LANES) row[k] *= total;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint b = simd; b < count; b += simds) {
        device const half* v = values + (head * p.size + (low + b * 8) % p.size) * 64;
        simdgroup_float8x8 s;
        simdgroup_load(s, scores + b * 8, SPAN);
        for (int c = 0; c < 8; c++) { simdgroup_half8x8 m; simdgroup_load(m, v + c * 8, 64); simdgroup_multiply_accumulate(out[c], s, widened(m), out[c]); }
    }
    for (int c = 0; c < 8; c++) simdgroup_store(out[c], sums + simd * 512 + c * 8, 64);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float4 sum = 0;
    for (uint s = 0; s < simds; s++) sum += ((threadgroup float4*)sums)[s * 128 + i];
    ((device float4*)(y + (block * 8 + i / 16) * width + head * 64))[i % 16] = sum;
}
"""#
}
