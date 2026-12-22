// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
// Native port of Parachute wake.WakeSpotter and audio.Vad, Apache 2.0.
// Input is local 16 kHz mono. Run the larger CTC model only on a keyword hit.
#include "Detector.h"
#include <limits.h>
#include <sherpa-onnx/c-api/c-api.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
struct SkyModels {
  const SherpaOnnxKeywordSpotter *kws;
  const SherpaOnnxOfflineRecognizer *asr;
  const SherpaOnnxVoiceActivityDetector *vad;
};

void sky_destroy(SkyModels *m) {
  if (!m)
    return;
  if (m->asr)
    SherpaOnnxDestroyOfflineRecognizer(m->asr);
  if (m->kws)
    SherpaOnnxDestroyKeywordSpotter(m->kws);
  if (m->vad)
    SherpaOnnxDestroyVoiceActivityDetector(m->vad);
  free(m);
}

SkyModels *sky_create(const char *directory) {
  SkyModels *m = calloc(1, sizeof(*m));
  if (!m || !directory) {
    free(m);
    return NULL;
  }
#define PATH(v, n)                                                             \
  char v[PATH_MAX];                                                            \
  if (snprintf(v, sizeof(v), "%s/%s", directory, n) >= (int)sizeof(v) ||       \
      access(v, R_OK))                                                         \
  goto fail
  PATH(silero, "silero_vad.onnx");
  PATH(enc, "encoder.onnx");
  PATH(dec, "decoder.onnx");
  PATH(join, "joiner.onnx");
  PATH(tokens, "tokens.txt");
  PATH(keys, "stream.txt");
  PATH(ctc, "parakeet.int8.onnx");
  PATH(ctctokens, "parakeet-tokens.txt");
#undef PATH
  SherpaOnnxVadModelConfig v = {0};
  v.silero_vad.model = silero;
  v.silero_vad.threshold = 0.46f;
  v.silero_vad.min_speech_duration = 0.12f;
  v.silero_vad.min_silence_duration = 0.2f;
  v.silero_vad.window_size = 512;
  v.silero_vad.max_speech_duration = 20;
  v.sample_rate = 16000;
  v.provider = "cpu";
  v.num_threads = 1;
  m->vad = SherpaOnnxCreateVoiceActivityDetector(&v, 30);
  if (!m->vad)
    goto fail;
  SherpaOnnxKeywordSpotterConfig k = {0};
  k.feat_config.sample_rate = 16000;
  k.feat_config.feature_dim = 80;
  k.model_config.transducer.encoder = enc;
  k.model_config.transducer.decoder = dec;
  k.model_config.transducer.joiner = join;
  k.model_config.tokens = tokens;
  k.model_config.provider = "cpu";
  k.model_config.num_threads = 1;
  k.keywords_file = keys; // One model, independent name and action streams.
  k.max_active_paths = 4;
  k.num_trailing_blanks = 1;
  k.keywords_threshold = 0.025f;
  k.keywords_score = 3.4f;
  m->kws = SherpaOnnxCreateKeywordSpotter(&k);
  if (!m->kws)
    goto fail;
  SherpaOnnxOfflineRecognizerConfig r = {0};
  r.feat_config.sample_rate = 16000;
  r.feat_config.feature_dim = 80;
  r.model_config.nemo_ctc.model = ctc;
  r.model_config.tokens = ctctokens;
  r.model_config.num_threads = 2;
  r.model_config.provider = "cpu";
  r.decoding_method = "greedy_search";
  m->asr = SherpaOnnxCreateOfflineRecognizer(&r);
  if (!m->asr)
    goto fail;
  return m;
fail:
  sky_destroy(m);
  return NULL;
}

int sky_voice(SkyModels *m, const float *frame) {
  SherpaOnnxVoiceActivityDetectorAcceptWaveform(m->vad, frame, 512);
  while (!SherpaOnnxVoiceActivityDetectorEmpty(m->vad))
    SherpaOnnxVoiceActivityDetectorPop(m->vad);
  return SherpaOnnxVoiceActivityDetectorDetected(m->vad);
}
void sky_reset(SkyModels *m) { SherpaOnnxVoiceActivityDetectorReset(m->vad); }

