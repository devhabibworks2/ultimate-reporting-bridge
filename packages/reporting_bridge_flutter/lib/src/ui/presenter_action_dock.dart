import 'package:flutter/material.dart';

import '../flow/report_flow_state.dart';

class PresenterActionDock extends StatelessWidget {
  const PresenterActionDock({
    super.key,
    required this.saveLabel,
    required this.shareLabel,
    required this.printLabel,
    required this.settingsLabel,
    required this.showSavePdf,
    required this.showSharePdf,
    required this.showPrint,
    required this.showSettings,
    this.settingsEnabled = true,
    required this.outputEnabled,
    required this.busyAction,
    required this.onSave,
    required this.onShare,
    required this.onPrint,
    required this.onSettings,
  });

  final String saveLabel;
  final String shareLabel;
  final String printLabel;
  final String settingsLabel;
  final bool showSavePdf;
  final bool showSharePdf;
  final bool showPrint;
  final bool showSettings;
  final bool settingsEnabled;
  final bool outputEnabled;
  final ReportExportAction? busyAction;
  final VoidCallback onSave;
  final VoidCallback onShare;
  final VoidCallback onPrint;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final items = <_DockItem>[];
    final outputReady = outputEnabled && busyAction == null;
    final printIsPrimary = showPrint;

