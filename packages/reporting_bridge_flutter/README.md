# reporting_bridge_flutter

Flutter integration layer for Ultimate Report Builder. It owns Preparation,
Template Selection, Presenter preparation, Preview, Settings, PDF Save/Share,
preferences, and route lifecycle. `reporting_bridge` remains the Dart/IO core.

Hosts can use `ReportingBridgeFlutterClient.openReport` for the default Material
flow or `createController` with `BridgePresenterView` for a headless/custom UI.
Only one report flow may be active per client.

## Default flow

1. Preparation checks compatible Templates and local Presenter readiness.
2. Online/offline mode is selected before Template Selection.
3. Template Selection preserves server order and supports localized search.
4. Preview waits for typed Presenter render completion before enabling export.
5. Settings reuses Template Selection with draft/committed values.

The Host supplies only connection, system, report type, seed JSON, locale, and
optional feature/theme configuration.

## Developer diagnostics

Bridge diagnostics are opt-in and disabled by default. During development, a
Host can enable structured console traces on the canonical connection:

```dart
final connection = ReportServerConnection(
  endpoints: endpoints,
  cacheRoot: cacheRoot,
  diagnostics: BridgeDiagnostics.console(),
);
```

The trace uses stable categories such as `API`, `FLOW`, and `PRINT`. API entries
include operation, HTTP method, safe URI, duration, and failures. Print entries
include the selected report/template metadata and returned print status. Flow
failures include the Bridge failure code and diagnostic.

Bridge-owned API logs never print request/response bodies, seed data, PDF bytes,
Authorization/header values, URI user-info, fragments, or query values. Query
parameter names are retained while their values are rendered as `<redacted>`.
For production telemetry, provide `BridgeDiagnostics(sink: ...)` and apply any
additional Host-specific redaction required by the application.


## Headless PDF, printing, and optional warm-up

The public client exposes separate operations for resource preparation, raw PDF
generation, and printing. Warm-up is an optional optimization a Host can use
before an interactive or headless final report operation.

```dart
await bridge.warmUpPresenter(
  request,
  refreshResources: true,
  warmPresenterSurface: false,
);

final pdfBytes = await bridge.generateReportPdfHeadless(request);

final printResult = await bridge.printReportHeadless(request);

final hostPdfPrintResult = await bridge.printPdfBytes(
  ReportPrintRequest(
    pdfBytes: pdfBytesFromHost,
    filename: 'invoice.pdf',
    jobId: 'invoice-123',
    documentTitle: 'Invoice',
  ),
);
```

`generateReportPdfHeadless()` renders through the same Presenter lifecycle and
returns PDF bytes without opening Bridge UI and without invoking Print, Save, or
Share. `printReportHeadless()` remains the print operation: it renders the
report, generates the PDF, and then invokes the configured print platform.
`printPdfBytes()` sends PDF bytes already prepared by the Host directly to the
configured print platform. It does not download report resources or invoke the
Presenter, so it is suitable for printing a Host-owned PDF.

To prepare the reusable Presenter surface as well as refresh resources:

```dart
await bridge.warmUpPresenter(
  request,
  refreshResources: true,
  warmPresenterSurface: true,
);
```

### Warm-up migration

`warmUpHeadlessPrinting()` remains available for source compatibility but is
deprecated. Existing code:

```dart
await bridge.warmUpHeadlessPrinting(
  request,
  refreshResources: x,
);
```

should migrate to:

```dart
await bridge.warmUpPresenter(
  request,
  refreshResources: x,
  warmPresenterSurface: true,
);
```

The deprecated `warmHeadlessSurface` parameter remains accepted for source
compatibility; new code should use `warmPresenterSurface`.
