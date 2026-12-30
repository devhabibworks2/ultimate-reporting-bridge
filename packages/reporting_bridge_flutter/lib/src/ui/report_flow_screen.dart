import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:reporting_bridge/reporting_bridge.dart';

import '../flow/report_flow_controller.dart';
import '../headless/headless_presenter_surface.dart';
import '../flow/report_flow_event.dart';
import '../flow/report_flow_failure.dart';
import '../flow/report_flow_state.dart';
import '../contracts/report_open_request.dart';
import '../flow/report_result.dart';
import '../localization/report_flow_strings.dart';
import '../printing/thermal_printer_controller.dart';
import '../printing/thermal_printer_models.dart';
import 'bridge_pdf_preview_config.dart';
import 'bridge_presenter_view.dart';
import 'bridge_ui_config.dart';
import 'bridge_ui_features.dart';
import 'presenter_action_dock.dart';
import 'report_failure_recovery.dart';
import 'report_preview_loading_overlay.dart';
import 'template_presentation.dart';
import 'thermal_printer_settings_screen.dart';

const bool _loadingUiOnly =
    kDebugMode && bool.fromEnvironment('URB_LOADING_UI_ONLY');

TextDirection _contentTextDirection(String value, TextDirection fallback) {
  final arabic = RegExp(
    r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF]',
  ).firstMatch(value);
  final latin = RegExp(r'[A-Za-z]').firstMatch(value);
  if (arabic == null && latin == null) return fallback;
  if (arabic == null) return TextDirection.ltr;
  if (latin == null) return TextDirection.rtl;
  return arabic.start < latin.start ? TextDirection.rtl : TextDirection.ltr;
}

String _failureCodeValue(ReportFlowFailure failure) {
  final technical = failure.technicalCode?.trim();
  return technical == null || technical.isEmpty ? failure.code.name : technical;
}

String _failureCombinedMessage(
  ReportFlowFailure failure,
  ReportFlowStrings strings,
) {
  const isolateStart = '\u2068';
  const isolateEnd = '\u2069';
  final parts = <String>[];
  final seenRawValues = <String>{};

  String? normalize(Object? value) {
    final normalized = value?.toString().trim();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }

  void addRaw(Object? value) {
    final normalized = normalize(value);
    if (normalized != null && seenRawValues.add(normalized)) {
      parts.add(normalized);
    }
  }

  void addTechnical(String label, Object? value) {
    final normalized = normalize(value);
    if (normalized != null && seenRawValues.add(normalized)) {
      parts.add('$label: $isolateStart$normalized$isolateEnd');
    }
  }

  addRaw(failure.diagnostic);
  addTechnical(strings.technicalCategory, failure.technicalCategory);
  addTechnical(strings.technicalPath, failure.technicalPath);
  for (final entry in failure.details.entries) {
    addTechnical(entry.key, entry.value);
  }
  if (parts.isEmpty) addRaw(strings.failure(failure));
  return parts.join('\n');
}

bool _templateQueryScopeLimited(TemplateSyncFilter filter) {
  bool limited(List<String> values) => !values.contains('all');
  return limited(filter.reportTypes) ||
      limited(filter.layouts) ||
      limited(filter.sizes) ||
      limited(filter.languages) ||
      limited(filter.units) ||
      limited(filter.orientations);
}

class ReportFlowScreen extends StatefulWidget {
  const ReportFlowScreen({
    super.key,
    required this.controller,
    required this.ui,
    this.presenterSurface,
    this.presenterSurfaceFactory,
  });

  final ReportFlowController controller;
  final BridgeUiConfig ui;
  final HeadlessPresenterSurface? presenterSurface;
  final HeadlessPresenterSurfaceFactory? presenterSurfaceFactory;

  @override
  State<ReportFlowScreen> createState() => _ReportFlowScreenState();
}

class _ReportFlowScreenState extends State<ReportFlowScreen> {
  final TextEditingController _searchController = TextEditingController();
  ReportFlowStage? _previousStage;
  TemplateSelectionOrigin? _previousSelectionOrigin;
  StreamSubscription<ReportFlowEvent>? _eventSubscription;
  bool _allowRoutePop = false;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleStateChange);
    _eventSubscription = widget.controller.events.listen(_handleEvent);
    unawaited(widget.controller.initialize());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleStateChange);
    unawaited(_eventSubscription?.cancel());
    _searchController.dispose();
    unawaited(widget.controller.dispose());
    super.dispose();
  }

  void _handleStateChange() {
    final stage = widget.controller.value.stage;
    final enteringSelection = stage == ReportFlowStage.selectingTemplate;
    final selectionOrigin = widget.controller.value.selectionOrigin;
    if (enteringSelection &&
        (stage != _previousStage ||
            selectionOrigin != _previousSelectionOrigin)) {
      _searchController.clear();
    }
    _previousStage = stage;
    _previousSelectionOrigin = selectionOrigin;
    if (mounted) setState(() {});
  }

  void _handleEvent(ReportFlowEvent event) {
    if (!mounted) return;
    final strings = ReportFlowStrings.of(
      context,
      override: widget.controller.request.localeOverride,
    );
    final String? message;
    switch (event.type) {
      case ReportFlowEventType.exportCompleted:
        message = switch (event.detail) {
          'share' => strings.pdfShared,
          'print' => strings.printSubmitted,
          _ => strings.pdfSaved,
        };
      case ReportFlowEventType.exportCancelled:
        message = event.detail == 'print' ? strings.printCancelled : null;
      default:
        message = null;
    }
    if (message == null) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.controller.value;
    final strings = ReportFlowStrings.of(
      context,
      override: widget.controller.request.localeOverride,
    );
    final theme = widget.ui.resolve(Theme.of(context));
    final features =
        widget.controller.request.featuresOverride ?? widget.ui.features;
    final pdfPreview = widget.ui.pdfPreview;

    if (_loadingUiOnly) {
      return Theme(
        data: theme,
        child: Directionality(
          textDirection: strings.arabic ? TextDirection.rtl : TextDirection.ltr,
          child: Scaffold(
            body: ReportPreviewLoadingOverlay(
              stage: ReportPreviewLoadingStage.preparingReport,
              strings: strings,
              previewConfig: pdfPreview,
              onClose: null,
            ),
            bottomNavigationBar: PresenterActionDock(
              saveLabel: strings.savePdf,
              shareLabel: strings.share,
              printLabel: strings.print,
              settingsLabel: strings.settings,
              showSavePdf: features.showSavePdf,
              showSharePdf: features.showSharePdf,
              showPrint: features.showPrint,
              showSettings: features.showSettings,
              settingsEnabled: false,
              outputEnabled: false,
              busyAction: null,
              onSave: _noop,
              onShare: _noop,
              onPrint: _noop,
              onSettings: _noop,
            ),
          ),
        ),
      );
    }

    return Theme(
      data: theme,
      child: Directionality(
        textDirection: strings.arabic ? TextDirection.rtl : TextDirection.ltr,
        child: PopScope<Object?>(
          canPop: _allowRoutePop,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop || state.busy) return;
            if (state.stage == ReportFlowStage.selectingTemplate) {
              widget.controller.backToPreparation();
            } else if (state.stage == ReportFlowStage.editingSettings) {
              widget.controller.cancelSettings();
            } else if (state.stage == ReportFlowStage.preparingResources &&
                state.resourceOrigin !=
                    ResourcePreparationOrigin.initialSetup) {
              widget.controller.returnFromResourcePreparation();
            } else {
              unawaited(_close());
            }
          },
          child: _keepsPresenterMounted(state)
              ? _PersistentPreviewFlow(
                  state: state,
                  controller: widget.controller,
                  strings: strings,
                  features: features,
                  pdfPreview: pdfPreview,
                  presenterSurface: widget.presenterSurface,
                  presenterSurfaceFactory: widget.presenterSurfaceFactory,
                  searchController: _searchController,
                  onClose: _close,
                  onCancelOpening: _cancelOpeningImmediately,
                )
              : switch (state.stage) {
                  ReportFlowStage.initializing => _OpeningPreviewPage(
                    strings: strings,
                    features: features,
                    pdfPreview: pdfPreview,
                    onClose: _cancelOpeningImmediately,
                  ),
                  ReportFlowStage.preparingResources => _PreparationPage(
                    state: state,
                    controller: widget.controller,
                    strings: strings,
                    features: features,
                    onClose: _close,
                  ),
                  ReportFlowStage.selectingTemplate => _SelectionPage(
                    state: state,
                    controller: widget.controller,
                    strings: strings,
                    features: features,
                    searchController: _searchController,
                  ),
                  ReportFlowStage.editingSettings => _SettingsPage(
                    state: state,
                    controller: widget.controller,
                    strings: strings,
                    features: features,
                  ),
                  ReportFlowStage.preparingPreview => _OpeningPreviewPage(
                    strings: strings,
                    features: features,
                    pdfPreview: pdfPreview,
                    onClose: _cancelOpeningImmediately,
                  ),
                  ReportFlowStage.previewing => _PreviewPage(
                    state: state,
                    controller: widget.controller,
                    strings: strings,
                    features: features,
                    pdfPreview: pdfPreview,
                    presenterSurface: widget.presenterSurface,
                    presenterSurfaceFactory: widget.presenterSurfaceFactory,
                    onClose: _close,
                    onCancelOpening: _cancelOpeningImmediately,
                  ),
                  ReportFlowStage.failed => _FailurePage(
                    strings: strings,
                    failure: state.failure,
                    onRetry: widget.controller.retry,
                    onClose: _close,
                  ),
                  ReportFlowStage.closing || ReportFlowStage.closed =>
                    _ProgressPage(message: strings.loading),
                },
        ),
      ),
    );
  }

  bool _keepsPresenterMounted(ReportFlowState state) {
    if (state.presenterLaunch == null) return false;
    return switch (state.stage) {
      ReportFlowStage.previewing || ReportFlowStage.failed => true,
      ReportFlowStage.editingSettings => true,
      ReportFlowStage.selectingTemplate =>
        state.selectionOrigin == TemplateSelectionOrigin.reportSettings ||
            state.selectionOrigin == TemplateSelectionOrigin.previewRecovery,
      ReportFlowStage.preparingResources =>
        state.resourceOrigin == ResourcePreparationOrigin.reportSettings ||
            state.resourceOrigin == ResourcePreparationOrigin.previewRecovery,
      _ => false,
    };
  }

  void _cancelOpeningImmediately() {
    if (_closing || !mounted) return;
    _closing = true;
    setState(() => _allowRoutePop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        Navigator.of(context).pop<ReportResult>(const ReportCancelled());
      }
    });
  }

  Future<void> _close() async {
    if (_closing || !mounted) return;
    final strings = ReportFlowStrings.of(
      context,
      override: widget.controller.request.localeOverride,
    );
    if (widget.controller.value.exportAction != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.failure(
              const ReportFlowFailure(
                code: ReportFlowFailureCode.exportInProgress,
              ),
            ),
          ),
        ),
      );
      return;
    }
    _closing = true;
    try {
      final result = await widget.controller.close();
      if (!mounted) return;
      setState(() => _allowRoutePop = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop<ReportResult>(result);
      });
    } catch (error) {
      _closing = false;
      if (!mounted) return;
      final failure = error is ReportFlowFailure
          ? error
          : ReportFlowFailure(
              code: ReportFlowFailureCode.unknown,
              diagnostic: error.toString(),
            );
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(strings.failure(failure))));
    }
  }
}

