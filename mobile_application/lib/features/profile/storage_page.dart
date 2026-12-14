import 'package:flutter/material.dart';
import '../../services/storage_maintenance.dart';

class StoragePage extends StatefulWidget {
  const StoragePage({super.key});
  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<StoragePage> {
  Future<Map<String, int>> _sizes = StorageMaintenance.measure();
  bool _busy = false;
  String _size(int n) => n == 0
      ? '0 B'
      : n < 1000
      ? '$n B'
      : n < 1000000
      ? '${(n / 1000).toStringAsFixed(1)} KB'
      : '${(n / 1000000).toStringAsFixed(1)} MB';
  Future<void> _clear() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Clear cached audio?'),
        content: const Text(
          'Voice clips and spoken replies will no longer replay. Messages, transcripts, journals and pending recordings stay on this phone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Clear audio'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await StorageMaintenance.clear();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not clear all cached audio.')),
        );
      }
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _sizes = StorageMaintenance.measure();
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Storage & data')),
    body: SafeArea(
      child: FutureBuilder<Map<String, int>>(
        future: _sizes,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: TextButton(
                onPressed: () =>
                    setState(() => _sizes = StorageMaintenance.measure()),
                child: const Text('Retry storage check'),
              ),
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final sizes = snapshot.data!;
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                'On this device',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              const Text(
                'Journal and chat sizes reflect saved content. Android also counts database space and other app files.',
              ),
              const SizedBox(height: 18),
              Card(
                child: Column(
                  children: [
                    for (final item in sizes.entries)
                      ListTile(
                        title: Text(item.key),
                        trailing: Text(_size(item.value)),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Older audio clips are removed when the cache reaches 80 MB. Pending journals are stored separately.',
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _busy || sizes['Cached audio'] == 0 ? null : _clear,
                icon: const Icon(Icons.cleaning_services_outlined),
                label: const Text('Clear cached audio'),
              ),
              const SizedBox(height: 16),
              const Text(
                'Offline models include the emotion pack, Whisper and camera files, including separate downloads. Manage them in Permissions & privacy.',
              ),
            ],
          );
        },
      ),
    ),
  );
}
