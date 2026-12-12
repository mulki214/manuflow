import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

Future<void> openPdfPreview({
  required Future<Uint8List> Function() loadBytes,
  required String filename,
}) async {
  final bytes = await loadBytes();
  if (defaultTargetPlatform == TargetPlatform.android) {
    await const MethodChannel(
      'manuflow/pdf_preview',
    ).invokeMethod<void>('open', {'bytes': bytes, 'filename': filename});
    return;
  }

  // Platforms without an integrated PDF viewer use their normal save dialog.
  await FileSaver.instance.saveFile(
    name: filename.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''),
    bytes: bytes,
    fileExtension: 'pdf',
    mimeType: MimeType.pdf,
  );
}