class _PersistentPreviewFlow extends StatelessWidget {
  const _PersistentPreviewFlow({
    required this.state,
    required this.controller,
    required this.strings,
    required this.features,
    required this.pdfPreview,
    required this.presenterSurface,
    required this.presenterSurfaceFactory,
    required this.searchController,
    required this.onClose,
    required this.onCancelOpening,
  });

  final ReportFlowState state;
  final ReportFlowController controller;
  final ReportFlowStrings strings;
  final BridgeUiFeatures features;
  final BridgePdfPreviewConfig pdfPreview;
  final HeadlessPresenterSurface? presenterSurface;
  final HeadlessPresenterSurfaceFactory? presenterSurfaceFactory;
  final TextEditingController searchController;
  final Future<void> Function() onClose;
  final VoidCallback onCancelOpening;

  @override
  Widget build(BuildContext context) {
    final overlay = switch (state.stage) {
      ReportFlowStage.editingSettings => _SettingsPage(
        state: state,
        controller: controller,
        strings: strings,
        features: features,
      ),
      ReportFlowStage.selectingTemplate
          when state.selectionOrigin ==
                  TemplateSelectionOrigin.reportSettings ||
              state.selectionOrigin ==
                  TemplateSelectionOrigin.previewRecovery =>
        _SelectionPage(
          state: state,
          controller: controller,
          strings: strings,
          features: features,
          searchController: searchController,
        ),
      ReportFlowStage.preparingResources
          when state.resourceOrigin ==
                  ResourcePreparationOrigin.reportSettings ||
              state.resourceOrigin ==
                  ResourcePreparationOrigin.previewRecovery =>
        _PreparationPage(
          state: state,
          controller: controller,
          strings: strings,
          features: features,
          onClose: onClose,
        ),
      _ => null,
    };

    final preview = _PreviewPage(
      state: state,
      controller: controller,
      strings: strings,
      features: features,
      pdfPreview: pdfPreview,
      presenterSurface: presenterSurface,
      presenterSurfaceFactory: presenterSurfaceFactory,
      onClose: onClose,
      onCancelOpening: onCancelOpening,
    );
    final overlayActive = overlay != null;

    // Keep the same Stack/preview subtree across Preview and settings-owned
    // stages so the embedded PDF viewer remains mounted under the overlay.
    // The opaque overlay owns input and semantics while BridgePresenterView
    // manages the headless Presenter runtime independently.
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        ExcludeSemantics(
          excluding: overlayActive,
          child: IgnorePointer(ignoring: overlayActive, child: preview),
        ),
        if (overlay != null) overlay,
      ],
    );
  }
}

class _OpeningPreviewPage extends StatelessWidget {
  const _OpeningPreviewPage({
    required this.strings,
    required this.features,
    required this.pdfPreview,
    required this.onClose,
  });

  final ReportFlowStrings strings;
  final BridgeUiFeatures features;
  final BridgePdfPreviewConfig pdfPreview;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: ReportPreviewLoadingOverlay(
      stage: ReportPreviewLoadingStage.preparingData,
      strings: strings,
      previewConfig: pdfPreview,
      onClose: onClose,
    ),
    bottomNavigationBar: PresenterActionDock(
      saveLabel: strings.savePdf,
      shareLabel: strings.share,
      printLabel: strings.print,
      settingsLabel: strings.settings,
      showSavePdf: features.showSavePdf,
      showSharePdf: features.showSharePdf,
      showPrint: features.showPrint,
      showSettings: features.showSettings,
      settingsEnabled: false,
      outputEnabled: false,
      busyAction: null,
      onSave: _noop,
      onShare: _noop,
      onPrint: _noop,
      onSettings: _noop,
    ),
  );
}

void _noop() {}

class _ProgressPage extends StatelessWidget {
  const _ProgressPage({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(message, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    ),
  );
}

class _PreparationPage extends StatelessWidget {
  const _PreparationPage({
    required this.state,
    required this.controller,
    required this.strings,
    required this.features,
    required this.onClose,
  });

  final ReportFlowState state;
  final ReportFlowController controller;
  final ReportFlowStrings strings;
  final BridgeUiFeatures features;
  final Future<void> Function() onClose;

  @override
  Widget build(BuildContext context) {
    final templateBusy = state.templateSync == ReportOperationStatus.running;
    final presenterBusy = state.presenterSync == ReportOperationStatus.running;
    final offline = state.selectedMode == PresenterModePreference.offline;
    final syncRequest = controller.request.templateSyncRequest;
    final queryScopeLimited =
        _templateQueryScopeLimited(syncRequest.filter) ||
        syncRequest.extra.isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: Text(strings.title),
        leading: IconButton(
          tooltip:
              state.resourceOrigin == ResourcePreparationOrigin.initialSetup
              ? strings.close
              : strings.back,
          onPressed: state.resourcesBusy
              ? null
              : state.resourceOrigin == ResourcePreparationOrigin.initialSetup
              ? onClose
              : controller.returnFromResourcePreparation,
          icon: state.resourceOrigin == ResourcePreparationOrigin.initialSetup
              ? const Icon(Icons.close)
              : const BackButtonIcon(),
        ),
      ),
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
              children: <Widget>[
                _StepHeader(
                  stepLabel:
                      state.resourceOrigin ==
                          ResourcePreparationOrigin.initialSetup
                      ? strings.stepOneOfTwo
                      : strings.resources,
                  title: strings.preparation,
                  description: strings.preparationDescription,
                ),
                const SizedBox(height: 14),
                if (state.entryFallbackReason != null &&
                    state.resourceOrigin ==
                        ResourcePreparationOrigin.initialSetup) ...<Widget>[
                  _EntryFallback(
                    message: strings.entryFallback(state.entryFallbackReason!),
                  ),
                  const SizedBox(height: 14),
                ],
                if (features.allowOfflineMode) ...<Widget>[
                  _ModeControl(
                    selected: state.selectedMode,
                    enabled: !state.resourcesBusy,
                    offlineAvailable: state.presenterCached,
                    strings: strings,
                    onChanged: controller.selectMode,
                  ),
                  const SizedBox(height: 14),
                ],
                _ResourceCard(
                  icon: Icons.description_outlined,
                  title: strings.templatesResource,
                  status:
                      (state.templateCatalogCount > 0 || state.templatesReady)
                      ? strings.ready
                      : strings.notReady,
                  ready: state.templateCatalogCount > 0 || state.templatesReady,
                  description: strings.templatesHelp(
                    queryScopeLimited: queryScopeLimited,
                  ),
                  detail: _templateResourceDetail(
                    context,
                    state,
                    strings,
                    queryScopeLimited: queryScopeLimited,
                  ),
                  busy: templateBusy,
                  actionLabel: templateBusy
                      ? strings.syncingTemplates
                      : strings.updateTemplates,
                  onAction: state.resourcesBusy
                      ? null
                      : controller.syncTemplates,
                  failure: state.templateSyncFailure,
                  failureKeyPrefix: 'templates',
                  strings: strings,
                ),
                const SizedBox(height: 12),
                _ResourceCard(
                  icon: Icons.phone_android_outlined,
                  title: strings.presenterResource,
                  status: state.presenterCached
                      ? strings.ready
                      : offline
                      ? strings.downloadRequired
                      : strings.optional,
                  ready: state.presenterCached || !offline,
                  description: offline
                      ? strings.presenterOfflineHelp
                      : strings.presenterOnlineHelp,
                  detail: _presenterResourceDetail(context, state, strings),
                  busy: presenterBusy,
                  progress: presenterBusy
                      ? state.presenterDownloadProgress
                      : null,
                  actionLabel: presenterBusy
                      ? strings.syncingPresenter
                      : state.presenterCached
                      ? strings.refreshPresenter
                      : strings.updatePresenter,
                  onAction: state.resourcesBusy
                      ? null
                      : controller.syncPresenter,
                  failure: state.presenterSyncFailure,
                  failureKeyPrefix: 'presenter',
                  strings: strings,
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: Material(
        elevation: 8,
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.all(12),
          child: FilledButton.icon(
            onPressed: state.preparationReady
                ? controller.continueFromPreparation
                : null,
            icon: const Icon(Icons.arrow_forward),
            label: Text(strings.continueLabel),
          ),
        ),
      ),
    );
  }

