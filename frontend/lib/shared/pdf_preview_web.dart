import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'dart:typed_data';

Future<void> openPdfPreview({
  required Future<Uint8List> Function() loadBytes,
  required String filename,
}) async {
  // Open synchronously from the user's click so browsers do not block the tab
  // while the authenticated PDF request is in flight.
  final viewer = web.window.open('about:blank', '_blank');
  if (viewer == null) {
    throw StateError('Allow pop-ups to open the PDF preview.');
  }
  viewer.document.title = filename;
  viewer.document.body?.textContent = 'Preparing PDF…';

  try {
    final bytes = await loadBytes();
    final blob = web.Blob(
      [bytes.toJS].toJS,
      web.BlobPropertyBag(type: 'application/pdf'),
    );
    final objectUrl = web.URL.createObjectURL(blob);
    viewer.location.href = objectUrl;
    // Keep the object URL alive while the viewer loads or the user downloads.
    Timer(
      const Duration(minutes: 30),
      () => web.URL.revokeObjectURL(objectUrl),
    );
  } catch (_) {
    viewer.close();
    rethrow;
  }
}
