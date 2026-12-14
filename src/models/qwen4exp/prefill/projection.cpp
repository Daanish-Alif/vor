#include "vor/models/qwen4exp/kernels/exact_q80.hpp"
#include "state.hpp"
#include "layout.hpp"
#include "vor/models/qwen4exp/decode/mtp.hpp"
#include "vor/models/qwen4exp/decode/layout.hpp"
#include "vor/models/qwen4exp/prefill/gemm.hpp"
#include "vor/models/qwen4exp/prefill/kernels.hpp"
#include "vor/log.hpp"
#include <string>

namespace vor::prefill {
using namespace detail;

namespace detail {
// The hc up product and the mix: one kernel from kUpMixMinT tokens up (the gate rows never reach memory), else the
// product into `gated` and gr_mix_r.  The same bits either way.
template <class RT>
void up_mix(Gemm& gm, const uint16_t* w_up, const uint16_t* lo16, float* gated, const RT* R, const float* rs,
            const float* w_norm, float* mixed, uint16_t* mixed16, uint16_t* mixed_h, int64_t T, void* stream) {
    const uint16_t* w = T >= kUpMixMinT ? gm.bf16_rows(w_up, D, LR) : nullptr;
    if (w != nullptr && gr_up_mix(lo16, w, R, rs, w_norm, mixed, mixed16, T, stream, mixed_h)) return;
    gm.bf16_w(lo16, w_up, gated, T, D, LR);
    gr_mix_r(R, rs, w_norm, gated, mixed, mixed16, T, stream, mixed_h);
}
template void up_mix<float>(Gemm&, const uint16_t*, const uint16_t*, float*, const float*, const float*, const float*,
                            float*, uint16_t*, uint16_t*, int64_t, void*);
template void up_mix<uint16_t>(Gemm&, const uint16_t*, const uint16_t*, float*, const uint16_t*, const float*,
                               const float*, float*, uint16_t*, uint16_t*, int64_t, void*);

const core::WeightRef* need(const core::LayerView& v, const char* suffix, std::string& err) {
    const core::WeightRef* r = v.get(suffix);
    if (!r) err = v.name(suffix) + " is missing";
    return r;
}
bool dense_proj(Gemm& gm, bool native, const core::LayerView& v, const uint16_t* X, int64_t T,
                std::initializer_list<DenseOut> outs, std::string& err, prefill::i8::Epilogue epi) {
    if (vor::kernels::exact_weights()) {   // BF16 weights: X (FP16 rows) rounded to BF16, BF16 x BF16 -> FP32
        auto is_bf = [](const core::WeightRef* w) {
            return w->native_data == nullptr && w->i8 == nullptr && !w->quantized() && w->kind == core::WeightKind::Bf16InF32 && w->data;
        };
        bool any = false, all = true;
        for (const DenseOut& p : outs) { const bool b = is_bf(p.w); any = any || b; all = all && b; }
        if (any) {
            if (!all || X == nullptr) {
                err = "prefill: " + v.name(outs.begin()->suffix) + ": exact BF16 projection needs all-BF16 outputs and FP16 rows";
                return false;
            }
            const int64_t K0 = outs.begin()->w->ne0;
            int64_t maxN = 0;
            for (const DenseOut& p : outs) { if (p.w->ne0 != K0) { err = "prefill: exact BF16 outputs differ in K"; return false; } maxN = std::max<int64_t>(maxN, p.w->ne1); }
            const size_t budget = (size_t) 96 << 20;
            int64_t tc = (int64_t) (budget / (size_t) (K0 * 2 + maxN * 4));
            tc = std::max<int64_t>(1, std::min<int64_t>(tc, T));
            uint8_t* scr = (uint8_t*) vor::kernels::exact_scratch((size_t) tc * (K0 * 2 + maxN * 4) + 256);
            uint16_t* xb = (uint16_t*) scr;
            float* yt = (float*) (scr + (((size_t) tc * K0 * 2 + 255) & ~(size_t) 255));
            for (int64_t t0 = 0; t0 < T; t0 += tc) {
                const int64_t n = std::min<int64_t>(tc, T - t0);
                vor::kernels::f16_to_bf16(X + t0 * K0, xb, n * K0, gm.stream());
                for (const DenseOut& p : outs) {
                    const int64_t N = p.w->ne1, ld = p.ldy > 0 ? p.ldy : N;
                    const uint16_t* W = (const uint16_t*) p.w->data;
                    if (epi == prefill::i8::Epilogue::StoreBF16) {
                        gm.bf16(xb, W, yt, n, N, K0, N, 0.0f);
                        vor::kernels::f32_to_bf16_rows(yt, static_cast<uint16_t*>(p.Y) + t0 * ld, n, N, ld, gm.stream());
                    } else {
                        gm.bf16(xb, W, static_cast<float*>(p.Y) + t0 * ld, n, N, K0, ld,
                                epi == prefill::i8::Epilogue::Add ? 1.0f : 0.0f);
                    }
                }
            }
            return true;
        }
    }
    Gemm::I8Out o[5];
    int n = 0;
    int64_t K = 0;
    for (const DenseOut& p : outs) {
        if (native ? p.w->native_data == nullptr : p.w->i8 == nullptr) {
            err = "prefill: " + v.name(p.suffix) +
                  (native ? " has no GGUF blocks (the pack has no dense_i8 section)" : " has no int8 copy (the pack's dense_i8 section)");
            return false;
        }
        if (n == 5 || (K != 0 && p.w->ne0 != K)) {
            err = "prefill: " + v.name(p.suffix) + " does not fit one product with the others";
            return false;
        }
        K = p.w->ne0;
        o[n++] = {p.w->i8, p.w->i8_scales, p.w->ne1, p.Y, p.ldy};
    }
    if (!native) {
        gm.i8_multi(X, 1, T, K, o, n, epi);
        return true;
    }
    // native GGUF blocks: Q8_0 on the int8 tensor cores (the FP16 rows rounded per 32 values), Q6_K dequantized to FP16
    // once, against the FP16 rows
    if (X == nullptr) {
        err = "prefill: " + v.name(outs.begin()->suffix) + ": a native product needs its FP16 rows";
        return false;
    }
    bool all_q8 = true;
    for (const DenseOut& p : outs) all_q8 = all_q8 && p.w->native_type == 8;
    if (all_q8) {   // X rounded once for every output
        Gemm::Q8Out q[5];
        int nq = 0;
        for (const DenseOut& p : outs) q[nq++] = {p.w->native_data, p.w->ne1, p.Y, p.ldy};
        const prefill::q8::Epilogue qe = epi == prefill::i8::Epilogue::StoreBF16 ? prefill::q8::Epilogue::StoreBF16
                                         : epi == prefill::i8::Epilogue::Add     ? prefill::q8::Epilogue::Add
                                                                                 : prefill::q8::Epilogue::Store;
        gm.q8_multi(X, T, K, q, nq, qe);
        return true;
    }
    for (const DenseOut& p : outs) {
        if (epi == prefill::i8::Epilogue::StoreBF16)
            gm.native_bf16(X, p.w->native_type, p.w->native_data, static_cast<uint16_t*>(p.Y), T, p.w->ne1, p.w->ne0, p.ldy);
        else
            gm.native(X, p.w->native_type, p.w->native_data, static_cast<float*>(p.Y), T, p.w->ne1, p.w->ne0, p.ldy);
    }
    return true;
}
bool bf16_proj(Gemm& gm, const core::WeightRef* w, const uint16_t* X, float* Y, int64_t T, const std::string& name,
               std::string& err, int64_t ldy) {
    if (w->i8 != nullptr) {
        gm.i8(X, 2, w->i8, w->i8_scales, Y, T, w->ne1, w->ne0, ldy);
        return true;
    }
    if (w->kind != core::WeightKind::Bf16InF32 || !w->data) { err = "prefill: " + name + " is not a resident BF16 tensor"; return false; }
    gm.bf16_w(X, (const uint16_t*) w->data, Y, T, w->ne1 > 0 ? w->ne1 : 1, w->ne0, ldy);
    return true;
}

}

}  // namespace vor::prefill