  String _templateResourceDetail(
    BuildContext context,
    ReportFlowState state,
    ReportFlowStrings strings, {
    required bool queryScopeLimited,
  }) {
    final catalogCount = state.templateCatalogCount > 0
        ? state.templateCatalogCount
        : state.templates.length;
    final details = <String>[
      strings.templateCatalogDetail(
        cachedCount: catalogCount,
        compatibleCount: state.templates.length,
        queryScopeLimited: queryScopeLimited,
      ),
    ];
    final syncedAt = state.templatesSyncedAt;
    if (syncedAt != null) {
      details.add(
        strings.lastSynchronized(
          MaterialLocalizations.of(context).formatMediumDate(syncedAt),
        ),
      );
    }
    return details.join('\n');
  }

  String? _presenterResourceDetail(
    BuildContext context,
    ReportFlowState state,
    ReportFlowStrings strings,
  ) {
    final manifest = state.presenterManifest;
    if (manifest == null) return null;
    final updatedAt = manifest.updatedAt ?? manifest.syncedAt;
    return strings.presenterBundleDetails(
      presenterVersion: manifest.presenterVersion ?? strings.notReady,
      bundleVersion: manifest.bundleVersion,
      updatedDate: updatedAt == null
          ? null
          : MaterialLocalizations.of(context).formatMediumDate(updatedAt),
    );
  }
}

class _StepHeader extends StatelessWidget {
  const _StepHeader({
    required this.stepLabel,
    required this.title,
    required this.description,
  });

  final String stepLabel;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      header: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            stepLabel,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            title,
            style: Theme.of(
              context,
            ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 6),
          Text(
            description,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _ResourceCard extends StatelessWidget {
  const _ResourceCard({
    required this.icon,
    required this.title,
    required this.status,
    required this.ready,
    required this.description,
    required this.busy,
    required this.actionLabel,
    required this.onAction,
    required this.strings,
    required this.failureKeyPrefix,
    this.detail,
    this.progress,
    this.failure,
  });

  final IconData icon;
  final String title;
  final String status;
  final bool ready;
  final String description;
  final bool busy;
  final String? detail;
  final double? progress;
  final String actionLabel;
  final Future<void> Function()? onAction;
  final ReportFlowFailure? failure;
  final ReportFlowStrings strings;
  final String failureKeyPrefix;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            LayoutBuilder(
              builder: (context, constraints) {
                final compact =
                    constraints.maxWidth < 340 ||
                    MediaQuery.textScalerOf(context).scale(1) > 1.3;
                final heading = Row(
                  children: <Widget>[
                    Icon(icon, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ),
                  ],
                );
                final pill = _StatusPill(label: status, ready: ready);
                if (compact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      heading,
                      const SizedBox(height: 8),
                      pill,
                    ],
                  );
                }
                return Row(
                  children: <Widget>[
                    Expanded(child: heading),
                    const SizedBox(width: 8),
                    pill,
                  ],
                );
              },
            ),
            const SizedBox(height: 10),
            Text(description, style: TextStyle(color: scheme.onSurfaceVariant)),
            if (detail != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                detail!,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
            if (busy) ...<Widget>[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: progress,
                minHeight: 7,
                borderRadius: BorderRadius.circular(999),
              ),
              if (progress != null) ...<Widget>[
                const SizedBox(height: 5),
                Text('${(progress! * 100).round()}%'),
              ],
            ],
            if (failure != null) ...<Widget>[
              const SizedBox(height: 12),
              _ResourceFailureSection(
                failure: failure!,
                summary: strings.failure(failure),
                strings: strings,
                keyPrefix: failureKeyPrefix,
              ),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: onAction == null
                    ? null
                    : () => unawaited(onAction!()),
                icon: busy
                    ? const SizedBox.square(
                        dimension: 17,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: Text(actionLabel),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.ready});

  final String label;
  final bool ready;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: ready ? scheme.primaryContainer : scheme.errorContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        child: Text(
          label,
          style: TextStyle(
            color: ready ? scheme.onPrimaryContainer : scheme.onErrorContainer,
            fontSize: 11,
            fontWeight: FontWeight.w900,
          ),
        ),
      ),
    );
  }
}

class _ResourceFailureSection extends StatefulWidget {
  const _ResourceFailureSection({
    required this.failure,
    required this.summary,
    required this.strings,
    required this.keyPrefix,
  });

  final ReportFlowFailure failure;
  final String summary;
  final ReportFlowStrings strings;
  final String keyPrefix;

  @override
  State<_ResourceFailureSection> createState() =>
      _ResourceFailureSectionState();
}

