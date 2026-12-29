package com.ultimate.reportbuilder.reporting_bridge_flutter;

import androidx.core.content.FileProvider;

/**
 * Dedicated provider class to coexist with host applications' FileProvider declarations.
 * The bridge's existing URI authority and path configuration remain unchanged.
 */
public final class ReportingBridgeFileProvider extends FileProvider {
}
