// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.

import 'package:flutter_test/flutter_test.dart';
import 'package:stackwallet/app_config.dart';
import 'package:stackwallet/nember/node_status.dart';
import 'package:stackwallet/services/event_bus/events/global/node_connection_status_changed_event.dart';

void main() {
  test('records the last reported state and notifies once per change', () {
    final s = NemberNodeStatus.instance..reset();
    var calls = 0;
    void listener() => calls++;
    s.addListener(listener);
    s.record(NodeConnectionStatus.connected);
    s.record(NodeConnectionStatus.connected);
    s.record(NodeConnectionStatus.disconnected);
    s.removeListener(listener);
    expect(s.last, NodeConnectionStatus.disconnected);
    expect(calls, 2);
  });

  test('node row label follows the real state', () {
    if (!AppConfig.isNember) {
      expect(nemberNodeLabel(null, isPrimary: true), isNull);
      return;
    }
    expect(nemberNodeLabel(null, isPrimary: true), 'Connecting…');
    expect(
      nemberNodeLabel(NodeConnectionStatus.connected, isPrimary: true),
      'Connected',
    );
    expect(
      nemberNodeLabel(NodeConnectionStatus.disconnected, isPrimary: true),
      'Server unreachable',
    );
    expect(
      nemberNodeLabel(NodeConnectionStatus.connected, isPrimary: false),
      'Standby',
    );
  });
}