class _ResourceFailureSectionState extends State<_ResourceFailureSection> {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant _ResourceFailureSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.failure, widget.failure)) {
      _expanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final message = _failureCombinedMessage(widget.failure, widget.strings);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(Icons.error_outline, color: scheme.onErrorContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.summary,
                    style: TextStyle(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            if (_expanded) ...<Widget>[
              const SizedBox(height: 10),
              Divider(color: scheme.onErrorContainer.withValues(alpha: 0.22)),
              const SizedBox(height: 4),
              _FailureValueBlock(
                label: widget.strings.errorCode,
                labelColor: scheme.onErrorContainer.withValues(alpha: 0.78),
                child: SelectableText(
                  _failureCodeValue(widget.failure),
                  textDirection: TextDirection.ltr,
                  textAlign: Directionality.of(context) == TextDirection.rtl
                      ? TextAlign.right
                      : TextAlign.left,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              _FailureValueBlock(
                label: widget.strings.errorMessage,
                labelColor: scheme.onErrorContainer.withValues(alpha: 0.78),
                child: SelectableText(
                  message,
                  textDirection: _contentTextDirection(
                    message,
                    Directionality.of(context),
                  ),
                  textAlign: Directionality.of(context) == TextDirection.rtl
                      ? TextAlign.right
                      : TextAlign.left,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    height: 1.35,
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
            ],
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: ValueKey<String>(
                  '${widget.keyPrefix}-resource-error-${_expanded ? 'less' : 'more'}',
                ),
                style: TextButton.styleFrom(
                  foregroundColor: scheme.primary,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                label: Text(
                  _expanded ? widget.strings.less : widget.strings.more,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FailureValueBlock extends StatelessWidget {
  const _FailureValueBlock({
    required this.label,
    required this.child,
    this.labelColor,
  });

  final String label;
  final Widget child;
  final Color? labelColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          '$label :',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: labelColor ?? scheme.onSurfaceVariant,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(child: child),
      ],
    );
  }
}

class _ExpandableFailureMessage extends StatefulWidget {
  const _ExpandableFailureMessage({
    required this.message,
    required this.strings,
  });

  final String message;
  final ReportFlowStrings strings;

  @override
  State<_ExpandableFailureMessage> createState() =>
      _ExpandableFailureMessageState();
}

class _ExpandableFailureMessageState extends State<_ExpandableFailureMessage> {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant _ExpandableFailureMessage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message) _expanded = false;
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(height: 1.45);
    final direction = _contentTextDirection(
      widget.message,
      Directionality.of(context),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.message, style: style),
          maxLines: 2,
          textDirection: direction,
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final canExpand = painter.didExceedMaxLines;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              widget.message,
              key: const ValueKey<String>('render-failure-message'),
              textDirection: direction,
              textAlign: Directionality.of(context) == TextDirection.rtl
                  ? TextAlign.right
                  : TextAlign.left,
              maxLines: _expanded ? null : 2,
              overflow: _expanded
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
              style: style,
            ),
            if (canExpand || _expanded)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: ValueKey<String>(
                    _expanded ? 'render-failure-less' : 'render-failure-more',
                  ),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                  label: Text(
                    _expanded ? widget.strings.less : widget.strings.more,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

Rect? _sharePositionOrigin(BuildContext context) {
  final renderObject = context.findRenderObject();
  if (renderObject is! RenderBox || !renderObject.hasSize) return null;
  return renderObject.localToGlobal(Offset.zero) & renderObject.size;
}

Future<void> _shareDevelopmentSupport(
  BuildContext context,
  ReportFlowController controller,
  ReportFlowStrings strings,
) async {
  final shareOrigin = _sharePositionOrigin(context);
  try {
    await controller.shareDevelopmentSupportPackage(
      sharePositionOrigin: shareOrigin,
    );
  } catch (error) {
    if (!context.mounted) return;
    final failure = error is ReportFlowFailure
        ? error
        : ReportFlowFailure(
            code: ReportFlowFailureCode.developmentSupportFailed,
            diagnostic: error.toString(),
          );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(strings.failure(failure))));
  }
}

Future<void> _confirmAndClearCachedResources(
  BuildContext context,
  ReportFlowController controller,
  ReportFlowStrings strings,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      title: Text(
        strings.clearCacheWarningTitle,
        style: Theme.of(
          dialogContext,
        ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
      ),
      content: Text(
        strings.clearCacheWarningBody,
        style: Theme.of(dialogContext).textTheme.bodyMedium,
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(strings.deleteCache),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;

  try {
    await controller.clearCachedResources();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(strings.cacheCleared)));
  } catch (error) {
    if (!context.mounted) return;
    final failure = error is ReportFlowFailure
        ? error
        : ReportFlowFailure(
            code: ReportFlowFailureCode.cacheClearFailed,
            diagnostic: error.toString(),
          );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(strings.failure(failure))));
  }
}

class _InlineFailure extends StatelessWidget {
  const _InlineFailure({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: <Widget>[
              Icon(Icons.error_outline, color: scheme.onErrorContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EntryFallback extends StatelessWidget {
  const _EntryFallback({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.secondaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.info_outline, color: scheme.onSecondaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(color: scheme.onSecondaryContainer),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _TemplateQuickFilter { all, pages, thermal, a4, thermal80 }

String _templateQuickFilterLabel(
  _TemplateQuickFilter filter,
  ReportFlowStrings strings,
) => switch (filter) {
  _TemplateQuickFilter.all => strings.all,
  _TemplateQuickFilter.pages => strings.templateFilterPages,
  _TemplateQuickFilter.thermal => strings.templateFilterThermal,
  _TemplateQuickFilter.a4 => strings.templateFilterA4,
  _TemplateQuickFilter.thermal80 => strings.templateFilter80mm,
};

IconData? _templateQuickFilterIcon(_TemplateQuickFilter filter) =>
    switch (filter) {
      _TemplateQuickFilter.all => null,
      _TemplateQuickFilter.pages => Icons.description_outlined,
      _TemplateQuickFilter.thermal => Icons.receipt_long_outlined,
      _TemplateQuickFilter.a4 => null,
      _TemplateQuickFilter.thermal80 => null,
    };

bool _matchesTemplateQuickFilter(
  TemplatePresentationMetadata metadata,
  _TemplateQuickFilter filter,
) => switch (filter) {
  _TemplateQuickFilter.all => true,
  _TemplateQuickFilter.pages => metadata.layout.name == 'pages',
  _TemplateQuickFilter.thermal => metadata.layout.name == 'thermal',
  _TemplateQuickFilter.a4 => metadata.size.name == 'a4',
  _TemplateQuickFilter.thermal80 => metadata.size.name == 'thermal80',
};

String _displayTemplateName(String value) => value
    .replaceAll(
      RegExp(r'\s*\(\s*case\s*\d+\s*\)\s*', caseSensitive: false),
      ' ',
    )
    .replaceAll(RegExp(r'\s{2,}'), ' ')
    .trim();

class _SelectionPage extends StatefulWidget {
  const _SelectionPage({
    required this.state,
    required this.controller,
    required this.strings,
    required this.features,
    required this.searchController,
  });

  final ReportFlowState state;
  final ReportFlowController controller;
  final ReportFlowStrings strings;
  final BridgeUiFeatures features;
  final TextEditingController searchController;

  @override
  State<_SelectionPage> createState() => _SelectionPageState();
}

class _SelectionPageState extends State<_SelectionPage> {
  _TemplateQuickFilter _quickFilter = _TemplateQuickFilter.all;
  Map<CachedTemplate, TemplatePresentationMetadata?> _metadataByTemplate =
      Map<CachedTemplate, TemplatePresentationMetadata?>.identity();
  ReportFlowStrings? _metadataStrings;

  @override
  void initState() {
    super.initState();
    widget.searchController.addListener(_refresh);
  }

  @override
  void didUpdateWidget(covariant _SelectionPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.strings, widget.strings) ||
        !identical(oldWidget.state.templates, widget.state.templates)) {
      _metadataByTemplate =
          Map<CachedTemplate, TemplatePresentationMetadata?>.identity();
    }
    if (oldWidget.state.selectionOrigin != widget.state.selectionOrigin) {
      _quickFilter = _TemplateQuickFilter.all;
    }
  }

  TemplatePresentationMetadata? _metadataFor(CachedTemplate template) {
    if (!identical(_metadataStrings, widget.strings)) {
      _metadataStrings = widget.strings;
      _metadataByTemplate =
          Map<CachedTemplate, TemplatePresentationMetadata?>.identity();
    }
    return _metadataByTemplate.putIfAbsent(
      template,
      () => TemplatePresentationMetadata.tryFromTemplate(
        template,
        strings: widget.strings,
      ),
    );
  }

  @override
  void dispose() {
    widget.searchController.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() => setState(() {});

  void _selectQuickFilter(_TemplateQuickFilter filter) {
    if (_quickFilter == filter) return;
    setState(() => _quickFilter = filter);
  }

  void _clearLocalFilters() {
    widget.searchController.clear();
    if (_quickFilter != _TemplateQuickFilter.all) {
      setState(() => _quickFilter = _TemplateQuickFilter.all);
    }
  }

  List<CachedTemplate> _visibleTemplates() {
    final query = widget.searchController.text.trim().toLowerCase();
    return widget.state.templates
        .where((template) {
          final metadata = _metadataFor(template);
          if (metadata == null) return false;
          if (!_matchesTemplateQuickFilter(metadata, _quickFilter)) {
            return false;
          }
          if (query.isEmpty) return true;
          final displayName = _displayTemplateName(template.templateName);
          return template.searchableMetadata.contains(query) ||
              displayName.toLowerCase().contains(query);
        })
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final settingsMode =
        widget.state.selectionOrigin == TemplateSelectionOrigin.reportSettings;
    final recoveryMode =
        widget.state.selectionOrigin == TemplateSelectionOrigin.previewRecovery;
    final templates = _visibleTemplates();
    final hasFailure = widget.state.failure != null;
    final hasEmptyState = templates.isEmpty;
    final templateStartIndex =
        1 + (hasFailure ? 1 : 0) + (hasEmptyState ? 1 : 0);
    final hasLocalFilters =
        widget.searchController.text.trim().isNotEmpty ||
        _quickFilter != _TemplateQuickFilter.all;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          settingsMode ? widget.strings.settings : widget.strings.title,
        ),
        leading: IconButton(
          tooltip: settingsMode ? widget.strings.cancel : widget.strings.back,
          onPressed: widget.controller.backToPreparation,
          icon: const BackButtonIcon(),
        ),
      ),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 16),
          itemCount: templateStartIndex + templates.length,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (!settingsMode) ...<Widget>[
                      _StepHeader(
                        stepLabel: widget.strings.stepTwoOfTwo,
                        title: widget.strings.selectTemplate,
                        description: widget.strings.templateSelectionHelp(
                          widget.state.templates.length,
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],
                    TextField(
                      key: const ValueKey<String>('template-search-field'),
                      controller: widget.searchController,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: widget.strings.searchTemplates,
                        prefixIcon: widget.strings.arabic
                            ? null
                            : const Icon(Icons.search),
                        suffixIcon: widget.strings.arabic
                            ? const Icon(Icons.search)
                            : null,
                        filled: true,
                        fillColor: scheme.surface,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 15,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide(color: scheme.outlineVariant),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide(
                            color: scheme.primary,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      widget.strings.templateSelectionPrompt,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: <Widget>[
                          for (final filter in _TemplateQuickFilter.values) ...[
                            _TemplateFilterChip(
                              filter: filter,
                              selected: _quickFilter == filter,
                              strings: widget.strings,
                              enabled: !widget.state.busy,
                              onSelected: () => _selectQuickFilter(filter),
                            ),
                            if (filter != _TemplateQuickFilter.values.last)
                              const SizedBox(width: 8),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }
            if (hasFailure && index == 1) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: _InlineFailure(
                  message: widget.strings.failure(widget.state.failure),
                ),
              );
            }
            if (hasEmptyState) {
              return _TemplateEmptyState(
                strings: widget.strings,
                showClearAction: hasLocalFilters,
                onClear: _clearLocalFilters,
              );
            }
            final template = templates[index - templateStartIndex];
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 5, 16, 7),
              child: _TemplateCard(
                template: template,
                selected:
                    widget.state.selectedTemplateCode == template.templateCode,
                showMetadata: widget.features.showTemplateMetadata,
                strings: widget.strings,
                loadPublishedThumbnail:
                    widget.controller is ReportFlowPublishedThumbnailAccess
                    ? (value) =>
                          (widget.controller
                                  as ReportFlowPublishedThumbnailAccess)
                              .publishedThumbnailFor(value)
                    : null,
                onTap: widget.state.busy
                    ? null
                    : () => widget.controller.selectTemplate(
                        template.templateCode,
                      ),
              ),
            );
          },
        ),
      ),
      bottomNavigationBar: _SelectionActions(
        settingsMode: settingsMode,
        recoveryMode: recoveryMode,
        busy: widget.state.busy,
        canContinue: widget.state.selectedTemplate != null,
        strings: widget.strings,
        onCancel: widget.controller.backToPreparation,
        onContinue: settingsMode
            ? () async => widget.controller.confirmTemplateSelection()
            : widget.controller.preparePreview,
      ),
    );
  }
}

class _TemplateFilterChip extends StatelessWidget {
  const _TemplateFilterChip({
    required this.filter,
    required this.selected,
    required this.strings,
    required this.enabled,
    required this.onSelected,
  });

  final _TemplateQuickFilter filter;
  final bool selected;
  final ReportFlowStrings strings;
  final bool enabled;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final icon = _templateQuickFilterIcon(filter);
    final scheme = Theme.of(context).colorScheme;
    return ChoiceChip(
      key: ValueKey<String>('template-filter-${filter.name}'),
      selected: selected,
      showCheckmark: false,
      onSelected: enabled ? (_) => onSelected() : null,
      avatar: icon == null ? null : Icon(icon, size: 17),
      label: Text(_templateQuickFilterLabel(filter, strings)),
      labelStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
        color: selected ? scheme.primary : scheme.onSurfaceVariant,
        fontWeight: FontWeight.w700,
      ),
      selectedColor: scheme.primaryContainer.withValues(alpha: 0.55),
      backgroundColor: scheme.surface,
      side: BorderSide(
        color: selected ? scheme.primary : scheme.outlineVariant,
      ),
      shape: const StadiumBorder(),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      visualDensity: VisualDensity.compact,
    );
  }
}

class _TemplateEmptyState extends StatelessWidget {
  const _TemplateEmptyState({
    required this.strings,
    required this.showClearAction,
    required this.onClear,
  });

