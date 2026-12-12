// Copyright (c) 2026 Nember developers
// Distributed under the GPLv3 license, see LICENSE file for details.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_config.dart';
import '../services/event_bus/events/global/node_connection_status_changed_event.dart';

/// Remembers the last real connection state a wallet reported for its
/// server, so the node list can show it instead of assuming that the
/// selected node is connected.
class NemberNodeStatus extends ChangeNotifier {
  NemberNodeStatus._();

  static final instance = NemberNodeStatus._();

  NodeConnectionStatus? _last;

  /// Null until a wallet has reported a state.
  NodeConnectionStatus? get last => _last;

  void record(NodeConnectionStatus status) {
    if (_last == status) return;
    _last = status;
    notifyListeners();
  }

  @visibleForTesting
  void reset() => _last = null;
}

final nemberNodeStatusProvider = ChangeNotifierProvider<NemberNodeStatus>(
  (_) => NemberNodeStatus.instance,
);

/// Text for a node row in Nember builds, or null to keep the upstream text.
String? nemberNodeLabel(
  NodeConnectionStatus? status, {
  required bool isPrimary,
}) {
  if (!AppConfig.isNember) return null;
  if (!isPrimary) return 'Standby';
  switch (status) {
    case NodeConnectionStatus.connected:
      return "Connected";
    case NodeConnectionStatus.disconnected:
      return "Server unreachable";
    case null:
      return "Connecting…";
  }
}
