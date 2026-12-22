// SPDX-License-Identifier: Apache-2.0
// Modified for To me, my skydive, a native adaptation of Parachute v0.3.0. See NOTICE.
#pragma once
#include <stdint.h>
typedef struct SkyModels SkyModels;
SkyModels *sky_create(const char *directory);
void sky_destroy(SkyModels *models);
int sky_voice(SkyModels *models, const float *frame);
void sky_reset(SkyModels *models);
int sky_spot(SkyModels *models, const float *samples, int32_t count,
             float *onset, const char *keywords);
char *sky_confirm(SkyModels *models, const float *samples, int32_t count);
void sky_clean(const float *src, int n, float *dst, float amount);

// 16 kHz, mono. The feature stream holds normalized, quantized cepstra and
// deltas, not PCM. A probe is always one whole command.
int sky_shape(const float *src, int32_t samples, int8_t *dst, int32_t capacity);
float sky_distance(const int8_t *a, int32_t na, const int8_t *b, int32_t nb);
float sky_level(const float *src, int32_t samples);