  final ReportFlowStrings strings;
  final bool showClearAction;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 28, 24, 36),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.search_off_outlined,
                size: 34,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                strings.noSearchResults,
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 5),
              Text(
                strings.adjustTemplateSearchOrFilters,
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if (showClearAction) ...<Widget>[
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  key: const ValueKey<String>('template-clear-filters'),
                  onPressed: onClear,
                  icon: const Icon(Icons.filter_alt_off_outlined),
                  label: Text(strings.clearTemplateFilters),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectionActions extends StatelessWidget {
  const _SelectionActions({
    required this.settingsMode,
    required this.recoveryMode,
    required this.busy,
    required this.canContinue,
    required this.strings,
    required this.onCancel,
    required this.onContinue,
  });

  final bool settingsMode;
  final bool recoveryMode;
  final bool busy;
  final bool canContinue;
  final ReportFlowStrings strings;
  final VoidCallback onCancel;
  final Future<void> Function() onContinue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
    );
    return Material(
      elevation: 8,
      color: scheme.surface,
      surfaceTintColor: scheme.surface,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final stacked =
                constraints.maxWidth < 320 ||
                MediaQuery.textScalerOf(context).scale(1) >= 1.3;
            final secondary = OutlinedButton(
              onPressed: busy ? null : onCancel,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 54),
                shape: shape,
              ),
              child: Text(
                settingsMode || recoveryMode ? strings.cancel : strings.back,
              ),
            );
            final primary = FilledButton(
              onPressed: busy || !canContinue
                  ? null
                  : () => unawaited(onContinue()),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 54),
                shape: shape,
              ),
              child: Text(
                settingsMode || recoveryMode
                    ? strings.useTemplate
                    : strings.adoptAndOpenReport,
                maxLines: stacked ? null : 1,
                overflow: stacked
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
                softWrap: stacked,
                textAlign: TextAlign.center,
              ),
            );
            if (stacked) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  secondary,
                  const SizedBox(height: 8),
                  primary,
                ],
              );
            }
            return SizedBox(
              height: 54,
              child: Row(
                children: <Widget>[
                  Expanded(flex: 4, child: secondary),
                  const SizedBox(width: 10),
                  Expanded(flex: 6, child: primary),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _SettingsPage extends StatelessWidget {
  const _SettingsPage({
    required this.state,
    required this.controller,
    required this.strings,
    required this.features,
  });

  final ReportFlowState state;
  final ReportFlowController controller;
  final ReportFlowStrings strings;
  final BridgeUiFeatures features;

  @override
  Widget build(BuildContext context) {
    final template = state.selectedTemplate ?? state.committedTemplate;
    final scheme = Theme.of(context).colorScheme;
    final openTemplateSelection = state.busy
        ? null
        : () => controller.openTemplateSelection(
            origin: TemplateSelectionOrigin.reportSettings,
          );
    return Scaffold(
      appBar: AppBar(
        title: Text(strings.settings),
        leading: IconButton(
          tooltip: strings.cancel,
          onPressed: state.busy ? null : controller.cancelSettings,
          icon: const Icon(Icons.close),
        ),
      ),
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 104),
              children: <Widget>[
                _SettingsSectionTitle(strings.defaultTemplate),
                const SizedBox(height: 8),
                if (template != null && features.showCurrentTemplate)
                  _CurrentTemplateCard(
                    key: const ValueKey<String>('settings-current-template'),
                    template: template,
                    strings: strings,
                    onChangeTemplate: openTemplateSelection,
                  )
                else
                  _SettingsSurface(
                    child: _SettingsActionTile(
                      key: const ValueKey<String>('settings-change-template'),
                      icon: Icons.description_outlined,
                      title: strings.changeTemplate,
                      onTap: openTemplateSelection,
                    ),
                  ),
                if (features.showPrint &&
                    controller.thermalPrinterSettings != null) ...<Widget>[
                  const SizedBox(height: 16),
                  _SettingsSectionTitle(strings.printingSection),
                  const SizedBox(height: 8),
                  _SettingsSurface(
                    child: ValueListenableBuilder<ThermalPrinterSettingsState>(
                      valueListenable: controller.thermalPrinterSettings!,
                      builder: (context, printerState, _) =>
                          _SettingsActionTile(
                            key: const ValueKey<String>(
                              'settings-thermal-printer-row',
                            ),
                            icon: Icons.print_outlined,
                            title: printerState.profile == null
                                ? strings.configureThermalPrinter
                                : printerState.profile!.displayName,
                            description: printerState.profile == null
                                ? strings.noDefaultPrinterConfigured
                                : strings.thermalPrinterSettingsDescription,
                            onTap: state.busy
                                ? null
                                : () => Navigator.of(context).push<void>(
                                    MaterialPageRoute<void>(
                                      builder: (_) =>
                                          ThermalPrinterSettingsScreen(
                                            controller: controller
                                                .thermalPrinterSettings!,
                                            localeOverride: controller
                                                .request
                                                .localeOverride,
                                          ),
                                    ),
                                  ),
                          ),
                    ),
                  ),
                ],
                if (features.allowOfflineMode) ...<Widget>[
                  const SizedBox(height: 16),
                  _SettingsSectionTitle(strings.presenterMode),
                  const SizedBox(height: 8),
                  _ModeControl(
                    selected: state.settingsDraft?.mode ?? state.selectedMode,
                    enabled: !state.busy,
                    offlineAvailable: state.presenterCached,
                    strings: strings,
                    onChanged: controller.selectMode,
                  ),
                ],
                const SizedBox(height: 16),
                _SettingsSectionTitle(strings.resources),
                const SizedBox(height: 8),
                _SettingsSurface(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _SettingsActionTile(
                        key: const ValueKey<String>(
                          'settings-templates-resource-row',
                        ),
                        icon: Icons.description_outlined,
                        title: strings.selectedTemplatesResource,
                        titleFontWeight: FontWeight.w600,
                        trailing: _SettingsResourceStatusBadge(
                          label: _templateResourceStatus(state, strings),
                        ),
                        onTap: state.busy
                            ? null
                            : () => controller.openResourcePreparation(
                                ResourcePreparationOrigin.reportSettings,
                              ),
                      ),
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: scheme.outlineVariant.withValues(alpha: 0.62),
                      ),
                      _SettingsActionTile(
                        key: const ValueKey<String>(
                          'settings-presenter-resource-row',
                        ),
                        icon: Icons.web_asset_outlined,
                        title: strings.selectedPresenterResource,
                        titleFontWeight: FontWeight.w600,
                        trailing: _SettingsResourceStatusBadge(
                          label: _presenterResourceStatus(state, strings),
                        ),
                        onTap: state.busy
                            ? null
                            : () => controller.openResourcePreparation(
                                ResourcePreparationOrigin.reportSettings,
                              ),
                      ),
                    ],
                  ),
                ),
                if (controller.supportActionsAvailable) ...<Widget>[
                  const SizedBox(height: 16),
                  _SettingsSectionTitle(strings.maintenanceAndSupport),
                  const SizedBox(height: 8),
                  _SettingsSupportActions(
                    state: state,
                    controller: controller,
                    strings: strings,
                    showDevelopmentSupport: features.showDevelopmentSupport,
                  ),
                ],
                if (state.failure != null) ...<Widget>[
                  const SizedBox(height: 12),
                  _InlineFailure(message: strings.failure(state.failure)),
                ],
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: Material(
        elevation: 2,
        color: scheme.surface,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stacked =
                  constraints.maxWidth < 320 ||
                  MediaQuery.textScalerOf(context).scale(1) >= 1.3;
              final cancel = OutlinedButton(
                onPressed: state.busy ? null : controller.cancelSettings,
                child: Text(
                  strings.cancel,
                  maxLines: stacked ? null : 1,
                  overflow: stacked
                      ? TextOverflow.visible
                      : TextOverflow.ellipsis,
                  softWrap: stacked,
                  textAlign: TextAlign.center,
                ),
              );
              final save = FilledButton(
                onPressed: state.busy || template == null
                    ? null
                    : () => unawaited(controller.commitSettings()),
                child: Text(
                  strings.saveAndRefresh,
                  maxLines: stacked ? null : 1,
                  overflow: stacked
                      ? TextOverflow.visible
                      : TextOverflow.ellipsis,
                  softWrap: stacked,
                  textAlign: TextAlign.center,
                ),
              );
              if (stacked) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[cancel, const SizedBox(height: 8), save],
                );
              }
              return SizedBox(
                height: 52,
                child: Row(
                  children: <Widget>[
                    Expanded(flex: 4, child: cancel),
                    const SizedBox(width: 8),
                    Expanded(flex: 6, child: save),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SettingsSectionTitle extends StatelessWidget {
  const _SettingsSectionTitle(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Text(
    label,
    style: Theme.of(
      context,
    ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w900),
  );
}

class _SettingsSurface extends StatelessWidget {
  const _SettingsSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Color.alphaBlend(
        scheme.onSurface.withValues(alpha: 0.012),
        scheme.surface,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.78)),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class _SettingsLeadingIcon extends StatelessWidget {
  const _SettingsLeadingIcon({required this.icon, this.destructive = false});

  final IconData icon;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = destructive ? scheme.error : scheme.primary;
    final background = destructive
        ? scheme.errorContainer.withValues(alpha: 0.62)
        : scheme.primaryContainer.withValues(alpha: 0.58);
    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(color: background, shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Icon(icon, color: foreground, size: 22),
    );
  }
}

class _SettingsActionTile extends StatelessWidget {
  const _SettingsActionTile({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
    this.description,
    this.destructive = false,
    this.loading = false,
    this.trailing,
    this.titleFontWeight = FontWeight.w800,
  });

  final IconData icon;
  final String title;
  final String? description;
  final VoidCallback? onTap;
  final bool destructive;
  final bool loading;
  final Widget? trailing;
  final FontWeight titleFontWeight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final titleColor = destructive ? scheme.error : scheme.onSurface;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      minVerticalPadding: 8,
      leading: loading
          ? Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.58),
                shape: BoxShape.circle,
              ),
              padding: const EdgeInsets.all(11),
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: scheme.primary,
              ),
            )
          : _SettingsLeadingIcon(icon: icon, destructive: destructive),
      title: Text(
        title,
        style: TextStyle(color: titleColor, fontWeight: titleFontWeight),
      ),
      subtitle: description == null
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                description!,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ),
      trailing:
          trailing ??
          Icon(
            Icons.chevron_right_rounded,
            color: destructive
                ? scheme.error.withValues(alpha: 0.82)
                : scheme.onSurfaceVariant,
          ),
      enabled: onTap != null,
      onTap: onTap,
    );
  }
}

