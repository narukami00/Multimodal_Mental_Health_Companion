import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/companion_server_config.dart';
import '../../core/widgets/visual_kit.dart';
import '../../services/companion_websocket_service.dart';

/// The voices the server currently offers, as (id, short name).
const connectionVoices = [
  ('af_heart', 'Heart'),
  ('af_bella', 'Bella'),
  ('af_sarah', 'Sarah'),
  ('am_michael', 'Michael'),
];

/// Parsed host + port extracted from a `solace://connect?url=...` pairing link,
/// an `https://` Tailscale/organization URL, or a localhost/IP address.
class ParsedServerEndpoint {
  const ParsedServerEndpoint({required this.host, required this.port});

  final String host;
  final int port;
}

/// Parses clipboard or manual input into a clean `(host, port)` pair compatible
/// with [CompanionTransportPolicy] and the Solace Server Control Panel.
ParsedServerEndpoint? parseServerPairingInput(
  String raw, {
  int? fallbackPort,
}) {
  var text = raw.trim();
  if (text.isEmpty) return null;

  // Unwrap `solace://connect?url=<encoded>` links copied from the Control Panel.
  if (text.toLowerCase().startsWith('solace://')) {
    final parsed = Uri.tryParse(text);
    final inner = parsed?.queryParameters['url']?.trim();
    if (inner == null || inner.isEmpty) return null;
    text = inner;
  }

  // Normalize explicit http(s):// or ws(s):// URLs.
  if (text.contains('://')) {
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'https' || scheme == 'wss') {
      final port = uri.hasPort ? uri.port : CompanionServerConfig.defaultHttpsPort;
      return ParsedServerEndpoint(host: 'https://${uri.host}', port: port);
    }
    if (scheme == 'http' || scheme == 'ws') {
      final port = uri.hasPort ? uri.port : (fallbackPort ?? CompanionServerConfig.defaultPort);
      final isLoopback = uri.host == '127.0.0.1' || uri.host == 'localhost' || uri.host == '::1';
      return ParsedServerEndpoint(
        host: isLoopback ? uri.host : 'http://${uri.host}',
        port: port,
      );
    }
    return null;
  }

  // Strip accidental trailing slashes on bare hosts.
  text = text.replaceAll(RegExp(r'/+$'), '');
  if (text.isEmpty || text.contains(RegExp(r'\s'))) return null;

  // Handle host:port format (IPv4 or hostname).
  String hostPart = text;
  int? explicitPort;
  final colonIdx = text.lastIndexOf(':');
  if (colonIdx > 0 && !text.contains('[')) {
    final maybePort = int.tryParse(text.substring(colonIdx + 1));
    if (maybePort != null && maybePort > 0 && maybePort <= 65535) {
      hostPart = text.substring(0, colonIdx);
      explicitPort = maybePort;
    }
  }

  // Bare Tailscale MagicDNS hostnames (`*.ts.net`) always use HTTPS on 443.
  if (hostPart.toLowerCase().endsWith('.ts.net')) {
    return ParsedServerEndpoint(
      host: 'https://$hostPart',
      port: explicitPort ?? CompanionServerConfig.defaultHttpsPort,
    );
  }

  return ParsedServerEndpoint(
    host: hostPart,
    port: explicitPort ?? (fallbackPort ?? CompanionServerConfig.defaultPort),
  );
}

/// Where Sol's server is, whether it is reachable, and how Sol speaks.
///
/// Built to survive the keyboard: the whole sheet scrolls and is capped to the
/// screen, so opening it while the keyboard is still going down never overflows.
/// Aligns with the desktop Solace Server Control Panel (Tailscale HTTPS :443,
/// one-tap pairing links, and USB cable fallback).
class ConnectionSheetView extends StatefulWidget {
  const ConnectionSheetView({
    required this.initialHost,
    required this.initialPort,
    required this.status,
    required this.latencyMs,
    required this.ttsEnabled,
    required this.voiceId,
    required this.onConnect,
    required this.onDisconnect,
    required this.onPing,
    required this.onTtsChanged,
    required this.onVoiceChanged,
    this.errorMessage,
    this.readClipboard,
    super.key,
  });

  final String initialHost;
  final int initialPort;
  final CompanionConnectionStatus status;
  final int? latencyMs;
  final String? errorMessage;
  final bool ttsEnabled;
  final String voiceId;

  final void Function(String host, int port) onConnect;
  final VoidCallback onDisconnect;
  final VoidCallback onPing;
  final ValueChanged<bool> onTtsChanged;
  final ValueChanged<String> onVoiceChanged;

  /// Optional test hook overriding system clipboard reads.
  final Future<String?> Function()? readClipboard;

  @override
  State<ConnectionSheetView> createState() => _ConnectionSheetViewState();
}

