/// The Metal source of the language model. One kernel does the work of a whole sublayer, because the
/// arithmetic of a step takes less time than starting many small kernels would.
enum BackboneKernels {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

constant int D = 1024;
constant int LANES = 32;
/// Stands for minus infinity, which fast math does not promise to handle.
constant float LOW = -1e9f;

static inline float silu(float x) { return x / (1.0f + exp(-x)); }
static inline float4 silu(float4 x) { return x / (1.0f + exp(-x)); }

// MARK: Matrices
// Rows of a matrix are spread over simdgroups, the 32-element groups of a row over its lanes.

struct Segment { ulong weight, scales, biases; uint rows, groups; };
struct MatrixParams { Segment segments[4]; uint count, rows, n, stride, outStride; };

/// 8-bit matrices. Up to four of them share an input, and their outputs lie next to each other.
kernel void quantized8(device const uchar* file [[buffer(0)]], constant MatrixParams& p [[buffer(1)]],
                       device const float* x [[buffer(2)]], device float* y [[buffer(3)]],
                       uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]],
                       uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint index = group * simds + simd;
    if (index >= p.rows * p.n) return;
    uint t = index / p.rows, out = index - t * p.rows, r = out, s = 0;
    while (r >= p.segments[s].rows) { r -= p.segments[s].rows; s++; }
    constant Segment& m = p.segments[s];
    device const uchar4* w = (device const uchar4*)(file + m.weight) + r * m.groups * 8;
    device const float* scales = (device const float*)(file + m.scales) + r * m.groups;
    device const float* biases = (device const float*)(file + m.biases) + r * m.groups;
    device const float4* input = (device const float4*)(x + t * p.stride);
    float sum = 0;
    for (uint g = lane; g < m.groups; g += LANES) {
        float product = 0; float4 total = 0;
        for (uint i = 0; i < 8; i++) {
            float4 v = input[g * 8 + i];
            product += dot(float4(w[g * 8 + i]), v); total += v;
        }
        sum += scales[g] * product + biases[g] * (total.x + total.y + total.z + total.w);
    }
    sum = simd_sum(sum);
    if (lane == 0) y[t * p.outStride + out] = sum;
}