class _SettingsSupportActions extends StatelessWidget {
  const _SettingsSupportActions({
    required this.state,
    required this.controller,
    required this.strings,
    required this.showDevelopmentSupport,
  });

  final ReportFlowState state;
  final ReportFlowController controller;
  final ReportFlowStrings strings;
  final bool showDevelopmentSupport;

  @override
  Widget build(BuildContext context) {
    final sharingSupport = state.supportShare == ReportOperationStatus.running;
    final actions = <Widget>[
      if (showDevelopmentSupport)
        _SettingsActionTile(
          key: const ValueKey<String>('settings-support-share-row'),
          icon: Icons.ios_share_outlined,
          title: sharingSupport
              ? strings.preparingDevelopmentSupportShare
              : strings.sendReportDataToDevelopment,
          description: strings.developmentSupportDescription,
          titleFontWeight: FontWeight.w600,
          loading: sharingSupport,
          onTap: state.busy
              ? null
              : () => unawaited(
                  _shareDevelopmentSupport(context, controller, strings),
                ),
        ),
      _SettingsActionTile(
        key: const ValueKey<String>('settings-clear-cache-row'),
        icon: Icons.delete_outline_rounded,
        title: strings.clearCacheFiles,
        description: strings.clearCacheFilesDescription,
        destructive: true,
        titleFontWeight: FontWeight.w600,
        onTap: state.busy
            ? null
            : () => unawaited(
                _confirmAndClearCachedResources(context, controller, strings),
              ),
      ),
    ];
    return _SettingsSurface(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (var index = 0; index < actions.length; index++) ...<Widget>[
            actions[index],
            if (index != actions.length - 1)
              Divider(
                height: 1,
                thickness: 1,
                color: Theme.of(
                  context,
                ).colorScheme.outlineVariant.withValues(alpha: 0.62),
              ),
          ],
        ],
      ),
    );
  }
}

class _ModeControl extends StatelessWidget {
  const _ModeControl({
    required this.selected,
    required this.enabled,
    required this.offlineAvailable,
    required this.strings,
    required this.onChanged,
  });

  final PresenterModePreference selected;
  final bool enabled;
  final bool offlineAvailable;
  final ReportFlowStrings strings;
  final ValueChanged<PresenterModePreference> onChanged;

  @override
  Widget build(BuildContext context) {
    final offline = selected == PresenterModePreference.offline;
    return _SettingsSurface(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SwitchListTile.adaptive(
            key: const ValueKey<String>('settings-offline-mode-row'),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 2,
            ),
            secondary: _SettingsLeadingIcon(
              icon: offline ? Icons.wifi_off_rounded : Icons.wifi_rounded,
            ),
            title: Text(
              strings.usePresenterOffline,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              !offlineAvailable
                  ? strings.presenterOfflineUnavailableHelp
                  : offline
                  ? strings.presenterOfflineHelp
                  : strings.presenterOnlineHelp,
            ),
            value: offline,
            onChanged: !enabled || (!offline && !offlineAvailable)
                ? null
                : (value) => onChanged(
                    value
                        ? PresenterModePreference.offline
                        : PresenterModePreference.online,
                  ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  offline ? Icons.wifi_off_rounded : Icons.wifi_rounded,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    offline
                        ? strings.selectedOfflineMode
                        : strings.selectedOnlineMode,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _templateResourceStatus(
  ReportFlowState state,
  ReportFlowStrings strings,
) {
  if (state.templateSync == ReportOperationStatus.failed ||
      state.templateSyncFailure != null) {
    return strings.resourceNeedsAttention;
  }
  if (state.templateCatalogCount > 0 || state.templatesReady) {
    return strings.resourceReady;
  }
  if (state.templateSync == ReportOperationStatus.running) {
    return strings.resourceUpdating;
  }
  return strings.resourceNotChecked;
}

String _presenterResourceStatus(
  ReportFlowState state,
  ReportFlowStrings strings,
) {
  if (state.presenterSync == ReportOperationStatus.failed ||
      state.presenterSyncFailure != null) {
    return strings.resourceNeedsAttention;
  }
  if (state.presenterCached) return strings.resourceCached;
  if (state.presenterSync == ReportOperationStatus.running) {
    return strings.resourceUpdating;
  }
  return strings.resourceNotChecked;
}

class _SettingsResourceStatusBadge extends StatelessWidget {
  const _SettingsResourceStatusBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      Chip(
        label: Text(label),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: EdgeInsets.zero,
      ),
      const SizedBox(width: 2),
      Icon(Icons.chevron_right_rounded, color: Theme.of(context).hintColor),
    ],
  );
}

class _CurrentTemplateCard extends StatelessWidget {
  const _CurrentTemplateCard({
    super.key,
    required this.template,
    required this.strings,
    required this.onChangeTemplate,
  });

  final CachedTemplate template;
  final ReportFlowStrings strings;
  final VoidCallback? onChangeTemplate;

  @override
  Widget build(BuildContext context) {
    final metadata = TemplatePresentationMetadata.tryFromTemplate(
      template,
      strings: strings,
    );
    if (metadata == null) {
      return const SizedBox.shrink();
    }
    final displayName = _displayTemplateName(template.templateName);
    final label =
        '${strings.currentTemplate}: $displayName, '
        '${metadata.reportTypeLabel}, ${metadata.languageLabel}, '
        '${metadata.layoutLabel}, ${metadata.sizeLabel}, '
        '${metadata.orientationLabel}, ${metadata.versionLabel}';
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      selected: true,
      label: label,
      child: ExcludeSemantics(
        child: Material(
          key: const ValueKey<String>('settings-current-template-surface'),
          color: Color.alphaBlend(
            scheme.primary.withValues(alpha: 0.018),
            scheme.surface,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: scheme.primary.withValues(alpha: 0.78),
              width: 1.2,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                TemplatePreview(metadata: metadata, width: 82, height: 104),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              displayName,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textDirection: _contentTextDirection(
                                displayName,
                                Directionality.of(context),
                              ),
                              textAlign: TextAlign.start,
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w900),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            Icons.check_circle,
                            color: scheme.primary,
                            size: 28,
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.055),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: scheme.primary.withValues(alpha: 0.28),
                            ),
                          ),
                          child: Text(
                            strings.currentTemplate,
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w800,
                                ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: <Widget>[
                          _MetadataChip(metadata.reportTypeLabel),
                          _MetadataChip(metadata.languageLabel),
                          _MetadataChip(metadata.layoutLabel),
                          _MetadataChip(metadata.sizeLabel),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: OutlinedButton.icon(
                          key: const ValueKey<String>(
                            'settings-change-template-action',
                          ),
                          onPressed: onChangeTemplate,
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          label: Text(
                            strings.changeTemplate,
                            maxLines: 2,
                            textAlign: TextAlign.center,
                          ),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 38),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TemplateCard extends StatefulWidget {
  const _TemplateCard({
    required this.template,
    required this.selected,
    required this.showMetadata,
    required this.strings,
    this.loadPublishedThumbnail,
    required this.onTap,
  });

  final CachedTemplate template;
  final bool selected;
  final bool showMetadata;
  final ReportFlowStrings strings;
  final Future<Uint8List?> Function(CachedTemplate template)?
  loadPublishedThumbnail;
  final VoidCallback? onTap;

  @override
  State<_TemplateCard> createState() => _TemplateCardState();
}

class _TemplateCardState extends State<_TemplateCard> {
  ScrollPosition? _scrollPosition;
  Uint8List? _thumbnailBytes;
  bool _thumbnailRequested = false;
  int _thumbnailGeneration = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(position, _scrollPosition)) return;
    _scrollPosition?.removeListener(_checkThumbnailVisibility);
    _scrollPosition = position;
    _scrollPosition?.addListener(_checkThumbnailVisibility);
    _scheduleThumbnailVisibilityCheck();
  }

  @override
  void didUpdateWidget(covariant _TemplateCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldRef = oldWidget.template.publishedThumbnail;
    final newRef = widget.template.publishedThumbnail;
    if (oldWidget.template.templateCode != widget.template.templateCode ||
        oldRef != newRef) {
      _thumbnailGeneration++;
      _thumbnailBytes = null;
      _thumbnailRequested = false;
      _scheduleThumbnailVisibilityCheck();
    }
  }

  @override
  void dispose() {
    _thumbnailGeneration++;
    _scrollPosition?.removeListener(_checkThumbnailVisibility);
    super.dispose();
  }

  void _scheduleThumbnailVisibilityCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkThumbnailVisibility();
    });
  }

  void _checkThumbnailVisibility() {
    final loader = widget.loadPublishedThumbnail;
    if (_thumbnailRequested || loader == null) return;
    final descriptor = widget.template.publishedThumbnail;
    if (descriptor == null || !descriptor.available) return;
    final position = _scrollPosition;
    final object = context.findRenderObject();
    if (position == null || object is! RenderBox || !object.hasSize) return;
    final viewport = RenderAbstractViewport.maybeOf(object);
    if (viewport == null) return;
    final itemOffset = viewport.getOffsetToReveal(object, 0).offset;
    final itemEnd = itemOffset + object.size.height;
    final visibleStart = position.pixels - 200;
    final visibleEnd = position.pixels + position.viewportDimension + 200;
    if (itemEnd < visibleStart || itemOffset > visibleEnd) return;
    _thumbnailRequested = true;
    // Capture the requested version before the async boundary. A list cell
    // can be reused for another template while the original GET is pending.
    final requestedTemplate = widget.template;
    final generation = _thumbnailGeneration;
    unawaited(_loadThumbnail(loader, requestedTemplate, generation));
  }

  Future<void> _loadThumbnail(
    Future<Uint8List?> Function(CachedTemplate template) loader,
    CachedTemplate requestedTemplate,
    int generation,
  ) async {
    try {
      final bytes = await loader(requestedTemplate);
      if (!mounted ||
          bytes == null ||
          generation != _thumbnailGeneration ||
          widget.template.templateCode != requestedTemplate.templateCode ||
          widget.template.publishedThumbnail !=
              requestedTemplate.publishedThumbnail) {
        return;
      }
      setState(() => _thumbnailBytes = bytes);
    } on Object {
      // A missing/unauthorized image leaves the existing silhouette in place.
    }
  }