class _Route {
  const _Route(
    this.icon,
    this.title,
    this.host,
    this.port, {
    required this.subtitle,
    this.note,
  });

  final IconData icon;
  final String title;
  final String host;
  final int port;
  final String subtitle;
  final String? note;
}

class _ConnectionSheetViewState extends State<ConnectionSheetView> {
  late final TextEditingController _host = TextEditingController(text: widget.initialHost);
  late final TextEditingController _port = TextEditingController(text: widget.initialPort.toString());
  String? _pasteNotice;
  bool _pasteIsError = false;

  static const _routes = [
    _Route(
      Icons.lock_outline_rounded,
      'Tailscale HTTPS',
      CompanionServerConfig.defaultTailscaleHttps,
      CompanionServerConfig.defaultHttpsPort,
      subtitle: '${CompanionServerConfig.defaultMagicDns} · Port 443',
      note: 'Recommended',
    ),
    _Route(
      Icons.usb_rounded,
      'USB cable',
      CompanionServerConfig.defaultLocalhost,
      CompanionServerConfig.defaultPort,
      subtitle: '127.0.0.1 · Port 8000 (adb reverse)',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _host.addListener(_changed);
    _port.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _host.removeListener(_changed);
    _port.removeListener(_changed);
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  bool get _connected => widget.status == CompanionConnectionStatus.connected;
  bool get _connecting => widget.status == CompanionConnectionStatus.connecting;
  bool get _failed => widget.status == CompanionConnectionStatus.error;

  void _connect() {
    FocusScope.of(context).unfocus();
    final rawHost = _host.text.trim();
    final typedPort = int.tryParse(_port.text.trim());
    final parsed = parseServerPairingInput(rawHost, fallbackPort: typedPort);
    if (parsed != null) {
      var port = parsed.port;
      // Preserve an explicit custom port if the user edited the port field directly
      // (unless the user pasted an HTTPS URL while the port was still the old 8000 default).
      if (typedPort != null &&
          typedPort != CompanionServerConfig.defaultPort &&
          !rawHost.toLowerCase().startsWith('solace://')) {
        port = typedPort;
      }
      _host.text = parsed.host;
      _port.text = port.toString();
      widget.onConnect(parsed.host, port);
      return;
    }
    widget.onConnect(
      CompanionServerConfig.defaultTailscaleHttps,
      CompanionServerConfig.defaultHttpsPort,
    );
  }

  Future<void> _pastePairingLink() async {
    FocusScope.of(context).unfocus();
    String? clip;
    if (widget.readClipboard != null) {
      clip = await widget.readClipboard!();
    } else {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      clip = data?.text;
    }
    if (!mounted) return;
    final parsed = clip == null ? null : parseServerPairingInput(clip);
    if (parsed == null) {
      setState(() {
        _pasteIsError = true;
        _pasteNotice = 'Clipboard does not contain a Solace server URL or pairing link.';
      });
      return;
    }
    setState(() {
      _host.text = parsed.host;
      _port.text = parsed.port.toString();
      _pasteIsError = false;
      _pasteNotice = 'Pairing address applied (${parsed.host}:${parsed.port}). Tap Connect.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return AnimatedPadding(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: ConstrainedBox(
        // Never taller than what is left above the keyboard.
        constraints: BoxConstraints(maxHeight: (media.size.height - media.viewInsets.bottom) * 0.94),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4.5,
                  decoration: BoxDecoration(color: const Color(0xFFE2D6C0), borderRadius: BorderRadius.circular(99)),
                ),
              ),
              const SizedBox(height: 16),
              _header(),
              const KitLabel('ROUTE'),
              _routeList(),
              const KitLabel('SERVER ADDRESS'),
              _addressCard(),
              const SizedBox(height: 14),
              _actions(),
              const KitLabel('VOICE'),
              _voiceCard(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final (label, color) = switch (widget.status) {
      CompanionConnectionStatus.connected => (
        (widget.latencyMs ?? 0) > 0 ? 'Live · ${widget.latencyMs} ms' : 'Live',
        const Color(0xFF4F9D76),
      ),
      CompanionConnectionStatus.connecting => ('Connecting', const Color(0xFFD69E2E)),
      CompanionConnectionStatus.error => ("Can't reach it", const Color(0xFFD2603A)),
      _ => ('Offline', kitMuted),
    };
    return Row(
      children: [
        const IconTile(icon: Icons.hub_outlined, color: kitCoral, size: 44),
        const SizedBox(width: 14),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Connection',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: -0.3, color: kitInk),
              ),
              Text(
                'Pair with Solace Server Control Panel',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: kitMuted),
              ),
            ],
          ),
        ),
        StatusPill(label, color: color),
      ],
    );
  }

  Widget _routeList() {
    final current = _host.text.trim().toLowerCase();
    return KitCard(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Column(
        children: [
          for (var i = 0; i < _routes.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 58, color: kitLine),
            _routeTile(_routes[i], selected: current == _routes[i].host.toLowerCase()),
          ],
        ],
      ),
    );
  }

  Widget _routeTile(_Route route, {required bool selected}) {
    return Semantics(
      button: true,
      selected: selected,
      label: '${route.title}, ${route.host}, port ${route.port}',
      child: InkWell(
        key: ValueKey('route-${route.host}'),
        borderRadius: BorderRadius.circular(20),
        onTap: () {
          FocusScope.of(context).unfocus();
          setState(() {
            _host.text = route.host;
            _port.text = route.port.toString();
            _pasteNotice = null;
          });
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            children: [
              IconTile(icon: route.icon, color: selected ? kitCoral : kitMuted, size: 38),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            route.title,
                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: kitInk),
                          ),
                        ),
                        if (route.note != null) ...[
                          const SizedBox(width: 8),
                          StatusPill(route.note!, color: kitCoral),
                        ],
                      ],
                    ),
                    Text(
                      route.subtitle,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kitSoft),
                    ),
                  ],
                ),
              ),
              Icon(
                selected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                color: selected ? kitCoral : kitMuted,
                size: 22,
              ),
            ],
          ),
        ),
      ),
    );
  }

  InputDecoration _field(String label, String hint) => InputDecoration(
    labelText: label,
    hintText: hint,
    filled: true,
    fillColor: const Color(0xFFF9F5EC),
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: kitAmber, width: 1.6),
    ),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
  );

  Widget _addressCard() {
    return KitCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  key: const ValueKey('connection-host'),
                  controller: _host,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.next,
                  decoration: _field('HTTPS URL or Host', CompanionServerConfig.defaultTailscaleHttps),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: TextField(
                  key: const ValueKey('connection-port'),
                  controller: _port,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _connect(),
                  decoration: _field('Port', '${CompanionServerConfig.defaultHttpsPort}'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const ValueKey('connection-paste-link'),
            onPressed: _pastePairingLink,
            icon: const Icon(Icons.content_paste_go_rounded, size: 17),
            label: const Text('Paste pairing link from Server GUI'),
            style: OutlinedButton.styleFrom(
              foregroundColor: kitInk,
              side: const BorderSide(color: Color(0xFFDDD2BE)),
              backgroundColor: const Color(0xFFF9F5EC),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
          if (_pasteNotice != null) ...[
            const SizedBox(height: 8),
            Text(
              _pasteNotice!,
              key: const ValueKey('connection-paste-notice'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: _pasteIsError ? const Color(0xFFD2603A) : const Color(0xFF2B7A5E),
              ),
            ),
          ] else ...[
            const SizedBox(height: 8),
            const Text(
              'Copy the HTTPS address or pairing link from Phone Pairing in the desktop Control Panel.',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: kitMuted, height: 1.35),
            ),
          ],
        ],
      ),
    );
  }

  Widget _actions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_failed)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: KitCard(
              color: const Color(0xFFFFF1EC),
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded, size: 20, color: Color(0xFFD2603A)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.errorMessage ?? "Couldn't reach the server.",
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xFF9E4010)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_connected)
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('connection-ping'),
                  onPressed: widget.onPing,
                  icon: const Icon(Icons.network_ping_rounded, size: 18),
                  label: const Text('Test ping'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('connection-disconnect'),
                  onPressed: widget.onDisconnect,
                  child: const Text('Disconnect'),
                ),
              ),
            ],
          )
        else
          FilledButton(
            key: const ValueKey('connection-connect'),
            onPressed: _connecting ? null : _connect,
            child: _connecting
                ? const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(width: 10),
                      Text('Connecting'),
                    ],
                  )
                : Text(_failed ? 'Try again' : 'Connect'),
          ),
      ],
    );
  }

  Widget _voiceCard() {
    return KitCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SettingRow(
            icon: Icons.record_voice_over_rounded,
            color: kitAmber,
            title: 'Speak replies aloud',
            trailing: Switch(
              key: const ValueKey('connection-tts'),
              value: widget.ttsEnabled,
              onChanged: widget.onTtsChanged,
            ),
          ),
          if (widget.ttsEnabled) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (id, name) in connectionVoices)
                  ChoiceChip(
                    key: ValueKey('voice-$id'),
                    label: Text(name),
                    selected: widget.voiceId == id,
                    showCheckmark: false,
                    selectedColor: const Color(0xFFFFE0D0),
                    backgroundColor: const Color(0xFFF7F2E7),
                    side: BorderSide(color: widget.voiceId == id ? const Color(0xFFFF9E70) : const Color(0xFFDDD2BE)),
                    labelStyle: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: widget.voiceId == id ? const Color(0xFF9E4010) : kitInk,
                    ),
                    onSelected: (_) => widget.onVoiceChanged(id),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
