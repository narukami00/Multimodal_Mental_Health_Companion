# Solace

An Android journal with optional self-hosted chat and calls. You can write, review and manage entries without an account, companion server or research model.

[What's new in 0.2.0](publication/v0.2.0/README.md) | [Android](mobile_application/README.md) | [Personal server](companion_server/README.md)

## Try it in three steps

1. Read the [upgrade warning](publication/v0.2.0/README.md) before changing an existing installation. Install the signed APK from the release or follow the Android guide. Choose local use, write a fictional text entry, close the app and reopen the journal. Inspect its date and open Insights.
2. For optional chat, install Python 3.11 and run the following command from the repository root. The first launch installs dependencies. Follow the personal server guide to pair the phone over private HTTPS. The demo simulates replies and speech.

~~~sh
python scripts/start_personal.py --demo
~~~

3. Stop the demo. Confirm that local entries remain accessible. For live models, follow the server guide and allow space for additional downloads. Chat and call content goes to your paired host. Managed Firebase authentication is optional.

## What the public build supports

Standalone Whisper enables local transcription. Emotion and expression estimates require separate authorization and the [Edge 04 pack](mobile_application/tool/edge04/README.md). No weights or training data are distributed here. If you lack access, record this feature as unavailable. The companion cannot substitute for the local emotion model. Solace is intended for reflection, not diagnosis.

## Source and verification

The Flutter app lives in mobile_application, the optional FastAPI service in companion_server and its local setup panel in solace_control. With Flutter and the Android SDK installed, use a Python 3.11 virtual environment and run these commands at the root.

~~~sh
python -m pip install -r companion_server/requirements-ci.txt
python scripts/verify_release.py
~~~

The public snapshot omits historical teacher services, training experiments, evaluation transcripts, design screenshots and face fixtures of unconfirmed provenance with their corresponding test. The verifier's optional legacy checks require the separate research workspace. CI also checks the mock Compose configuration.

See [citation metadata](CITATION.cff), the [MIT license](LICENSE) and [ONNX bridge notices](mobile_application/third_party/onnxruntime/README.md). Third-party dependencies and separately downloaded models retain their own terms.
