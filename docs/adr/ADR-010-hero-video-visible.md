# ADR-010: Keep the hero video in the DOM and visible

- **Status:** Accepted
- **Date:** 2026-11-07 (owner-approved; investors)

## Context

The hero `<video id="dzHeroVideo">` was a candidate for removal or hiding during
Lighthouse / PageSpeed work. It is a deliberate part of the `dreamseed.online`
investor experience, not an optional decoration.

## Decision

The video must stay **in the DOM and visible**. Never remove it and never set
`hidden`, `display:none` or `opacity:0` on it. The frozen behaviour is: paused,
`preload="none"`, no `autoplay`, `data-ds-autoplay="0"`, a static poster, and
playback starts on the first scroll, click, touch or keydown. Any change to the
element or its gesture behaviour requires asking the owner first.

## Consequences

- The hero stays a cost in Lighthouse/PSI metrics — optimize below-fold images,
  the map, fonts and CSS instead of sacrificing the video.
- The gesture-start behaviour is frozen; do not "fix" it as a performance or
  autoplay regression without an explicit owner decision.
