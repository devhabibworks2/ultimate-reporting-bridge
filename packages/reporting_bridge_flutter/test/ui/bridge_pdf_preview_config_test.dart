import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reporting_bridge_flutter/reporting_bridge_flutter.dart';

void main() {
  test('defaults and partial overrides resolve correctly', () {
    const defaults = BridgePdfPreviewConfig();
    expect(defaults.minScale, 1.0);
    expect(defaults.maxScale, 2.0);
    expect(defaults.initialScale, 1.0);

    const partial = BridgePdfPreviewConfig(maxScale: 4.0);
    expect(partial.minScale, 1.0);
    expect(partial.maxScale, 4.0);
    expect(partial.initialScale, 1.0);

    const ui = BridgeUiConfig.inheritHost(pdfPreview: partial);
    expect(ui.pdfPreview.minScale, 1.0);
    expect(ui.pdfPreview.maxScale, 4.0);
    expect(ui.pdfPreview.initialScale, 1.0);

    const brand = BridgeUiConfig.brand(
      seedColor: Color(0xFF29AD5F),
      pdfPreview: partial,
    );
    expect(brand.pdfPreview.maxScale, 4.0);

    final custom = BridgeUiConfig.custom(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF123456)),
      pdfPreview: partial,
    );
    expect(custom.pdfPreview.maxScale, 4.0);
  });

  test('rejects invalid numeric and range values', () {
    expect(() => BridgePdfPreviewConfig(minScale: 0), throwsAssertionError);
    expect(() => BridgePdfPreviewConfig(minScale: -0.1), throwsAssertionError);
    expect(
      () => BridgePdfPreviewConfig(minScale: double.nan),
      throwsAssertionError,
    );
    expect(
      () => BridgePdfPreviewConfig(maxScale: double.infinity),
      throwsAssertionError,
    );
    expect(
      () => BridgePdfPreviewConfig(minScale: 1.0, maxScale: 0.9),
      throwsAssertionError,
    );
    expect(
      () => BridgePdfPreviewConfig(initialScale: 0.5),
      throwsAssertionError,
    );
    expect(
      () => BridgePdfPreviewConfig(initialScale: 8.1),
      throwsAssertionError,
    );
  });
}
