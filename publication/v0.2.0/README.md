# Solace v0.2.0

Solace is a local-first Android journal with an optional self-hosted companion. Start with a text entry, revisit it from your journal and explore your patterns without setting up a server or account.

**Upgrading from 0.1.1?** The previous public Android ARM64 build and this release use different signing certificates. Android will refuse an in-place update. Keep your existing installation if you need its data. Uninstalling clears local data. **Save a copy excludes private journals** and cannot move them to a new installation. Do not uninstall expecting a complete restore.

## Changes

- Emotion estimation now runs on the device when authorized models and consent are available. Journal recordings have no server inference fallback.
- Private entries stay out of emotion processing. Local readings and sharing chat tone with the companion have separate controls.
- Personal deployments support QR pairing for chat, calls and optional language tasks. Managed authentication is optional.
- Updated onboarding, privacy controls, journal details and Insights make the local and connected workflows easier to distinguish.

## Installation and limitations

Download the signed Android APK and compare its SHA-256 with SHA256SUMS. Android may ask for permission to install apps from this source. The universal APK includes multiple processor architectures. The signing certificate SHA-256 is 18ad170fb575dbd27fabfcaa42a5cf1891b41aaaea12d60cc93e353da1bc35d0.

The [release source](https://github.com/narukami00/Multimodal_Mental_Health_Companion/tree/v0.2.0) contains the Android app and self-hosting guide. The Android APK is the only file needed for installation. The notices archive contains third-party attributions.

Text journaling works without any model download. Standalone Whisper supports offline transcription. The restricted Edge 04 model weights are excluded. Installing this release does not grant access to emotion estimates. Connecting a companion sends chat or call content to the paired host. The demo uses simulated replies. Solace is a reflection tool and does not diagnose medical conditions.