int sky_spot(SkyModels *m, const float *samples, int32_t count, float *onset,
             const char *keywords) {
  const SherpaOnnxOnlineStream *stream =
      SherpaOnnxCreateKeywordStreamWithKeywords(m->kws, keywords);
  if (!stream)
    return 0;
  static const float zeros[8000] = {0};
  SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, zeros, 8000);
  SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, samples, count);
  SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, zeros, 8000);
  SherpaOnnxOnlineStreamInputFinished(stream);
  int hit = 0;
  while (!hit && SherpaOnnxIsKeywordStreamReady(m->kws, stream)) {
    SherpaOnnxDecodeKeywordStream(m->kws, stream);
    const SherpaOnnxKeywordResult *result =
        SherpaOnnxGetKeywordResult(m->kws, stream);
    if (result) {
      hit = result->keyword && result->keyword[0];
      if (hit && onset && result->timestamps && result->count > 0)
        *onset = result->timestamps[0] - 0.5f;
      if (hit && strcmp(result->keyword, "start") == 0)
        hit = 2;
      if (hit && strcmp(result->keyword, "stop") == 0)
        hit = 3;
      SherpaOnnxDestroyKeywordResult(result);
    }
  }
  SherpaOnnxDestroyOnlineStream(stream);
  return hit;
}
char *sky_confirm(SkyModels *m, const float *samples, int32_t count) {
  const SherpaOnnxOfflineStream *stream = SherpaOnnxCreateOfflineStream(m->asr);
  if (!stream)
    return NULL;
  SherpaOnnxAcceptWaveformOffline(stream, 16000, samples, count);
  SherpaOnnxDecodeOfflineStream(m->asr, stream);
  const SherpaOnnxOfflineRecognizerResult *result =
      SherpaOnnxGetOfflineStreamResult(stream);
  char *copy = (result && result->text) ? strdup(result->text) : NULL;
  if (result)
    SherpaOnnxDestroyOfflineRecognizerResult(result);
  SherpaOnnxDestroyOfflineStream(stream);
  return copy;
}

#include <Accelerate/Accelerate.h>
#include <math.h>
#include <stdlib.h>
// The VAD retains silence before/after a short utterance. Estimate stationary
// background from the outer frames and do a Hann overlap-add pass for ambiguous
// action confirmation.
void sky_clean(const float *src, int n, float *dst, float amount) {
  enum { bin = 512, hop = 128 };
  float win[bin], pwr[bin] = {0}, r[bin], i[bin], prev[bin] = {0};
  DSPSplitComplex z = {r, i};
  FFTSetup fft = vDSP_create_fftsetup(9, kFFTRadix2);
  if (!fft || n < 4096) {
    if (fft)
      vDSP_destroy_fftsetup(fft);
    return;
  }
  for (int k = 0; k < bin; k++)
    win[k] = 0.5f - 0.5f * cosf(2.f * M_PI * k / bin);
  int count = 0;
  for (int s = 0; s + bin <= n; s += hop) {
    if (s > 1024 && s + bin < n - 2100)
      continue;
    for (int k = 0; k < bin; k++) {
      r[k] = src[s + k] * win[k];
      i[k] = 0;
    }
    vDSP_fft_zip(fft, &z, 1, 9, FFT_FORWARD);
    for (int k = 0; k < bin; k++)
      pwr[k] += r[k] * r[k] + i[k] * i[k];
    ++count;
  }
  for (int s = 0; s + bin <= n; s += hop) {
    for (int k = 0; k < bin; k++) {
      r[k] = src[s + k] * win[k];
      i[k] = 0;
    }
    vDSP_fft_zip(fft, &z, 1, 9, FFT_FORWARD);
    for (int k = 0; k < bin; k++) {
      float xx = r[k] * r[k] + i[k] * i[k];
      float ratio = pwr[k] / (count * xx + 1e-14f);
      float gain = sqrtf(fmaxf(.03f, 1.f - amount * ratio));
      gain = prev[k] * .25f + .75f * gain;
      prev[k] = gain;
      r[k] *= gain;
      i[k] *= gain;
    }
    vDSP_fft_zip(fft, &z, 1, 9, FFT_INVERSE);
    for (int k = 0; k < bin; k++)
      dst[s + k] += win[k] * r[k] / (1.5f * bin);
  }
  vDSP_destroy_fftsetup(fft);
}
