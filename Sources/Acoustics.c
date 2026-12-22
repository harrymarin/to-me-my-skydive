// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
// Speaker-adapted command matching. No identifiers, transcripts, or recordings.
// Frames use 25 ms Hann windows, 10 ms steps, 32 mel bands and a 20 ms
// embedding stride. The template and query use exactly the same code path.
#include "Detector.h"
#include <Accelerate/Accelerate.h>
#include <math.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum {
  FFTN = 512,
  WINDOW = 400,
  HOP = 160,
  MEL = 32,
  C = 16,
  D = 32,
  MAXRAW = 320,
  MAXFEAT = 160
};
static inline float constrain(float v, float a, float b) {
  return fminf(b, fmaxf(a, v));
}

// Estimate energy in a narrow peak as well as broadband RMS. The peak
// changes less than RMS when a quiet voice is mixed with steady fan noise.
static float levelHann[HOP];
static FFTSetup levelFFT;
static pthread_once_t setupOnce = PTHREAD_ONCE_INIT;
static void levelSetup(void) {
  levelFFT = vDSP_create_fftsetup(8, kFFTRadix2);
  for (int j = 0; j < HOP; ++j)
    levelHann[j] = 0.5f - 0.5f * cosf(j * (float)(2 * M_PI) / (HOP - 1));
}
float sky_level(const float *src, int32_t n) {
  if (!src || n <= 0)
    return -120.f;
  double sum = 0, sq = 0;
  for (int j = 0; j < n; ++j) {
    const double f = src[j];
    sum += f;
    sq += f * f;
  }
  float rms = 10.f * log10f(fmaxf(1e-12f, (float)((sq - sum * sum / n) / n)));
  if (n != HOP || rms < -98.f)
    return rms;
  pthread_once(&setupOnce, levelSetup);
  if (!levelFFT)
    return rms;
  float real[256] = {0}, imag[256] = {0}, peak = 0, mean = (float)(sum / n);
  DSPSplitComplex buf = {real, imag};
  for (int j = 0; j < HOP; ++j)
    real[j] = (src[j] - mean) * levelHann[j];
  vDSP_fft_zip(levelFFT, &buf, 1, 8, FFT_FORWARD);
  for (int j = 3; j <= 108; ++j)
    real[j] = real[j] * real[j] + imag[j] * imag[j];
  for (int j = 7; j <= 106; ++j)
    peak = fmaxf(peak, real[j] + real[j + 1] + real[j + 2]);
  float tone = 10.f * log10f(fmaxf(1e-12f, peak / 7550.f));
  return tone * .78f + rms * .22f;
}