/// The same for many vectors at once. Four simdgroups share what they read and unpack.
kernel void quantized8s(device const uchar* file [[buffer(0)]], constant MatrixParams& p [[buffer(1)]],
                        device const float* x [[buffer(2)]], device float* y [[buffer(3)]],
                        threadgroup float4* inputs [[threadgroup(0)]], threadgroup float4* weights [[threadgroup(1)]], threadgroup float* tiles [[threadgroup(2)]],
                        uint group [[threadgroup_position_in_grid]], uint i [[thread_index_in_threadgroup]],
                        uint simd [[simdgroup_index_in_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint across = (p.n + 31) / 32, out = group / across * 32, t = group % across * 32, down = simd / 2 * 16, right = simd % 2 * 16;
    // No tile spans two matrices, as all but the last have a multiple of 32 rows.
    uint r = out, s = 0;
    while (r >= p.segments[s].rows) { r -= p.segments[s].rows; s++; }
    constant Segment& m = p.segments[s];
    uint row = min(r + i / 4, m.rows - 1);
    device const uchar4* w = (device const uchar4*)(file + m.weight) + row * m.groups * 8 + i % 4;
    device const float* scales = (device const float*)(file + m.scales) + row * m.groups;
    device const float* biases = (device const float*)(file + m.biases) + row * m.groups;
    device const float4* input = (device const float4*)x + (t + i / 4) * p.stride / 4 + i % 4;
    threadgroup const float* a = (threadgroup const float*)inputs + down * 16;
    threadgroup const float* b = (threadgroup const float*)weights + right * 16;
    simdgroup_float8x8 sums[4] = { simdgroup_float8x8(0), simdgroup_float8x8(0), simdgroup_float8x8(0), simdgroup_float8x8(0) };
    for (uint k = 0; k < m.groups * 32; k += 16) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        inputs[i] = input[k / 4];
        weights[i] = float4(w[k / 4]) * scales[k / 32] + biases[k / 32];
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (int c = 0; c < 16; c += 8) {
            simdgroup_float8x8 a0, a1, b0, b1;
            simdgroup_load(a0, a + c, 16); simdgroup_load(a1, a + 128 + c, 16);
            simdgroup_load(b0, b + c, 16, ulong2(0), true); simdgroup_load(b1, b + 128 + c, 16, ulong2(0), true);
            simdgroup_multiply_accumulate(sums[0], a0, b0, sums[0]); simdgroup_multiply_accumulate(sums[1], a0, b1, sums[1]);
            simdgroup_multiply_accumulate(sums[2], a1, b0, sums[2]); simdgroup_multiply_accumulate(sums[3], a1, b1, sums[3]);
        }
    }
    threadgroup float* tile = tiles + simd * 256;
    simdgroup_store(sums[0], tile, 16); simdgroup_store(sums[1], tile + 8, 16);
    simdgroup_store(sums[2], tile + 128, 16); simdgroup_store(sums[3], tile + 136, 16);
    simdgroup_barrier(mem_flags::mem_threadgroup);
    for (uint e = lane; e < 256; e += LANES) {
        uint at = t + down + e / 16, column = right + e % 16;
        if (at < p.n && r + column < m.rows) y[at * p.outStride + out + column] = tile[e];
    }
}

struct HalfParams { ulong weight; uint rows, width, n, stride, outStride; };
/// 16-bit matrices.
kernel void plain16(device const uchar* file [[buffer(0)]], constant HalfParams& p [[buffer(1)]],
                   device const float* x [[buffer(2)]], device float* y [[buffer(3)]],
                   uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]],
                   uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint index = group * simds + simd;
    if (index >= p.rows * p.n) return;
    uint t = index / p.rows, r = index - t * p.rows, steps = p.width / 128;
    device const half4* w = (device const half4*)(file + p.weight) + r * p.width / 4 + lane;
    device const float4* input = (device const float4*)(x + t * p.stride) + lane;
    float sum = 0;
    for (uint i = 0; i < steps; i++) sum += dot(float4(w[i * LANES]), input[i * LANES]);
    sum = simd_sum(sum);
    if (lane == 0) y[t * p.outStride + r] = sum;
}

// MARK: Embedding

struct EmbedParams { ulong audio[10]; ulong text; uint n, first; float eps; };
kernel void embed(device const uchar* file [[buffer(0)]], constant EmbedParams& p [[buffer(1)]],
                  device const int* ids [[buffer(2)]], device float* bank [[buffer(3)]],
                  threadgroup float* shared [[threadgroup(0)]],
                  uint group [[threadgroup_position_in_grid]], uint i [[thread_index_in_threadgroup]],
                  uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]]) {
    uint t = group + p.first;
    float4 x = 0;
    for (uint c = 0; c < 10; c++) x += float4(((device const half4*)(file + p.audio[c]))[ids[t * 11 + c] * (D / 4) + i]);
    int word = ids[t * 11 + 10];
    x += float4(((device const half4*)(file + p.text))[word * (D / 4) + i]);
    shared[simd] = simd_sum(dot(x, x));
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float square = 0;
    for (uint s = 0; s < simds; s++) square += shared[s];
    ((device float4*)bank)[t * (D / 4) + i] = x * rsqrt(square / D + p.eps);
}

/// Brings the 192 numbers of a voice to the width of the model.
kernel void speaker(device const uchar* file [[buffer(0)]], constant ulong& weight [[buffer(1)]], device const float* x [[buffer(2)]], device float* y [[buffer(3)]], uint r [[thread_position_in_grid]]) {
    device const half* w = (device const half*)(file + weight) + r * 192;
    float sum = 0;
    for (int i = 0; i < 192; i++) sum += float(w[i]) * x[i];
    y[r] = sum;
}

