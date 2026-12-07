import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/companion_server_config.dart';
import '../../core/widgets/visual_kit.dart';
import '../../services/companion_websocket_service.dart';
import 'pairing_qr_scanner_page.dart';

/// The voices the server currently offers, as (id, short name).
const connectionVoices = [
  ('af_heart', 'Heart'),
  ('af_bella', 'Bella'),
  ('af_sarah', 'Sarah'),
  ('am_michael', 'Michael'),
];

/// Parsed host + port extracted from a `solace://connect?url=...` pairing link
/// or an `https://` Tailscale/organization URL.
class ParsedServerEndpoint {
  const ParsedServerEndpoint({required this.host, required this.port});

  final String host;
  final int port;
}

/// Parses QR scan payloads, clipboard links, or manual input into a clean
/// `(host, port)` pair compatible with Tailscale HTTPS & [CompanionTransportPolicy].
ParsedServerEndpoint? parseServerPairingInput(
  String raw, {
  int? fallbackPort,
}) {
  var text = raw.trim();
  if (text.isEmpty) return null;

  // Unwrap `solace://connect?url=<encoded>` links from the Control Panel QR or copy button.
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

  // Bare Tailscale MagicDNS hostnames (`*.ts.net`) always default to HTTPS on 443.
  if (hostPart.toLowerCase().endsWith('.ts.net')) {
    return ParsedServerEndpoint(
      host: 'https://$hostPart',
      port: explicitPort ?? CompanionServerConfig.defaultHttpsPort,
    );
  }

  return ParsedServerEndpoint(
    host: hostPart,
    port: explicitPort ?? (fallbackPort ?? CompanionServerConfig.defaultHttpsPort),
  );
}

/// Tailscale HTTPS server pairing sheet and Sol voice selector.
///
/// Supports direct QR scanning from the Solace Server Control Panel, one-tap
/// pairing-link paste, or manual HTTPS address entry. Built to survive the
/// keyboard at large text scales without overflowing.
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
    this.scanQr,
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

  /// Optional test hook overriding the in-app camera QR scanner flow.
  final Future<ParsedServerEndpoint?> Function()? scanQr;

  @override
  State<ConnectionSheetView> createState() => _ConnectionSheetViewState();
}

class _ConnectionSheetViewState extends State<ConnectionSheetView> {
  late final TextEditingController _host = TextEditingController(text: _initialHostValue());
  late final TextEditingController _port = TextEditingController(text: _initialPortValue());
  String? _notice;
  bool _noticeIsError = false;

  String _initialHostValue() {
    final trimmed = widget.initialHost.trim();
    if (trimmed.isEmpty || trimmed == CompanionServerConfig.defaultLocalhost) {
      return CompanionServerConfig.defaultTailscaleHttps;
    }
    return trimmed;
  }

  String _initialPortValue() {
    final trimmed = widget.initialHost.trim();
    if (trimmed.isEmpty || trimmed == CompanionServerConfig.defaultLocalhost) {
      return CompanionServerConfig.defaultHttpsPort.toString();
    }
    return widget.initialPort.toString();
  }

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

  Future<void> _scanQrCode() async {
    FocusScope.of(context).unfocus();
    final ParsedServerEndpoint? result;
    if (widget.scanQr != null) {
      result = await widget.scanQr!();
    } else {
      result = await Navigator.of(context).push<ParsedServerEndpoint>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => const PairingQrScannerPage(),
        ),
      );
    }
    if (!mounted || result == null) return;
    final endpoint = result;
    setState(() {
      _host.text = endpoint.host;
      _port.text = endpoint.port.toString();
      _noticeIsError = false;
      _notice = 'QR paired (${endpoint.host}:${endpoint.port}) — connecting…';
    });
    widget.onConnect(endpoint.host, endpoint.port);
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
        _noticeIsError = true;
        _notice = 'Clipboard does not contain a Solace HTTPS server URL or pairing link.';
      });
      return;
    }
    setState(() {
      _host.text = parsed.host;
      _port.text = parsed.port.toString();
      _noticeIsError = false;
      _notice = 'Pairing link applied (${parsed.host}:${parsed.port}). Tap Connect.';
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
              const KitLabel('TAILSCALE SERVER'),
              _pairingCard(),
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
        const IconTile(icon: Icons.lock_outline_rounded, color: kitCoral, size: 44),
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
                'Encrypted Tailscale HTTPS',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: kitMuted),
              ),
            ],
          ),
        ),
        StatusPill(label, color: color),
      ],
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

  Widget _pairingCard() {
    return KitCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Primary quick-pairing buttons: Scan QR & Paste Link
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  key: const ValueKey('connection-scan-qr'),
                  onPressed: _connecting ? null : _scanQrCode,
                  icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                  label: const Text('Scan QR'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFFFEAE1),
                    foregroundColor: const Color(0xFFA53C17),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('connection-paste-link'),
                  onPressed: _connecting ? null : _pastePairingLink,
                  icon: const Icon(Icons.content_paste_go_rounded, size: 17),
                  label: const Text('Paste link'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: kitInk,
                    side: const BorderSide(color: Color(0xFFDDD2BE)),
                    backgroundColor: const Color(0xFFF9F5EC),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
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
                  decoration: _field('HTTPS Address', CompanionServerConfig.defaultTailscaleHttps),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 1,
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
          if (_notice != null) ...[
            const SizedBox(height: 10),
            Text(
              _notice!,
              key: const ValueKey('connection-paste-notice'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: _noticeIsError ? const Color(0xFFD2603A) : const Color(0xFF2B7A5E),
              ),
            ),
          ] else ...[
            const SizedBox(height: 9),
            const Text(
              'Scan the QR code or copy the pairing link from the Pairing tab in Solace Server.',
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