    if (showSavePdf) {
      items.add(
        _DockItem(
          key: const ValueKey<String>('bridge-save-pdf'),
          label: saveLabel,
          icon: Icons.download_outlined,
          emphasis: printIsPrimary
              ? _DockEmphasis.tonal
              : _DockEmphasis.primary,
          busy: busyAction == ReportExportAction.save,
          onPressed: outputReady ? onSave : null,
          primary: !printIsPrimary,
        ),
      );
    }
    if (showSharePdf) {
      items.add(
        _DockItem(
          key: const ValueKey<String>('bridge-share-pdf'),
          label: shareLabel,
          icon: Icons.share_outlined,
          emphasis: _DockEmphasis.tonal,
          busy: busyAction == ReportExportAction.share,
          onPressed: outputReady ? onShare : null,
        ),
      );
    }
    if (showPrint) {
      items.add(
        _DockItem(
          key: const ValueKey<String>('bridge-print-pdf'),
          label: printLabel,
          icon: Icons.print_outlined,
          emphasis: _DockEmphasis.primary,
          busy: busyAction == ReportExportAction.print,
          onPressed: outputReady ? onPrint : null,
          primary: true,
        ),
      );
    }
    if (showSettings) {
      items.add(
        _DockItem(
          key: const ValueKey<String>('bridge-report-settings'),
          label: settingsLabel,
          icon: Icons.settings_outlined,
          emphasis: _DockEmphasis.secondary,
          busy: false,
          onPressed: settingsEnabled && busyAction == null ? onSettings : null,
        ),
      );
    }
    if (items.isEmpty) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface.withValues(alpha: 0.96),
      elevation: 16,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                constraints.maxWidth < 380 ||
                MediaQuery.textScalerOf(context).scale(1) > 1.3;
            if (compact) {
              return _CompactDockRow(items: items);
            }
            return Row(
              children: <Widget>[
                for (var index = 0; index < items.length; index++) ...<Widget>[
                  if (index != 0) const SizedBox(width: 8),
                  Expanded(child: items[index].build()),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _CompactDockRow extends StatelessWidget {
  const _CompactDockRow({required this.items});

  final List<_DockItem> items;

  @override
  Widget build(BuildContext context) {
    final primaryIndex = items.indexWhere((item) => item.primary);
    final resolvedPrimaryIndex = primaryIndex < 0 ? 0 : primaryIndex;
    final primary = items[resolvedPrimaryIndex];
    final secondary = <_DockItem>[
      for (var index = 0; index < items.length; index++)
        if (index != resolvedPrimaryIndex) items[index],
    ];

    return Row(
      children: <Widget>[
        Expanded(child: primary.build(compactPrimary: true)),
        for (final item in secondary) ...<Widget>[
          const SizedBox(width: 6),
          SizedBox(
            width: 48,
            height: 48,
            child: Tooltip(
              message: item.label,
              child: item.build(iconOnly: true),
            ),
          ),
        ],
      ],
    );
  }
}

class _DockItem {
  const _DockItem({
    required this.key,
    required this.label,
    required this.icon,
    required this.emphasis,
    required this.busy,
    required this.onPressed,
    this.primary = false,
  });

  final Key key;
  final String label;
  final IconData icon;
  final _DockEmphasis emphasis;
  final bool busy;
  final VoidCallback? onPressed;
  final bool primary;

  Widget build({bool compactPrimary = false, bool iconOnly = false}) =>
      _DockAction(
        key: key,
        label: label,
        icon: icon,
        emphasis: emphasis,
        busy: busy,
        onPressed: onPressed,
        compactPrimary: compactPrimary,
        iconOnly: iconOnly,
      );
}

enum _DockEmphasis { primary, tonal, secondary }

class _DockAction extends StatelessWidget {
  const _DockAction({
    super.key,
    required this.label,
    required this.icon,
    required this.emphasis,
    required this.busy,
    required this.onPressed,
    this.compactPrimary = false,
    this.iconOnly = false,
  });

  final String label;
  final IconData icon;
  final _DockEmphasis emphasis;
  final bool busy;
  final VoidCallback? onPressed;
  final bool compactPrimary;
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = switch (emphasis) {
      _DockEmphasis.primary => (
        background: scheme.primary,
        foreground: scheme.onPrimary,
        border: scheme.primary,
      ),
      _DockEmphasis.tonal => (
        background: scheme.primaryContainer,
        foreground: scheme.onPrimaryContainer,
        border: scheme.primary.withValues(alpha: 0.45),
      ),
      _DockEmphasis.secondary => (
        background: scheme.surfaceContainerLow,
        foreground: scheme.onSurface,
        border: scheme.outlineVariant,
      ),
    };
    final enabled = onPressed != null;
    final neutralDisabled = !enabled && !busy;
    final background = neutralDisabled
        ? scheme.surfaceContainerLow
        : colors.background;
    final foreground = neutralDisabled
        ? scheme.onSurfaceVariant.withValues(alpha: 0.55)
        : colors.foreground;
    final border = neutralDisabled
        ? scheme.outlineVariant.withValues(alpha: 0.38)
        : colors.border;

    final actionContent = switch ((compactPrimary, iconOnly)) {
      (true, false) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          _leadingIcon(foreground),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: enabled || busy
                    ? foreground
                    : scheme.onSurfaceVariant.withValues(alpha: 0.55),
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
      (false, true) => Center(child: _leadingIcon(foreground)),
      _ => Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          _leadingIcon(foreground),
          const SizedBox(height: 5),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: enabled || busy
                  ? foreground
                  : scheme.onSurfaceVariant.withValues(alpha: 0.55),
              fontWeight: FontWeight.w800,
              height: 1.15,
            ),
          ),
        ],
      ),
    };

    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: ExcludeSemantics(
        child: Material(
          color: background,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: border),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: iconOnly
                    ? 48
                    : compactPrimary
                    ? 52
                    : 68,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: compactPrimary ? 10 : 6,
                  vertical: compactPrimary ? 6 : 9,
                ),
                child: actionContent,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _leadingIcon(Color foreground) => busy
      ? SizedBox.square(
          dimension: iconOnly
              ? 20
              : compactPrimary
              ? 18
              : 20,
          child: CircularProgressIndicator(strokeWidth: 2, color: foreground),
        )
      : Icon(
          icon,
          size: iconOnly
              ? 21
              : compactPrimary
              ? 20
              : 24,
          color: foreground,
        );
}