// MARK: Attention residuals

struct MixParams { ulong queries, norm, router; uint sources, query, n, capacity; float eps; uint hasRouter; };
/// Every sublayer reads a weighted mixture of all outputs so far. Then the input is normalized for it.
kernel void mixture(device const uchar* file [[buffer(0)]], constant MixParams& p [[buffer(1)]],
                    device const float* bank [[buffer(2)]], device float* y [[buffer(3)]], device float* routed [[buffer(4)]],
                    threadgroup float2* shared [[threadgroup(0)]], threadgroup float* scores [[threadgroup(1)]],
                    uint t [[threadgroup_position_in_grid]], uint i [[thread_index_in_threadgroup]],
                    uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]]) {
    device const float4* sources = (device const float4*)bank + t * (D / 4) + i;
    float4 query = ((device const float4*)(file + p.queries))[p.query * (D / 4) + i];
    uint step = p.capacity * (D / 4);
    float4 x;
    if (p.sources == 1) x = sources[0];
    else {
        float4 values[23];
        for (uint s = 0; s < p.sources; s++) {
            values[s] = sources[s * step];
            shared[s * 8 + simd] = simd_sum(float2(dot(values[s], query), dot(values[s], values[s])));
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (i < p.sources) {
            float2 v = 0;
            for (uint k = 0; k < simds; k++) v += shared[i * 8 + k];
            scores[i] = v.x * rsqrt(v.y / D + p.eps);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        float best = LOW, total = 0;
        for (uint s = 0; s < p.sources; s++) best = max(best, scores[s]);
        x = 0;
        for (uint s = 0; s < p.sources; s++) { float w = exp(scores[s] - best); total += w; x += w * values[s]; }
        x /= total;
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    // The input of the router is normalized once more, which only needs a second sum.
    float4 scaled = x * ((device const float4*)(file + p.norm))[i];
    shared[simd] = simd_sum(float2(dot(x, x), dot(scaled, scaled)));
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float2 squares = 0;
    for (uint k = 0; k < simds; k++) squares += shared[k];
    float scale = rsqrt(squares.x / D + p.eps);
    scaled *= scale;
    ((device float4*)y)[t * (D / 4) + i] = scaled;
    if (p.hasRouter) ((device float4*)routed)[t * (D / 4) + i] = scaled * ((device const float4*)(file + p.router))[i] * rsqrt(squares.y * scale * scale / D + p.eps);
}

// MARK: Gated DeltaNet

struct DeltaParams { ulong taps, decay, shift, norm; uint n; };
constant int S = 128;
/// Three parts, so that many rows can be done at once. First what does not depend on the memory.
kernel void deltaIn(device const uchar* file [[buffer(0)]], constant DeltaParams& p [[buffer(1)]],
                    device const float* projection [[buffer(2)]], device const float* past [[buffer(3)]], device float4* parts [[buffer(4)]],
                    uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    // One simdgroup for the queries, keys or values of a head in a row.
    uint index = group * simds + simd;
    if (index >= 12 * p.n) return;
    int t = index / 12, kind = index % 12 / 4, head = index % 4, first = (kind * 4 + head) * S + int(lane) * 4;
    device const float4* taps = (device const float4*)(file + p.taps) + first;
    float4 v[4];
    for (int j = 0; j < 4; j++) { int at = t - 3 + j; v[j] = *(device const float4*)((at < 0 ? past + (at + 3) * 1536 : projection + at * 2056) + first); }
    float4 x;
    for (int e = 0; e < 4; e++) x[e] = silu(dot(float4(v[0][e], v[1][e], v[2][e], v[3][e]), taps[e]));
    if (kind < 2) { float square = simd_sum(dot(x, x)); x *= rsqrt(square + 1e-6f) * (kind == 0 ? 0.08838834764831845f : 1.0f); }
    parts[t * 384 + first / 4] = x;
}
/// Every line of the memory goes through all rows by itself. A simdgroup takes eight lines, each spread over its lanes.
kernel void deltaMemory(device const uchar* file [[buffer(0)]], constant DeltaParams& p [[buffer(1)]],
                        device const float* projection [[buffer(2)]], device float4* memory [[buffer(3)]], device const float4* parts [[buffer(4)]], device float* y [[buffer(5)]],
                        uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint line = (group * simds + simd) * 8, head = line / S;
    if (line >= 512) return;
    float rate = exp(((device const float*)(file + p.decay))[head]), shift = ((device const float*)(file + p.shift))[head];
    float4 mine[8];
    for (uint l = 0; l < 8; l++) mine[l] = memory[(line + l) * (S / 4) + lane];
    for (uint t = 0; t < p.n; t++) {
        float4 q = parts[t * 384 + head * (S / 4) + lane], k = parts[t * 384 + 128 + head * (S / 4) + lane];
        device const float* now = projection + t * 2056 + 2048;
        device const float4* value = parts + t * 384 + 256 + line / 4;
        float z = now[head] + shift;
        float keep = exp(-rate * (max(z, 0.0f) + log(1.0f + exp(-abs(z))))), beta = 1.0f / (1.0f + exp(-now[4 + head]));
        float4 a, b;
        for (int l = 0; l < 4; l++) { a[l] = dot(mine[l], k); b[l] = dot(mine[l + 4], k); }
        a = (value[0] - simd_sum(a) * keep) * beta; b = (value[1] - simd_sum(b) * keep) * beta;
        for (int l = 0; l < 4; l++) { mine[l] = mine[l] * keep + k * a[l]; mine[l + 4] = mine[l + 4] * keep + k * b[l]; }
        for (int l = 0; l < 4; l++) { a[l] = dot(mine[l], q); b[l] = dot(mine[l + 4], q); }
        a = simd_sum(a); b = simd_sum(b);
        if (lane == 0) { device float4* out = (device float4*)(y + t * 512 + line); out[0] = a; out[1] = b; }
    }
    for (uint l = 0; l < 8; l++) memory[(line + l) * (S / 4) + lane] = mine[l];
}
kernel void deltaOut(device const uchar* file [[buffer(0)]], constant DeltaParams& p [[buffer(1)]],
                     device const float* projection [[buffer(2)]], device float4* past [[buffer(3)]], device float4* y [[buffer(4)]],
                     uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint index = group * simds + simd;
    if (index < 4 * p.n) {
        uint t = index / 4, at = index % 4 * (S / 4) + lane;
        float4 v = y[t * 128 + at];
        float square = simd_sum(dot(v, v));
        y[t * 128 + at] = v * ((device const float4*)(file + p.norm))[lane] * rsqrt(square / S + 1e-5f) * silu(*(device const float4*)(projection + t * 2056 + 1536 + at * 4));
    } else if (index < 4 * p.n + 12) {
        // The last three rows stay for the next ones.
        uint at = (index - 4 * p.n) * LANES + lane;
        for (uint j = 0; j < 3; j++) past[j * 384 + at] = p.n + j < 3 ? past[(p.n + j) * 384 + at] : *(device const float4*)(projection + (p.n + j - 3) * 2056 + at * 4);
    }
}

// MARK: Attention

struct AttentionParams { ulong temperature; uint n, position, textStart, textEnd, alignment; };
static inline void rotate(thread float* x, uint position) {
    for (int i = 0; i < 16; i++) {
        float angle = float(position) * exp(-float(i) / 16.0f * 9.210340371976184f), s, c = 0;
        s = sincos(angle, c);
        float a = x[2 * i], b = x[2 * i + 1];
        x[2 * i] = a * c - b * s; x[2 * i + 1] = a * s + b * c;
    }
}
/// Adds the keys and values of the new rows to the memory. Four heads share them.
kernel void remember(constant AttentionParams& p [[buffer(1)]], device const float* projection [[buffer(2)]],
                     device float* keys [[buffer(3)]], device float* values [[buffer(4)]], uint index [[thread_position_in_grid]]) {
    uint t = index / 4, head = index % 4;
    device const float* k = projection + t * 784 + 512 + head * 32;
    device const float* v = projection + t * 784 + 640 + head * 32;
    float x[32], square = 0;
    for (int i = 0; i < 32; i++) { x[i] = k[i]; square += x[i] * x[i]; }
    square = rsqrt(square / 32 + 1e-6f);
    for (int i = 0; i < 32; i++) x[i] *= square;
    rotate(x, p.position + t);
    uint at = ((p.position + t) * 4 + head) * 32;
    for (int i = 0; i < 32; i++) { keys[at + i] = x[i]; values[at + i] = v[i]; }
}
struct Partial { float best, total, text, place; };
kernel void attend(device const uchar* file [[buffer(0)]], constant AttentionParams& p [[buffer(1)]], device const float* projection [[buffer(2)]],
                   device const float4* keys [[buffer(3)]], device const float4* values [[buffer(4)]], device float* y [[buffer(5)]], device float2* alignment [[buffer(6)]],
                   threadgroup Partial* partials [[threadgroup(0)]], threadgroup float4* sums [[threadgroup(1)]],
                   uint group [[threadgroup_position_in_grid]], uint i [[thread_index_in_threadgroup]], uint size [[threads_per_threadgroup]],
                   uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint t = group / 16, head = group % 16, count = p.position + t + 1;
    device const float* now = projection + t * 784;
    float x[32], square = 0;
    for (int e = 0; e < 32; e++) { x[e] = now[head * 32 + e]; square += x[e] * x[e]; }
    square = rsqrt(square / 32 + 1e-6f) * ((device const float*)(file + p.temperature))[head];
    for (int e = 0; e < 32; e++) x[e] *= square;
    rotate(x, p.position + t);
    float4 q[8], sum[8];
    for (int e = 0; e < 8; e++) { q[e] = float4(x[4 * e], x[4 * e + 1], x[4 * e + 2], x[4 * e + 3]) * 0.17677669529663687f; sum[e] = 0; }
    // A running softmax: whenever a better score turns up, everything before it shrinks.
    Partial own = { LOW, 0, 0, 0 };
    for (uint j = i; j < count; j += size) {
        device const float4* k = keys + (j * 4 + head / 4) * 8;
        float score = 0;
        for (int e = 0; e < 8; e++) score += dot(q[e], k[e]);
        if (score > own.best) {
            float shrink = exp(own.best - score);
            own.total *= shrink; own.text *= shrink; own.place *= shrink; own.best = score;
            for (int e = 0; e < 8; e++) sum[e] *= shrink;
        }
        float w = exp(score - own.best);
        own.total += w;
        if (j >= p.textStart && j < p.textEnd) { own.text += w; own.place += w * float(j - p.textStart); }
        device const float4* v = values + (j * 4 + head / 4) * 8;
        for (int e = 0; e < 8; e++) sum[e] += w * v[e];
    }
    float best = simd_max(own.best), w = own.best == LOW ? 0 : exp(own.best - best);
    Partial joint = { best, simd_sum(own.total * w), simd_sum(own.text * w), simd_sum(own.place * w) };
    for (int e = 0; e < 8; e++) { float4 v = simd_sum(sum[e] * w); if (lane == 0) sums[simd * 8 + e] = v; }
    if (lane == 0) partials[simd] = joint;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (i >= 8) return;
    best = LOW;
    for (uint s = 0; s < simds; s++) best = max(best, partials[s].best);
    float total = 0, text = 0, place = 0; float4 out = 0;
    for (uint s = 0; s < simds; s++) {
        if (partials[s].best == LOW) continue;
        float f = exp(partials[s].best - best);
        total += partials[s].total * f; text += partials[s].text * f; place += partials[s].place * f; out += sums[s * 8 + i] * f;
    }
    float gate = 1.0f / (1.0f + exp(-now[768 + head]));
    ((device float4*)y)[(t * 16 + head) * 8 + i] = out / total * gate;
    if (i == 0 && p.alignment) alignment[(p.position + t) * 16 + head] = float2(text / total, place / max(text, 1e-9f));
}

// MARK: Feed forward

struct DenseParams { ulong up, gate; uint n; };
kernel void dense(device const uchar* file [[buffer(0)]], constant DenseParams& p [[buffer(1)]], device const float* x [[buffer(2)]], device float* y [[buffer(3)]],
                  uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]],
                  uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint index = group * simds + simd;
    if (index >= 2048 * p.n) return;
    uint t = index / 2048, r = index % 2048, at = r * 256 + lane;
    device const half4* up = (device const half4*)(file + p.up) + at;
    device const half4* gate = (device const half4*)(file + p.gate) + at;
    device const float4* input = (device const float4*)(x + t * D) + lane;
    float2 sum = 0;
    for (int i = 0; i < 8; i++) sum += float2(dot(float4(up[i * LANES]), input[i * LANES]), dot(float4(gate[i * LANES]), input[i * LANES]));
    sum = simd_sum(sum);
    if (lane == 0) y[t * 2048 + r] = sum.x * silu(sum.y);
}

struct ExpertParams { ulong router, down, bias; ulong gate[3], up[3], out[3]; uint n; };
/// 64 scores for the experts, and the input in 256 numbers.
kernel void route(device const uchar* file [[buffer(0)]], constant ExpertParams& p [[buffer(1)]], device const float* x [[buffer(2)]],
                  device const float* routed [[buffer(3)]], device float* y [[buffer(4)]],
                  uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]],
                  uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint index = group * simds + simd;
    if (index >= 320 * p.n) return;
    uint t = index / 320, r = index % 320;
    bool scores = r < 64;
    device const half4* w = (device const half4*)(file + (scores ? p.router : p.down)) + (scores ? r : r - 64) * 256 + lane;
    device const float4* input = (device const float4*)((scores ? routed : x) + t * D) + lane;
    float sum = 0;
    for (int i = 0; i < 8; i++) sum += dot(float4(w[i * LANES]), input[i * LANES]);
    sum = simd_sum(sum);
    if (lane == 0) y[t * 320 + r] = sum;
}
struct Choice { uint2 expert; float2 weight; };
/// The two best experts of 64. Two scores per lane.
static inline Choice choose(device const float* scores, device const float* bias, uint lane) {
    float2 v = float2(scores[lane] - bias[lane], scores[lane + 32] - bias[lane + 32]);
    Choice c;
    for (int k = 0; k < 2; k++) {
        float best = simd_max(max(v.x, v.y));
        uint at = simd_min(v.x == best ? lane : v.y == best ? lane + 32 : 999u);
        c.expert[k] = at;
        if (at == lane) v.x = LOW;
        if (at == lane + 32) v.y = LOW;
    }
    float2 s = float2(scores[c.expert.x], scores[c.expert.y]);
    s = exp(s - max(s.x, s.y));
    c.weight = s / (s.x + s.y);
    return c;
}
/// 4-bit numbers are easiest to unpack as every other one, so the input takes the same order.
static inline void split(thread float4* x) { float4 a = x[0], b = x[1]; x[0] = float4(a.xz, b.xz); x[1] = float4(a.yw, b.yw); }
static inline float nibbles(uint word, thread const float4* x) {
    uchar4 pairs = as_type<uchar4>(word);
    return dot(float4(pairs & 15), x[0]) + dot(float4(pairs >> 4), x[1]);
}
kernel void widen(device const uchar* file [[buffer(0)]], constant ExpertParams& p [[buffer(1)]], device const float* routed [[buffer(2)]], device float* y [[buffer(3)]],
                  uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]],
                  uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    // Eight rows of one expert share the choice and the input.
    uint index = (group * simds + simd) * 8;
    if (index >= 3072 * p.n) return;
    uint t = index / 3072, r = (index % 3072) % 1536, slot = (index % 3072) / 1536;
    device const float* now = routed + t * 320;
    Choice c = choose(now, (device const float*)(file + p.bias), lane);
    uint first = c.expert[slot] * 1536 + r, g = lane % 8, part = (lane / 8) % 2;
    bool isUp = lane >= 16;
    constant ulong* m = isUp ? p.up : p.gate;
    device const float4* input = (device const float4*)(now + 64) + g * 8 + part * 4;
    float4 x[4] = { input[0], input[1], input[2], input[3] };
    float total = dot(x[0] + x[1] + x[2] + x[3], float4(1));
    split(x); split(x + 2);
    device const uint2* w = (device const uint2*)(file + m[0]) + first * 16 + g * 2 + part;
    device const float* scales = (device const float*)(file + m[1]) + first * 8 + g;
    device const float* biases = (device const float*)(file + m[2]) + first * 8 + g;
    for (uint k = 0; k < 8; k++) {
        uint2 bits = w[k * 16];
        float sum = scales[k * 8] * (nibbles(bits.x, x) + nibbles(bits.y, x + 2)) + biases[k * 8] * total;
        float2 both = simd_sum(isUp ? float2(0, sum) : float2(sum, 0));
        if (lane == 0) y[index + k] = silu(both.x) * both.y;
    }
}
kernel void narrow(device const uchar* file [[buffer(0)]], constant ExpertParams& p [[buffer(1)]], device const float* routed [[buffer(2)]], device const float* wide [[buffer(3)]], device float* y [[buffer(4)]],
                   uint group [[threadgroup_position_in_grid]], uint simd [[simdgroup_index_in_threadgroup]],
                   uint simds [[simdgroups_per_threadgroup]], uint lane [[thread_index_in_simdgroup]]) {
    uint index = (group * simds + simd) * 4;
    if (index >= 256 * p.n) return;
    uint t = index / 256, r = index % 256;
    Choice c = choose(routed + t * 320, (device const float*)(file + p.bias), lane);
    float4 sums = 0;
    for (uint k = lane; k < 96; k += LANES) {
        uint slot = k / 48, g = k % 48, first = c.expert[slot] * 256 + r;
        device const float4* input = (device const float4*)(wide + (t * 2 + slot) * 1536) + g * 8;
        float4 x[8]; float4 all = 0;
        for (int i = 0; i < 8; i++) { x[i] = input[i]; all += x[i]; }
        float total = dot(all, float4(1));
        for (int i = 0; i < 8; i += 2) split(x + i);
        for (uint row = 0; row < 4; row++) {
            uint4 w = ((device const uint4*)(file + p.out[0]))[(first + row) * 48 + g];
            float v = nibbles(w.x, x) + nibbles(w.y, x + 2) + nibbles(w.z, x + 4) + nibbles(w.w, x + 6);
            uint at = (first + row) * 48 + g;
            sums[row] += c.weight[slot] * (((device const float*)(file + p.out[1]))[at] * v + ((device const float*)(file + p.out[2]))[at] * total);
        }
    }
    sums = simd_sum(sums);
    if (lane == 0) *(device float4*)(y + index) = sums;
}

