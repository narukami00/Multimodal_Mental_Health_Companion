# Android offline emotion preview

The optional pack runs on the phone. Desktop benchmarks do not establish Android accuracy or latency.

## Distribution

[Private Hugging Face repository](https://huggingface.co/RRA1011/solace-edge-emotion-04/tree/e5233de977ee18fd391324b4851e81c2063d806b) owned by RRA1011. The Android asset [edge04.json](../../assets/edge04.json) pins the eleven payload files by size and SHA-256 and contains label order and temperatures. The remote manifest is for reference. The app reads its bundled copy. The 268 MB pack is independent of the older speech and face downloads, which may consume additional space.

- Emotion inference is local-only. **Permissions & privacy → On-device models** manages installation and removal. Granting access to the microphone, local readings, camera and chat hints is separate from installation.
- The public source distribution includes a manifest, no research weights. Keep the private pack out of release APKs, public download URLs and CI artifacts pending redistribution clearance. A private repository alone does not establish permission. Standalone Whisper allows transcription without access to the research pack.
- For direct download use a repository-scoped read-only Hugging Face token on the phone. The app does not persist the token. Never put it in Dart, Gradle, build flags, logs or commits. Do not make the model public until redistribution rights have been reviewed.
- For manual preview with a release or debug build, install over the existing signed app without clearing data. Close the app before staging. From mobile_application run the following with one authorized phone. The helper stages the eleven pinned files in the app-specific external files/edge04-usb folder. It verifies hashes before renaming. On startup Solace copies each file into private storage, verifies its hash again, then deletes the transfer copy. Restart the app, check the installed pack and choose the local permissions. Staging does not opt anyone in.

~~~powershell
pwsh -File .\tool\stage_edge04.ps1
~~~

For a standalone checkout always pass the bundle location explicitly. To restore that bundle on another machine use the authenticated HF CLI.

~~~powershell
hf download RRA1011/solace-edge-emotion-04 --revision e5233de977ee18fd391324b4851e81c2063d806b --local-dir .\build\edge04
pwsh -File .\tool\stage_edge04.ps1 -Bundle .\build\edge04
~~~

## Routing and boundaries

- JournalAnalysisClient has no network transport. Private entries bypass inference. Earlier results remain unchanged. Text entries without readings can be read later on request. No new journal upload jobs are created. Older pending recordings recover locally on startup, resume or model/permission changes. Unsuccessful attempts retain their audio.
- The existing on-device face and Whisper implementations feed local fusion. Kotlin loads the three ONNX graphs on a serial executor. Dart calibrates and pools probabilities. Video uses timestamped face measurements in the corresponding PCM windows. A separate expression estimate uses the same heads with mask [0,0,1] and zero audio and text inputs. These display-only probabilities have no face-only calibration. Live hints, the expression timeline, the playground and the camera in calls use this route with both permissions. Three usable frames are required per pooled estimate and two live moments for a face timeline. No additional pack files are required.
- New and saved chat messages are read on-device. With separate chat tone permission, the app may include a single optional tone_hint label for new messages only. No scores, journal readings or camera measurements are included in that hint. The confidence floor (0.65) and wait budget (900 ms) are provisional UX choices. Conversation history, shared moments and background LLM work have separate rules.
- Voice notes send transcribed words. Calls stream audio for speech and replies. Local call estimates use the returned transcript and a bounded in-memory microphone window when available. Camera estimates are shown separately. Every session.configure disables server emotion and face processing.

## Validation checklist

1. Run Flutter analysis, the new edge_emotion_test.dart and the full existing suite. Then build with the existing signing identity, application ID and external Gradle cache. If the installed signature differs, stop before replacing anything. Never uninstall to resolve a signature mismatch.
2. Verify counts, private flags, reviewed moods, pending recordings and chat history before and after update. Test both the gated download and USB staging. Interrupt installation and check integrity failure, repair and removal.
3. Confirm airplane-mode startup, local reanalysis, new journals in all three modes, optional camera, private entries, consent withdrawal, empty ASR, queued recordings and saved chat breakdowns. Verify no journal requests or face uploads. Verify that removing the pack, reconnecting and revoking permissions cannot enable remote readings. Check opt-in tone context at the companion prompt boundary.
4. Compare native mel values, token IDs, embeddings and head outputs with the desktop reader. Include punctuation, Unicode, silence, clipped audio, noisy rooms and long entries. Profile Android cold startup, resident memory, UI stalls, native crashes and battery. The Kotlin tokenizer is a manual WordPiece implementation. Numerical parity is unverified.
