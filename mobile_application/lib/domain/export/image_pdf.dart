import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// One rasterized PDF page (8-bit RGB, three bytes per pixel, top-to-bottom).
class PdfImagePage {
  const PdfImagePage({
    required this.rgb,
    required this.width,
    required this.height,
  });

  final Uint8List rgb;
  final int width;
  final int height;
}

/// A one-page PDF that is a picture of the page, written by hand so no package is needed.
///
/// [rgb] is 8-bit RGB, three bytes per pixel, row by row from the top. The picture fills an A4 page. The text on it is
/// part of the picture rather than selectable, which is what lets any language print correctly.
Uint8List imagePdf({
  required Uint8List rgb,
  required int width,
  required int height,
  double pageWidth = 595.28,
  double pageHeight = 841.89,
}) => multiPageImagePdf(
  [PdfImagePage(rgb: rgb, width: width, height: height)],
  pageWidth: pageWidth,
  pageHeight: pageHeight,
);

/// A multi-page PDF where each page is a sharp rasterized image filling an A4 sheet.
Uint8List multiPageImagePdf(
  List<PdfImagePage> pages, {
  double pageWidth = 595.28,
  double pageHeight = 841.89,
}) {
  assert(pages.isNotEmpty, 'at least one page is required');
  for (final page in pages) {
    assert(
      page.rgb.length == page.width * page.height * 3,
      'rgb must be width x height x 3 bytes',
    );
  }

  final out = BytesBuilder();
  final offsets = <int>[];

  void write(String s) => out.add(latin1.encode(s));
  void object(int number, String head, {Uint8List? stream}) {
    offsets.add(out.length);
    write('$number 0 obj\n$head');
    if (stream != null) {
      write('\nstream\n');
      out.add(stream);
      write('\nendstream');
    }
    write('\nendobj\n');
  }

  final kids = [for (var i = 0; i < pages.length; i++) '${3 + i * 3} 0 R']
      .join(' ');

  write('%PDF-1.4\n');
  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [$kids] /Count ${pages.length} >>');

  final draw = latin1.encode('q $pageWidth 0 0 $pageHeight 0 0 cm /Im0 Do Q');
  final drawBytes = Uint8List.fromList(draw);

  for (var i = 0; i < pages.length; i++) {
    final page = pages[i];
    final pageObj = 3 + i * 3;
    final contentObj = 4 + i * 3;
    final imageObj = 5 + i * 3;
    final pixels = Uint8List.fromList(ZLibEncoder().convert(page.rgb));

    object(
      pageObj,
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $pageWidth $pageHeight] '
      '/Resources << /XObject << /Im0 $imageObj 0 R >> >> /Contents $contentObj 0 R >>',
    );
    object(
      contentObj,
      '<< /Length ${drawBytes.length} >>',
      stream: drawBytes,
    );
    object(
      imageObj,
      '<< /Type /XObject /Subtype /Image /Width ${page.width} /Height ${page.height} '
      '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode '
      '/Length ${pixels.length} >>',
      stream: pixels,
    );
  }

  final objectCount = offsets.length + 1;
  final xref = out.length;
  write('xref\n0 $objectCount\n0000000000 65535 f \n');
  for (final o in offsets) {
    write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  write(
    'trailer\n<< /Size $objectCount /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n',
  );
  return out.toBytes();
}