  @override
  Widget build(BuildContext context) {
    final metadata = TemplatePresentationMetadata.tryFromTemplate(
      widget.template,
      strings: widget.strings,
    );
    if (metadata == null) {
      return const SizedBox.shrink();
    }
    final displayName = _displayTemplateName(widget.template.templateName);
    final label =
        '$displayName, ${metadata.description}, '
        '${metadata.reportTypeLabel}, ${metadata.languageLabel}, '
        '${metadata.layoutLabel}, ${metadata.sizeLabel}, '
        '${metadata.orientationLabel}, ${metadata.versionLabel}';
    final scheme = Theme.of(context).colorScheme;
    final selectedSurface = Color.alphaBlend(
      scheme.primary.withValues(alpha: 0.08),
      scheme.surface,
    );

    return Semantics(
      button: true,
      enabled: widget.onTap != null,
      selected: widget.selected,
      label: label,
      child: ExcludeSemantics(
        child: Material(
          key: ValueKey<String>(
            'template-card-${widget.template.templateCode}',
          ),
          color: widget.selected ? selectedSurface : scheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
              color: widget.selected ? scheme.primary : scheme.outlineVariant,
              width: widget.selected ? 1.8 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final textScale = MediaQuery.textScalerOf(context).scale(1);
                final compact = constraints.maxWidth < 360 || textScale >= 1.6;
                final previewWidth = compact ? 86.0 : 94.0;
                final previewHeight = compact ? 108.0 : 118.0;
                return Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      TemplatePreview(
                        metadata: metadata,
                        publishedImageBytes: _thumbnailBytes,
                        width: previewWidth,
                        height: previewHeight,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              displayName,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textDirection: _contentTextDirection(
                                displayName,
                                Directionality.of(context),
                              ),
                              textAlign: TextAlign.start,
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                            if (widget.showMetadata) ...<Widget>[
                              const SizedBox(height: 5),
                              Text(
                                metadata.description,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textDirection: _contentTextDirection(
                                  metadata.description,
                                  Directionality.of(context),
                                ),
                                textAlign: TextAlign.start,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: <Widget>[
                                  _MetadataChip(metadata.reportTypeLabel),
                                  _MetadataChip(metadata.languageLabel),
                                  _MetadataChip(metadata.layoutLabel),
                                  _MetadataChip(metadata.sizeLabel),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Padding(
                        padding: const EdgeInsets.only(top: 34),
                        child: _TemplateSelectionIndicator(
                          templateCode: widget.template.templateCode,
                          selected: widget.selected,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _TemplateSelectionIndicator extends StatelessWidget {
  const _TemplateSelectionIndicator({
    required this.templateCode,
    required this.selected,
  });

  final String templateCode;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: ValueKey<String>('template-selection-$templateCode'),
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: selected ? scheme.primary : Colors.transparent,
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? scheme.primary : scheme.outline,
          width: selected ? 1.5 : 2,
        ),
      ),
      alignment: Alignment.center,
      child: selected
          ? Icon(Icons.check, size: 18, color: scheme.onPrimary)
          : null,
    );
  }
}

class _MetadataChip extends StatelessWidget {
  const _MetadataChip(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: theme.colorScheme.surfaceContainerLow,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        child: Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

enum _PreviewViewerState { waiting, ready, failed }

class _PreviewPage extends StatefulWidget {
  const _PreviewPage({
    required this.state,
    required this.controller,
    required this.strings,
    required this.features,
    required this.pdfPreview,
    required this.presenterSurface,
    required this.presenterSurfaceFactory,
    required this.onClose,
    required this.onCancelOpening,
  });

  final ReportFlowState state;
  final ReportFlowController controller;
  final ReportFlowStrings strings;
  final BridgeUiFeatures features;
  final BridgePdfPreviewConfig pdfPreview;
  final HeadlessPresenterSurface? presenterSurface;
  final HeadlessPresenterSurfaceFactory? presenterSurfaceFactory;
  final Future<void> Function() onClose;
  final VoidCallback onCancelOpening;

  @override
  State<_PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<_PreviewPage> {
  static const _loadingExitDuration = Duration(milliseconds: 180);

  _PreviewViewerState _viewerState = _PreviewViewerState.waiting;
  bool _loadingExitComplete = false;
  Timer? _loadingExitTimer;

  @override
  void didUpdateWidget(covariant _PreviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldSessionId = oldWidget.state.presenterLaunch?.sessionId;
    final newSessionId = widget.state.presenterLaunch?.sessionId;
    if (oldSessionId != newSessionId) {
      _loadingExitTimer?.cancel();
      _viewerState = _PreviewViewerState.waiting;
      _loadingExitComplete = false;
    }
  }

  @override
  void dispose() {
    _loadingExitTimer?.cancel();
    super.dispose();
  }

  bool get _viewerTerminal => _viewerState != _PreviewViewerState.waiting;

  void _scheduleLoadingExit() {
    _loadingExitTimer?.cancel();
    if (MediaQuery.disableAnimationsOf(context)) {
      _loadingExitComplete = true;
      return;
    }
    _loadingExitComplete = false;
    _loadingExitTimer = Timer(_loadingExitDuration, () {
      if (!mounted || _loadingExitComplete) return;
      setState(() => _loadingExitComplete = true);
    });
  }

  void _markViewerReady() {
    if (!mounted || _viewerState == _PreviewViewerState.ready) return;
    setState(() {
      _viewerState = _PreviewViewerState.ready;
      _scheduleLoadingExit();
    });
  }

  void _markViewerFailed(Object _) {
    if (!mounted || _viewerState == _PreviewViewerState.failed) return;
    setState(() {
      _viewerState = _PreviewViewerState.failed;
      _scheduleLoadingExit();
    });
  }

  ReportPreviewLoadingStage get _loadingStage =>
      widget.state.renderStatus == PresenterRenderStatus.loading
      ? ReportPreviewLoadingStage.preparingReport
      : ReportPreviewLoadingStage.openingPreview;

  Future<void> _print(BuildContext context) async {
    try {
      await widget.controller.printPdf();
    } catch (error) {
      if (!context.mounted) return;
      final failure = error is ReportFlowFailure
          ? error
          : ReportFlowFailure(
              code: ReportFlowFailureCode.printFailed,
              diagnostic: error.toString(),
            );
      final printerSettings = widget.controller.thermalPrinterSettings;
      if (failure.code == ReportFlowFailureCode.printSetupRequired &&
          printerSettings != null) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => ThermalPrinterSettingsScreen(
              controller: printerSettings,
              localeOverride: widget.controller.request.localeOverride,
            ),
          ),
        );
        return;
      }
      final needsPrinterSettings =
          failure.code ==
              ReportFlowFailureCode.savedBluetoothPrinterUnavailable ||
          failure.code == ReportFlowFailureCode.bluetoothPermissionDenied;
      if (needsPrinterSettings && printerSettings != null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(widget.strings.failure(failure)),
              action: SnackBarAction(
                label: widget.strings.settings,
                onPressed: () {
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => ThermalPrinterSettingsScreen(
                        controller: printerSettings,
                        localeOverride:
                            widget.controller.request.localeOverride,
                      ),
                    ),
                  );
                },
              ),
            ),
          );
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(widget.strings.failure(failure))),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final failed = state.stage == ReportFlowStage.failed;
    final launch = state.presenterLaunch!;
    final template = state.committedTemplate ?? state.selectedTemplate!;
    final loading = !failed && !_viewerTerminal;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final closeAction = state.exportAction != null
        ? null
        : loading
        ? widget.onCancelOpening
        : widget.onClose;

    return Scaffold(
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: BridgePresenterView(
              launch: launch,
              templateName: template.templateName,
              controller: widget.controller,
              surfaceBinding: widget.controller.presenterSurface,
              presenterSurface: widget.presenterSurface,
              headlessSurfaceFactory: widget.presenterSurfaceFactory,
              pdfPreview: widget.pdfPreview,
              showInternalLoadingIndicator: false,
              onViewerFirstFrame: _markViewerReady,
              onPreviewError: _markViewerFailed,
            ),
          ),
          if (!failed)
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !loading,
                child: ExcludeSemantics(
                  excluding: !loading,
                  child: AnimatedSwitcher(
                    duration: reducedMotion
                        ? Duration.zero
                        : _loadingExitDuration,
                    child: loading
                        ? ReportPreviewLoadingOverlay(
                            key: const ValueKey<String>(
                              'bridge-preview-loading-layer',
                            ),
                            stage: _loadingStage,
                            strings: widget.strings,
                            previewConfig: widget.pdfPreview,
                            onClose: closeAction == null
                                ? null
                                : () =>
                                      unawaited(Future<void>.sync(closeAction)),
                          )
                        : const SizedBox.shrink(
                            key: ValueKey<String>(
                              'bridge-preview-loading-complete',
                            ),
                          ),
                  ),
                ),
              ),
            ),
          if (failed)
            Positioned.fill(
              child: _RenderFailureOverlay(
                state: state,
                controller: widget.controller,
                strings: widget.strings,
                features: widget.features,
              ),
            ),
          if (!loading)
            Positioned.fill(
              child: SafeArea(
                bottom: false,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 22, top: 10),
                    child: ReportPreviewCloseButton(
                      strings: widget.strings,
                      onPressed: closeAction == null
                          ? null
                          : () => unawaited(Future<void>.sync(closeAction)),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: failed
          ? null
          : PresenterActionDock(
              saveLabel: widget.strings.savePdf,
              shareLabel: widget.strings.share,
              printLabel: switch (state.printProgress?.phase) {
                ThermalPrintPhase.preparing => widget.strings.preparingPrint,
                ThermalPrintPhase.connecting =>
                  widget.strings.connectingPrinter,
                ThermalPrintPhase.rasterizing => widget.strings.preparingPrint,
                ThermalPrintPhase.transmitting =>
                  widget.strings.sendingToPrinter,
                ThermalPrintPhase.printing => widget.strings.sendingToPrinter,
                null => widget.strings.print,
              },
              settingsLabel: widget.strings.settings,
              showSavePdf: widget.features.showSavePdf,
              showSharePdf: widget.features.showSharePdf,
              showPrint: widget.features.showPrint,
              showSettings: widget.features.showSettings,
              settingsEnabled: _viewerTerminal && _loadingExitComplete,
              outputEnabled:
                  _viewerTerminal &&
                  _loadingExitComplete &&
                  widget.controller.outputReady,
              busyAction: state.exportAction,
              onSave: () => unawaited(widget.controller.savePdf()),
              onShare: () => unawaited(widget.controller.sharePdf()),
              onPrint: () => unawaited(_print(context)),
              onSettings: widget.controller.editSettings,
            ),
    );
  }
}

class _RenderFailureOverlay extends StatelessWidget {
  const _RenderFailureOverlay({
    required this.state,
    required this.controller,
    required this.strings,
    required this.features,
  });

  final ReportFlowState state;
  final ReportFlowController controller;
  final ReportFlowStrings strings;
  final BridgeUiFeatures features;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final failure =
        state.failure ??
        const ReportFlowFailure(code: ReportFlowFailureCode.unknown);
    final recovery = classifyReportRecovery(failure);
    final code = _failureCodeValue(failure);
    final canOpenSettings =
        recovery != ReportRecoveryKind.generic &&
        features.showSettings &&
        state.presenterLaunch != null &&
        state.stage == ReportFlowStage.failed &&
        !state.busy;

    return ColoredBox(
      color: scheme.scrim.withValues(alpha: 0.58),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final centeredHeight = (constraints.maxHeight - 88)
                .clamp(0.0, double.infinity)
                .toDouble();
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(0, 64, 0, 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: centeredHeight),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Card(
                      key: const ValueKey<String>('render-failure-card'),
                      margin: const EdgeInsets.symmetric(horizontal: 24),
                      clipBehavior: Clip.antiAlias,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Center(
                              child: Container(
                                width: 72,
                                height: 72,
                                decoration: BoxDecoration(
                                  color: scheme.errorContainer,
                                  shape: BoxShape.circle,
                                ),
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: <Widget>[
                                    Icon(
                                      Icons.description_outlined,
                                      size: 36,
                                      color: scheme.onErrorContainer,
                                    ),
                                    Positioned(
                                      bottom: 8,
                                      child: Icon(
                                        Icons.warning_rounded,
                                        size: 22,
                                        color: scheme.error,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              strings.renderFailureTitle,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.w900),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              strings.recoveryDescription(recovery),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyLarge,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              strings.recoveryNextStep(recovery),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 8),
                            ExpansionTile(
                              key: const ValueKey<String>(
                                'render-failure-technical-details',
                              ),
                              tilePadding: EdgeInsets.zero,
                              childrenPadding: const EdgeInsets.only(bottom: 8),
                              title: Text(strings.technicalDetails),
                              children: <Widget>[
                                _FailureValueBlock(
                                  label: strings.errorCode,
                                  child: SelectableText(
                                    code,
                                    key: const ValueKey<String>(
                                      'render-failure-code',
                                    ),
                                    textDirection: TextDirection.ltr,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(fontFamily: 'monospace'),
                                  ),
                                ),
                                if (failure.technicalCategory != null &&
                                    failure.technicalCategory!
                                        .trim()
                                        .isNotEmpty)
                                  _FailureValueBlock(
                                    label: strings.technicalCategory,
                                    child: SelectableText(
                                      failure.technicalCategory!.trim(),
                                      textDirection: TextDirection.ltr,
                                    ),
                                  ),
                                if (failure.technicalPath != null &&
                                    failure.technicalPath!.trim().isNotEmpty)
                                  _FailureValueBlock(
                                    label: strings.technicalPath,
                                    child: SelectableText(
                                      failure.technicalPath!.trim(),
                                      key: const ValueKey<String>(
                                        'render-failure-technical-path',
                                      ),
                                      textDirection: TextDirection.ltr,
                                    ),
                                  ),
                                if (failure.diagnostic != null &&
                                    failure.diagnostic!.trim().isNotEmpty)
                                  _FailureValueBlock(
                                    label: strings.errorMessage,
                                    child: SelectableText(
                                      failure.diagnostic!.trim(),
                                      textDirection: _contentTextDirection(
                                        failure.diagnostic!,
                                        Directionality.of(context),
                                      ),
                                    ),
                                  ),
                                for (final key in const <String>[
                                  'source',
                                  'sessionId',
                                ])
                                  if (failure.details[key] is String &&
                                      (failure.details[key] as String)
                                          .trim()
                                          .isNotEmpty)
                                    _FailureValueBlock(
                                      label: key,
                                      child: SelectableText(
                                        (failure.details[key] as String).trim(),
                                        textDirection: TextDirection.ltr,
                                      ),
                                    ),
                              ],
                            ),
                            const SizedBox(height: 18),
                            Divider(color: scheme.outlineVariant),
                            const SizedBox(height: 12),
                            LayoutBuilder(
                              builder: (context, _) {
                                final change = OutlinedButton.icon(
                                  key: const ValueKey<String>(
                                    'render-failure-change-template',
                                  ),
                                  onPressed: state.busy
                                      ? null
                                      : () => controller.openTemplateSelection(
                                          origin: TemplateSelectionOrigin
                                              .previewRecovery,
                                        ),
                                  icon: const Icon(Icons.description_outlined),
                                  label: Text(
                                    strings.changeTemplate,
                                    textAlign: TextAlign.center,
                                  ),
                                );
                                final primaryLabel = switch (recovery) {
                                  ReportRecoveryKind.invalidStyle =>
                                    canOpenSettings
                                        ? strings.settings
                                        : strings.changeTemplate,
                                  ReportRecoveryKind.templates =>
                                    strings.updateTemplates,
                                  ReportRecoveryKind.presenterResources =>
                                    strings.prepareAndSynchronize,
                                  ReportRecoveryKind.generic => strings.retry,
                                };
                                final primaryAction = switch (recovery) {
                                  ReportRecoveryKind.invalidStyle =>
                                    canOpenSettings
                                        ? controller.editSettings
                                        : () =>
                                              controller.openTemplateSelection(
                                                origin: TemplateSelectionOrigin
                                                    .previewRecovery,
                                              ),
                                  ReportRecoveryKind.templates ||
                                  ReportRecoveryKind.presenterResources =>
                                    () => controller.openResourcePreparation(
                                      ResourcePreparationOrigin.previewRecovery,
                                    ),
                                  ReportRecoveryKind.generic => () => unawaited(
                                    controller.retry(),
                                  ),
                                };
                                final primary = FilledButton.icon(
                                  key: const ValueKey<String>(
                                    'render-failure-primary-action',
                                  ),
                                  onPressed: state.busy ? null : primaryAction,
                                  icon: Icon(switch (recovery) {
                                    ReportRecoveryKind.invalidStyle =>
                                      canOpenSettings
                                          ? Icons.settings_outlined
                                          : Icons.description_outlined,
                                    ReportRecoveryKind.templates ||
                                    ReportRecoveryKind.presenterResources =>
                                      Icons.sync_rounded,
                                    ReportRecoveryKind.generic => Icons.refresh,
                                  }),
                                  label: Text(
                                    primaryLabel,
                                    textAlign: TextAlign.center,
                                  ),
                                );
                                final retry = OutlinedButton.icon(
                                  key: const ValueKey<String>(
                                    'render-failure-retry',
                                  ),
                                  onPressed: state.busy
                                      ? null
                                      : () => unawaited(controller.retry()),
                                  icon: const Icon(Icons.refresh),
                                  label: Text(strings.retry),
                                );
                                final secondary = switch (recovery) {
                                  ReportRecoveryKind.invalidStyle =>
                                    canOpenSettings ? change : retry,
                                  ReportRecoveryKind.templates ||
                                  ReportRecoveryKind.presenterResources =>
                                    change,
                                  ReportRecoveryKind.generic => change,
                                };
                                final showTertiary = canOpenSettings;
                                final tertiary =
                                    recovery == ReportRecoveryKind.invalidStyle
                                    ? retry
                                    : OutlinedButton.icon(
                                        key: const ValueKey<String>(
                                          'render-failure-settings',
                                        ),
                                        onPressed: state.busy
                                            ? null
                                            : controller.editSettings,
                                        icon: const Icon(
                                          Icons.settings_outlined,
                                        ),
                                        label: Text(
                                          strings.settings,
                                          textAlign: TextAlign.center,
                                        ),
                                      );
                                final actions = <Widget>[
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 48,
                                    ),
                                    child: primary,
                                  ),
                                  const SizedBox(height: 10),
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 48,
                                    ),
                                    child: secondary,
                                  ),
                                  if (showTertiary) ...<Widget>[
                                    const SizedBox(height: 10),
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        minHeight: 48,
                                      ),
                                      child: tertiary,
                                    ),
                                  ],
                                ];
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: actions,
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _FailurePage extends StatelessWidget {
  const _FailurePage({
    required this.strings,
    required this.failure,
    required this.onRetry,
    required this.onClose,
  });

  final ReportFlowStrings strings;
  final ReportFlowFailure? failure;
  final Future<void> Function() onRetry;
  final Future<void> Function() onClose;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: strings.close,
        onPressed: onClose,
        icon: const Icon(Icons.close),
      ),
    ),
    body: SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.error_outline, size: 44),
              const SizedBox(height: 12),
              Text(strings.failure(failure), textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: onRetry, child: Text(strings.retry)),
            ],
          ),
        ),
      ),
    ),
  );
}
