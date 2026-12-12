import 'dart:typed_data';

import 'pdf_preview_stub.dart'
    if (dart.library.html) 'pdf_preview_web.dart'
    as platform;

/// Authenticates the request first, then opens the returned document in the
/// platform's PDF viewer instead of triggering an immediate download.
Future<void> openPdfPreview({
  required Future<Uint8List> Function() loadBytes,
  required String filename,
}) => platform.openPdfPreview(loadBytes: loadBytes, filename: filename);