int sky_shape(const float *src, int32_t samples, int8_t *dst,
              int32_t capacity) {
  if (!src || !dst || samples < WINDOW + HOP * 15 || samples > 51200 ||
      capacity < D)
    return 0;
  int n = 1 + (samples - WINDOW) / HOP;
  if (n > MAXRAW)
    return 0;
  float bands[MAXRAW][MEL], tops[MAXRAW], coeff[MAXRAW][C];
  float bandtop[MEL], center[MEL] = {0}, window[WINDOW], edges[MEL + 2],
                      basis[C - 1][MEL];
  float real[FFTN], imag[FFTN];
  int first[MEL], after[MEL];
  DSPSplitComplex buf = {real, imag};
  FFTSetup fft = vDSP_create_fftsetup(9, kFFTRadix2);
  if (!fft)
    return 0;
  for (int j = 0; j < WINDOW; ++j)
    window[j] = 0.5f - 0.5f * cosf(j * (float)(2 * M_PI) / (WINDOW - 1));
  for (int j = 0; j < MEL + 2; ++j)
    edges[j] = 700.f * (1.2f * powf(11.5f / 1.2f, (float)j / (MEL + 1)) - 1) *
               FFTN / 16000.f;
  for (int j = 0; j < MEL; ++j) {
    first[j] = (int)ceilf(edges[j]);
    after[j] = (int)ceilf(edges[j + 2]);
    bandtop[j] = -120;
    for (int i = 0; i < C - 1; ++i)
      basis[i][j] =
          sqrtf(2.f / MEL) * cosf((float)M_PI * (j + 0.5f) * (i + 1) / MEL);
  }
  float top = -120;
  for (int i = 0; i < n; ++i) {
    const float *p = src + i * HOP;
    float mean = 0;
    for (int j = 0; j < WINDOW; ++j)
      mean += p[j];
    mean /= WINDOW;
    for (int j = 0; j < WINDOW; ++j)
      real[j] = (p[j] - mean) * window[j];
    memset(real + WINDOW, 0, (FFTN - WINDOW) * sizeof(float));
    memset(imag, 0, sizeof(imag));
    vDSP_fft_zip(fft, &buf, 1, 9, FFT_FORWARD);
    for (int j = 0; j < FFTN / 2; ++j)
      real[j] = real[j] * real[j] + imag[j] * imag[j];
    tops[i] = -120;
    for (int j = 0; j < MEL; ++j) {
      float lo = edges[j], mid = edges[j + 1], hi = edges[j + 2], sum = 0;
      for (int k = first[j]; k < after[j]; ++k)
        sum += real[k] * fminf((k - lo) / (mid - lo), (hi - k) / (hi - mid));
      const float db = 10.f * log10f(fmaxf(sum, 1e-12f));
      bands[i][j] = db;
      bandtop[j] = fmaxf(bandtop[j], db);
      tops[i] = fmaxf(tops[i], db);
    }
    top = fmaxf(top, tops[i]);
  }
  vDSP_destroy_fftsetup(fft);
  if (top < -52.f || !isfinite(top))
    return 0;
  int active = 0, start = n, end = -1;
  for (int i = 0; i < n; ++i) {
    float m = 0;
    for (int j = 0; j < MEL; ++j) {
      bands[i][j] = fmaxf(-29.f, bands[i][j] - fmaxf(bandtop[j], top - 20.f));
      m += bands[i][j];
    }
    for (int j = 0; j < MEL; ++j)
      bands[i][j] -= m / MEL;
    if (tops[i] > top - 18.f) {
      if (i < start)
        start = i;
      end = i;
      ++active;
      for (int j = 0; j < MEL; ++j)
        center[j] += bands[i][j];
    }
  }
  if (active < 14)
    return 0;
  start = start > 2 ? start - 2 : 0;
  end = end + 3 < n ? end + 3 : n;
  if (end - start < 25 || ((end - start + 1) / 2) * D > capacity)
    return 0;
  for (int i = 0; i < n; ++i) {
    float power = 0;
    for (int j = 0; j < MEL; ++j)
      bands[i][j] -= 0.65f * center[j] / active;
    for (int j = 0; j < C - 1; ++j) {
      float x = 0;
      for (int k = 0; k < MEL; ++k)
        x += bands[i][k] * basis[j][k];
      coeff[i][j] = x;
    }
    coeff[i][C - 1] = 1.35f * constrain(tops[i] - top + 12.f, -12.f, 8.f);
    for (int j = 0; j < C; ++j)
      power += coeff[i][j] * coeff[i][j];
    float scale = 1.f / fmaxf(20.f, sqrtf(power));
    for (int j = 0; j < C; ++j)
      coeff[i][j] *= scale;
  }
  int pos = 0;
  for (int i = start; i < end; i += 2) {
    int f = i + 2 < n ? i + 2 : n - 1, b = i >= 2 ? i - 2 : 0;
    for (int j = 0; j < C; ++j) {
      dst[pos + j] = (int8_t)lrintf(constrain(120.f * coeff[i][j], -127, 127));
      dst[pos + C + j] = (int8_t)lrintf(
          constrain(45.6f * (coeff[f][j] - coeff[b][j]), -127, 127));
    }
    pos += D;
  }
  return pos;
}

float sky_distance(const int8_t *a, int32_t na, const int8_t *b, int32_t nb) {
  if (!a || !b || na % D || nb % D || na < D || nb < D || na > MAXFEAT * D ||
      nb > MAXFEAT * D)
    return 4;
  int n = na / D, m = nb / D;
  if (n * 100 < m * 55 || m * 100 < n * 55)
    return 4;
  float row[2][MAXFEAT + 1];
  for (int j = 0; j <= m; ++j)
    row[0][j] = 10000;
  row[0][0] = 0;
  for (int i = 1; i <= n; ++i) {
    int s = (int)((float)i * m / n - m * 0.25f - 1),
        e = (int)((float)i * m / n + m * 0.25f + 1);
    if (s < 1)
      s = 1;
    if (e > m)
      e = m;
    float *last = row[(i - 1) & 1], *now = row[i & 1];
    for (int j = 0; j < s; ++j)
      now[j] = 10000;
    for (int j = e + 1; j <= m; ++j)
      now[j] = 10000;
    const int8_t *p = a + (i - 1) * D;
    for (int j = s; j <= e; ++j) {
      const int8_t *q = b + (j - 1) * D;
      int cost = 0;
      for (int k = 0; k < D; ++k) {
        int diff = p[k] - q[k];
        cost += diff * diff;
      }
      float d = cost / 14400.f;
      now[j] =
          fminf(last[j - 1] + 2 * d, fminf(last[j], now[j - 1]) + d + .16f);
    }
  }
  return row[n & 1][m] / (n + m);
}
