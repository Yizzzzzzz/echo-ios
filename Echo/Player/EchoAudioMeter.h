#pragma once
#include <math.h>
#include <stdint.h>
#include <stddef.h>

// One accumulator per callback, across all planes of interleaved or planar PCM.
typedef struct {
    double squares;
    size_t count;
} EchoRMS;

static inline void EchoAccumulateFloat(EchoRMS *rms, const float *samples, size_t count) {
    for (size_t i = 0; i < count; ++i) {
        double s = samples[i];
        s = isfinite(s) ? fmin(1, fmax(-1, s)) : 0;
        rms->squares += s * s;
    }
    rms->count += count;
}

static inline void EchoAccumulateInt16(EchoRMS *rms, const int16_t *samples, size_t count) {
    for (size_t i = 0; i < count; ++i) {
        double s = samples[i] / 32768.0;
        rms->squares += s * s;
    }
    rms->count += count;
}

static inline double EchoRootMeanSquare(EchoRMS rms) {
    return rms.count ? sqrt(rms.squares / rms.count) : 0;
}

typedef struct {
    double fast, slow, noise, lastBeat, lastUpdate;
    float level, beat;
} EchoEnvelope;

// Same fast/slow energy, adaptive threshold and time-based decay as AudioReactive.
static inline void EchoUpdateEnvelope(EchoEnvelope *e, double rms, double seconds) {
    e->fast += 0.5 * (rms - e->fast);
    e->slow += 0.05 * (rms - e->slow);
    double delta = fmax(0, e->fast - e->slow);
    e->noise += 0.02 * (delta - e->noise);
    e->level = (float)sqrt(rms);
    if (delta > 3 * (e->noise + 1e-9) && seconds - e->lastBeat > 0.120) {
        e->lastBeat = seconds;
        e->beat = 1;
        e->level = fminf(1, e->level + 0.08f);
    } else if (e->beat > 0) {
        e->beat *= (float)pow(0.90, fmax(0, seconds - e->lastUpdate) * 60);
    }
    e->lastUpdate = seconds;
}
