import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/widgets/visual_kit.dart';
import 'connection_sheet.dart';

/// Full-screen camera QR scanner for pairing with the Solace Server Control Panel.
///
/// Accepts `solace://connect?url=https%3A%2F%2F...` pairing URIs as well as
/// direct `https://` Tailscale/organization URLs, returning the first valid
/// [ParsedServerEndpoint] immediately via `Navigator.pop`.
class PairingQrScannerPage extends StatefulWidget {
  const PairingQrScannerPage({super.key});

  @override
  State<PairingQrScannerPage> createState() => _PairingQrScannerPageState();
}

class _PairingQrScannerPageState extends State<PairingQrScannerPage> {
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );

  bool _handled = false;
  bool _torchOn = false;
  String? _statusHint;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null || raw.trim().isEmpty) continue;
      final parsed = parseServerPairingInput(raw);
      if (parsed != null && parsed.host.toLowerCase().startsWith('https://')) {
        _handled = true;
        Navigator.of(context).pop(parsed);
        return;
      }
      if (mounted) {
        setState(() {
          _statusHint = 'That QR code is not a Solace HTTPS pairing link.';
        });
      }
    }
  }

  Future<void> _toggleTorch() async {
    try {
      await _controller.toggleTorch();
      if (mounted) setState(() => _torchOn = !_torchOn);
    } catch (_) {
      // Ignore devices without a flash.
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF141210),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error, _) => Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.videocam_off_rounded, size: 44, color: kitAmber),
                    const SizedBox(height: 14),
                    const Text(
                      'Camera unavailable',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Colors.white),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      error.errorDetails?.message ??
                          'Grant camera permission in Android settings to scan the server QR code.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 13.5, color: Colors.white70, height: 1.4),
                    ),
                    const SizedBox(height: 18),
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Centered viewfinder brackets
          Center(
            child: IgnorePointer(
              child: SizedBox(
                width: 248,
                height: 248,
                child: CustomPaint(painter: _ScannerFramePainter()),
              ),
            ),
          ),

          // Top bar: Close & Torch
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: [
                  _circleButton(
                    icon: Icons.close_rounded,
                    tooltip: 'Close scanner',
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const Spacer(),
                  _circleButton(
                    icon: _torchOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                    tooltip: 'Toggle flashlight',
                    onTap: _toggleTorch,
                  ),
                ],
              ),
            ),
          ),

          // Bottom caption card
          Positioned(
            left: 20,
            right: 20,
            bottom: 34,
            child: SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                decoration: BoxDecoration(
                  color: const Color(0xD91A1714),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0x33FFF3D6)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Scan Solace Server QR',
                      style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: Color(0xFFFFFDF8)),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _statusHint ?? 'Open Solace Server on your PC → Pairing and point your camera at the QR code.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: _statusHint != null ? const Color(0xFFFFB59A) : const Color(0xFFC8BEB0),
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _circleButton({required IconData icon, required String tooltip, required VoidCallback onTap}) {
    return Material(
      color: const Color(0xB3181512),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );
  }
}

class _ScannerFramePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = kitCoral
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    const len = 34.0;
    const r = 18.0;
    final w = size.width;
    final h = size.height;

    // Top-left
    canvas.drawPath(
      Path()
        ..moveTo(0, len)
        ..lineTo(0, r)
        ..quadraticBezierTo(0, 0, r, 0)
        ..lineTo(len, 0),
      paint,
    );
    // Top-right
    canvas.drawPath(
      Path()
        ..moveTo(w - len, 0)
        ..lineTo(w - r, 0)
        ..quadraticBezierTo(w, 0, w, r)
        ..lineTo(w, len),
      paint,
    );
    // Bottom-left
    canvas.drawPath(
      Path()
        ..moveTo(0, h - len)
        ..lineTo(0, h - r)
        ..quadraticBezierTo(0, h, r, h)
        ..lineTo(len, h),
      paint,
    );
    // Bottom-right
    canvas.drawPath(
      Path()
        ..moveTo(w - len, h)
        ..lineTo(w - r, h)
        ..quadraticBezierTo(w, h, w, h - r)
        ..lineTo(w, h - len),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
