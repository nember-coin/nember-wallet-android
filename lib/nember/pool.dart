// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// Lets the wallet ask the server several things at once instead of one
// after the other. ElectrumX answers requests on one connection in any
// order, so a few at a time is much faster on a slow phone network.

import 'dart:math' as math;

/// How many requests the Nember wallet keeps open at once. Small, so the
/// public servers' per-client limits are never reached.
const int kNemberParallelRequests = 6;

/// Runs [task] for every item in [items], at most [width] at a time, and
/// returns the results in the order of [items]. If a task fails, no new
/// tasks start, and the first error is thrown once the running ones end.
Future<List<R>> nemberInParallel<T, R>(
  Iterable<T> items,
  Future<R> Function(T item) task, {
  int width = kNemberParallelRequests,
}) async {
  final list = items.toList();
  final results = List<R?>.filled(list.length, null);
  int next = 0;
  Object? error;
  StackTrace? stack;

  Future<void> worker() async {
    while (error == null && next < list.length) {
      final i = next++;
      try {
        results[i] = await task(list[i]);
      } catch (e, s) {
        if (error == null) {
          error = e;
          stack = s;
        }
      }
    }
  }

  await Future.wait([
    for (int w = 0; w < math.min(math.max(width, 1), list.length); w++)
      worker(),
  ]);
  if (error != null) Error.throwWithStackTrace(error!, stack!);
  return [for (int i = 0; i < list.length; i++) results[i] as R];
}
