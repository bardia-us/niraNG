// Copyright 2026, Rebar Ahmad. Licensed under the package's MIT License.
// Copyright 2026, Sebastian Degenaar for pixel-innovations.com (liquid_glass_widgets)
//
// SPDX-License-Identifier: MIT
//
// Two separable passes. Precompute normalized Gaussian weights at fixed
// multiples of sigma. Wider regions change sample spacing, not tap count.
// Keep the full fade and clamp at texture edges to avoid dark seams.

#include <flutter/runtime_effect.glsl>
#include "gles_compat.glsl"

uniform vec2 uSize;          // 0,1  bound-texture size, device px (engine)
uniform float uMaxSigma;     // 2    sigma at the strong edge, device px
uniform float uFalloff;      // 3    gradient gamma
uniform float uDirection;    // 4    strong edge: 0 top,1 bottom,2 left,3 right
uniform float uAxis;         // 5    blur axis: 0 = X (horizontal), 1 = Y (vertical)
uniform vec2 uRegionOriginPx;// 6,7  region top-left, device px
uniform vec2 uRegionSizePx;  // 8,9  region size, device px
uniform sampler2D uTexture;  //      input (backdrop for pass 1, pass-1 out for pass 2)

out vec4 fragColor;

void main() {
  // Gradient sigma from the fragment's position within the region.
  vec2 rn = clamp(
      (FlutterFragCoord().xy - uRegionOriginPx) / uRegionSizePx, 0.0, 1.0);
  float g;
  if (uDirection < 0.5)      g = rn.y;        // strong TOP
  else if (uDirection < 1.5) g = 1.0 - rn.y;  // strong BOTTOM
  else if (uDirection < 2.5) g = rn.x;        // strong LEFT
  else                       g = 1.0 - rn.x;  // strong RIGHT
  float sigma = uMaxSigma * pow(1.0 - g, uFalloff);

  // Screen-normalised sampling UV. Pre-3.46 GLES captured the backdrop
  // y-flipped; 3.46+ stores it top-down like every other backend. See
  // gles_compat.glsl.
  vec2 uv = FlutterFragCoord().xy / uSize;
#ifdef LGR_GLES_FLIP_SAMPLE_Y
  uv.y = 1.0 - uv.y;
#endif

  vec2 stepUV = (uAxis < 0.5) ? vec2(sigma / uSize.x, 0.0) : vec2(0.0, sigma / uSize.y);
  vec2 lo = 0.5 / uSize;
  vec2 hi = vec2(1.0) - lo;
  // Pair adjacent Gaussian taps 1+2 through 9+10 at their weighted
  // centroids. At sigma 4.6 the 11 linear reads cover 21 contiguous pixels.
  vec4 c = texture(uTexture, uv) * 0.0886946498;
  c += (texture(uTexture, clamp(uv + stepUV * 0.3222359349, lo, hi)) +
        texture(uTexture, clamp(uv - stepUV * 0.3222359349, lo, hi))) * 0.1673188112;
  c += (texture(uTexture, clamp(uv + stepUV * 0.7519005250, lo, hi)) +
        texture(uTexture, clamp(uv - stepUV * 0.7519005250, lo, hi))) * 0.1324750266;
  c += (texture(uTexture, clamp(uv + stepUV * 1.1816048470, lo, hi)) +
        texture(uTexture, clamp(uv - stepUV * 1.1816048470, lo, hi))) * 0.0870139749;
  c += (texture(uTexture, clamp(uv + stepUV * 1.6113707783, lo, hi)) +
        texture(uTexture, clamp(uv - stepUV * 1.6113707783, lo, hi))) * 0.0474132981;
  c += (texture(uTexture, clamp(uv + stepUV * 2.0412191287, lo, hi)) +
        texture(uTexture, clamp(uv - stepUV * 2.0412191287, lo, hi))) * 0.0214315643;
  fragColor = c;
}
