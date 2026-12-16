import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

class RemoteQrCard extends StatelessWidget {
  const RemoteQrCard({
    super.key,
    required this.serverUrl,
    this.vertical = false,
    this.qrSize = 120,
  });

  final String? serverUrl;
  final bool vertical;
  final double qrSize;

  @override
  Widget build(BuildContext context) {
    final url = serverUrl;
    final qr = url == null
        ? const Icon(Icons.wifi_off_rounded, color: Colors.white54, size: 34)
        : RepaintBoundary(
            child: QrImageView(
              key: ValueKey(url),
              data: url,
              size: qrSize,
              padding: EdgeInsets.all(qrSize * 0.14),
              backgroundColor: Colors.white,
              errorCorrectionLevel: QrErrorCorrectLevel.M,
              eyeStyle: const QrEyeStyle(
                eyeShape: QrEyeShape.square,
                color: Colors.black,
              ),
              dataModuleStyle: const QrDataModuleStyle(
                dataModuleShape: QrDataModuleShape.square,
                color: Colors.black,
              ),
            ),
          );
    final label = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: vertical
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        const Icon(
          Icons.phone_android_rounded,
          color: Color(0xFFE879F9),
          size: 24,
        ),
        const SizedBox(height: 5),
        Text(
          url == null
              ? 'Remote indisponível'
              : 'Escaneie para acessar o catálogo pelo celular',
          textAlign: vertical ? TextAlign.center : TextAlign.start,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          url == null
              ? 'Conecte o KaraoGo à rede local.'
              : 'Celular e KaraoGO devem estar na mesma rede Wi-Fi.',
          textAlign: vertical ? TextAlign.center : TextAlign.start,
          style: const TextStyle(color: Color(0xFFD8B4FE), fontSize: 12),
        ),
      ],
    );
    final address = url == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Ou digite no navegador:',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    url,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          );
    return RepaintBoundary(
      child: Container(
        padding: const EdgeInsets.all(1.5),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFFEC4899), Color(0xFFA855F7), Color(0xFF38BDF8)],
          ),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFF151034),
            borderRadius: BorderRadius.circular(18.5),
          ),
          child: vertical
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [label, const SizedBox(height: 10), qr, address],
                )
              : Row(
                  children: [
                    qr,
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [label, address],
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
