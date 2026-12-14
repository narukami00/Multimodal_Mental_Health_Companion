import 'package:flutter/material.dart';
import '../../services/edge_pack.dart';
import '../../services/phone_speech.dart';
import '../../services/model_pack_store.dart';
import '../models/on_device_model_widgets.dart';

class EdgeSetting extends StatelessWidget {
  const EdgeSetting({
    this.speech,
    this.legacyFace,
    this.showLegacy = false,
    super.key,
  });
  final ModelPackStore? speech;
  final ModelPackStore? legacyFace;
  final bool showLegacy;

  Widget _legacy(ModelPackStore store, String name) => ListenableBuilder(
    listenable: store,
    builder: (context, _) => FutureBuilder<bool>(
      future: store.isInstalled(),
      builder: (context, state) {
        if (state.data != true) return const SizedBox.shrink();
        return TextButton(
          onPressed: () async {
            if (await confirmRemoveModel(
              context,
              title: 'Remove $name?',
              body:
                  'Only the separate download will be removed. Your journals and research pack stay here.',
            )) {
              await store.remove();
            }
          },
          child: Text('Remove $name'),
        );
      },
    ),
  );

  Future<void> _download(BuildContext context) async {
    var input = '';
    final access = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Install research models?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '268 MB from a private Hugging Face repository. Authorized researchers can use a read-only token for this download or install via USB. Installation grants no reading permissions.',
              ),
              const SizedBox(height: 12),
              TextField(
                onChanged: (value) => input = value,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Hugging Face read token',
                ),
                onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, input.trim()),
            child: const Text('Download'),
          ),
        ],
      ),
    );
    input = '';
    if (access == null) return;
    final pack = EdgePack.instance;
    await pack.install(access);
  }

  @override
  Widget build(BuildContext context) {
    final pack = EdgePack.instance;
    return ListenableBuilder(
      listenable: pack,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ListTile(
            contentPadding: EdgeInsets.zero,
            key: ValueKey('offline-emotion'),
            title: Text('On-device models'),
            subtitle: Text(
              'The research pack includes English Whisper and emotion estimates. It requires approved access. Whisper alone is available without a research account. Installation grants no permissions.',
            ),
          ),
          if (!pack.supported) const Text('Currently available on Android.'),
          if (pack.busy) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(value: pack.progress),
            TextButton(
              onPressed: pack.cancel,
              child: Text(
                'Cancel download · ${(pack.progress * 100).round()}%',
              ),
            ),
          ] else ...[
            if (pack.error != null)
              Text(
                pack.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (pack.ready)
              const Text('Installed · Edge 04 · 268 MB')
            else if (pack.supported)
              TextButton(
                onPressed: () => _download(context),
                child: Text(
                  pack.partial
                      ? 'Resume installation'
                      : 'Install research models · 268 MB',
                ),
              ),
            if (pack.partial || pack.ready)
              TextButton(
                onPressed: () async {
                  final remove = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Remove these models?'),
                      content: const Text(
                        'Saved entries stay here. Reinstalling this pack requires research access. Standalone Whisper can still transcribe speech without it.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('Cancel'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Remove'),
                        ),
                      ],
                    ),
                  );
                  if (remove == true) await pack.remove();
                },
                child: Text(
                  pack.ready
                      ? 'Remove research pack'
                      : 'Remove incomplete download',
                ),
              ),
          ],
          if (!pack.ready && !pack.busy && (pack.supported || speech != null))
            OnDeviceModelCard(
              store: speech ?? PhoneSpeech.store,
              keyPrefix: 'speech-model',
              title: 'Offline transcription',
              what:
                  'Use voice messages and spoken journals without the research pack. No emotion estimates.',
              sizeText: 'Whisper (English) · 161 MB from Hugging Face',
              removeTitle: 'Remove standalone Whisper?',
              removeBody:
                  'Spoken entries need a speech model. Saved words stay here.',
            ),
          if (showLegacy && (pack.supported || legacyFace != null)) ...[
            if (pack.ready)
              _legacy(speech ?? PhoneSpeech.store, 'standalone Whisper'),
            _legacy(legacyFace ?? PhoneFace.store, 'older camera models'),
          ],
          const SizedBox(height: 14),
        ],
      ),
    );
  }
}