// MARK: Sampling

struct SampleParams { uint row, window, penalized, topK, seed, minimum, step; float temperature, topP, penalty, softcap; };
constant int BINS = 512, MOST = 192;
static inline uint scramble(uint v) { v = v * 747796405u + 2891336453u; v = ((v >> ((v >> 28u) + 4u)) ^ v) * 277803737u; return (v >> 22u) ^ v; }
/// One threadgroup per codebook picks its next code.
kernel void pick(constant SampleParams& p [[buffer(1)]], device const float* logits [[buffer(2)]], device int* ids [[buffer(3)]],
                 threadgroup atomic_uint* bins [[threadgroup(0)]], threadgroup atomic_uint* seen [[threadgroup(1)]],
                 threadgroup float* found [[threadgroup(2)]], threadgroup uint* names [[threadgroup(3)]],
                 threadgroup float* sorted [[threadgroup(4)]], threadgroup uint* order [[threadgroup(5)]], threadgroup float* best [[threadgroup(6)]],
                 uint book [[threadgroup_position_in_grid]], uint i [[thread_index_in_threadgroup]], uint size [[threads_per_threadgroup]],
                 uint simd [[simdgroup_index_in_threadgroup]], uint simds [[simdgroups_per_threadgroup]]) {
    for (uint k = i; k < uint(BINS); k += size) atomic_store_explicit(&bins[k], 0, memory_order_relaxed);
    if (i < 130) atomic_store_explicit(&seen[i], 0, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (book < p.penalized && i < min(p.window, p.row)) {
        int id = ids[(p.row - 1 - i) * 11 + book];
        if (id >= 0 && id < 4096) atomic_fetch_or_explicit(&seen[id / 32], 1u << (id % 32), memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    device const float* own = logits + book * 4098;
    float values[17]; int count = 0; float top = LOW;
    for (uint k = i; k < 4097; k += size) {
        float v = p.softcap * tanh(own[k] / p.softcap);
        if (atomic_load_explicit(&seen[k / 32], memory_order_relaxed) >> (k % 32) & 1) v = v > 0 ? v / p.penalty : v * p.penalty;
        if (k == 4096 && p.step < p.minimum + book) v = LOW;
        v /= p.temperature; values[count++] = v; top = max(top, v);
    }
    best[simd] = simd_max(top);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = 0; s < simds; s++) top = max(top, best[s]);
    for (int k = 0; k < count; k++) {
        int bin = int(min((top - values[k]) * 16.0f, float(BINS - 1)));
        if (bin < BINS - 1) atomic_fetch_add_explicit(&bins[bin], 1, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint sum = 0; int cut = 0;
    for (; cut < BINS - 2; cut++) { sum += atomic_load_explicit(&bins[cut], memory_order_relaxed); if (sum >= p.topK) break; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (i == 0) atomic_store_explicit(&bins[0], 0, memory_order_relaxed);
    // The last bin comes after the better ones, so that it only takes the room that is left.
    for (int turn = 0; turn < 2; turn++) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (int k = 0; k < count; k++) {
            int bin = int(min((top - values[k]) * 16.0f, float(BINS - 1)));
            if (turn == 0 ? bin >= cut : bin != cut) continue;
            uint at = atomic_fetch_add_explicit(&bins[0], 1, memory_order_relaxed);
            if (at < uint(MOST)) { found[at] = values[k]; names[at] = i + uint(k) * size; }
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint total = min(atomic_load_explicit(&bins[0], memory_order_relaxed), uint(MOST));
    if (i < total) {
        uint rank = 0;
        for (uint k = 0; k < total; k++) rank += found[k] > found[i] || (found[k] == found[i] && names[k] < names[i]);
        sorted[rank] = exp(found[i] - top); order[rank] = names[i];
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (i > 0) return;
    total = min(total, p.topK);
    float mass = 0, kept = 0;
    for (uint k = 0; k < total; k++) mass += sorted[k];
    uint last = 0;
    for (; last < total; last++) { if (kept > p.topP * mass) break; kept += sorted[last]; }
    float draw = float(scramble(scramble(scramble(p.seed) + p.step) + book) >> 8) / 16777216.0f * kept;
    uint choice = 0;
    for (; choice + 1 < last; choice++) { draw -= sorted[choice]; if (draw < 0) break; }
    ids[p.row * 11 + book] = int(order[choice]);
}
"""#
}
