// Copyright (c) 2026 Nember developers
// Public key pinning for the official Nember Electrum servers.
//
// The normal certificate check (a trusted CA, the right host name) stays on.
// On top of it, a connection to an official server is used only if the
// server's public key (SPKI, the same key kept across certificate renewals
// with certbot --reuse-key) is one of the pins below. A wrong certificate
// that a CA issued by mistake, or a hijacked DNS name, then cannot pose as
// our server.
//
// Pins are base64(sha256(SubjectPublicKeyInfo DER)), the form used by HPKP
// and OkHttp. To check a server:
//   openssl s_client -connect HOST:50002 -servername HOST </dev/null |
//   openssl x509 -pubkey -noout | openssl pkey -pubin -outform der |
//   openssl dgst -sha256 -binary | base64

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:electrum_adapter/client/json_newline_transformer.dart';
import 'package:stream_channel/stream_channel.dart';

import 'server_guard.dart';

/// Keys the servers use now. Each server has its own key.
const Map<String, List<String>> kNemberServerPins = {
  "electrum.nember.org": ["xXOchC/Qzk5gjlB43LJncVERALJ1w7BV9KfG/3JehTk="],
  "electrum2.nember.org": ["JeneE37GOVc4NEIRmF/d/ukGQz8ATStEZ2EGbbAI6Ik="],
};

/// Spare keys made and kept offline, accepted for every official server so
/// that a lost or leaked server key can be replaced without breaking the
/// apps already installed. A release must have at least one.
const List<String> kNemberBackupPins = [
  // EC P-256 spare key made 2026-12-12, kept offline (encrypted) by the
  // maintainer. Public key: test/nember/fixtures/tls/electrum-backup-spki.der
  "8TEtJH0fGn1Bdd1L227qMKcnlASU958plflCXi3EkFA=",
];

/// The pins for [host], or null if the host is not an official server (a
/// server the user added: only the normal certificate check applies).
List<String>? nemberPinsFor(
  String host, {
  Map<String, List<String>> pins = kNemberServerPins,
  List<String> backup = kNemberBackupPins,
}) {
  var h = host.trim().toLowerCase();
  if (h.endsWith(".")) h = h.substring(0, h.length - 1);
  final own = pins[h];
  return own == null ? null : [...own, ...backup];
}

/// base64(sha256(SubjectPublicKeyInfo)) of a DER certificate.
/// Throws [FormatException] if the certificate cannot be read.
String nemberSpkiPin(Uint8List certDer) {
  final spki = _spkiOf(certDer);
  return base64.encode(sha256.convert(spki).bytes);
}

/// Thrown, as a [NemberServerRejectedException] so that the next server is
/// tried, when an official server shows a key that is not pinned.
class NemberServerIdentityException extends NemberServerRejectedException {
  NemberServerIdentityException() : super("server identity changed");
}

/// Opens a newline-delimited JSON channel to an Electrum server, like
/// electrum_adapter's connect() without a proxy, but with unverified
/// certificates always refused and the key pin checked for official servers.
Future<StreamChannel<dynamic>> nemberConnect(
  String host, {
  required int port,
  required bool useSSL,
  Duration timeout = const Duration(seconds: 5),
  Map<String, List<String>> pins = kNemberServerPins,
  List<String> backup = kNemberBackupPins,
  SecurityContext? context,
}) async {
  final pinned = nemberPinsFor(host, pins: pins, backup: backup);
  final Socket socket;
  if (useSSL) {
    final s = await SecureSocket.connect(
      host,
      port,
      timeout: timeout,
      context: context,
    );
    if (pinned != null && !_matches(s.peerCertificate, pinned)) {
      s.destroy();
      throw NemberServerIdentityException();
    }
    socket = s;
  } else {
    if (pinned != null) {
      // An official server is never used without TLS.
      throw NemberServerRejectedException("official server without TLS");
    }
    socket = await Socket.connect(host, port, timeout: timeout);
  }
  final channel = StreamChannel<List<int>>(
    nemberCapLines(socket.cast<List<int>>(), socket.destroy),
    socket,
  );
  return jsonNewlineDocument
      .bind(channel.transform(StreamChannelTransformer.fromCodec(utf8)))
      .transformStream(
        StreamTransformer<dynamic, dynamic>.fromHandlers(
          handleError: (e, s, sink) {
            // Same as json_rpc_2's ignoreFormatExceptions: a line that is
            // not JSON is dropped instead of closing the connection.
            if (e is! FormatException) sink.addError(e, s);
          },
        ),
      );
}

/// Longest reply line accepted from a server. The largest normal replies
/// (2016 headers, a large transaction) are far below this.
const int kNemberMaxLineBytes = 16 * 1024 * 1024;

/// Passes [input] through, but closes the connection with [close] when one
/// line (one JSON reply) grows past [maxBytes], so a server cannot use up
/// the phone's memory by never ending a line.
Stream<List<int>> nemberCapLines(
  Stream<List<int>> input,
  void Function() close, {
  int maxBytes = kNemberMaxLineBytes,
}) {
  int run = 0;
  bool closed = false;
  return input.transform(
    StreamTransformer<List<int>, List<int>>.fromHandlers(
      handleData: (data, sink) {
        if (closed) return;
        final first = data.indexOf(10);
        final last = data.lastIndexOf(10);
        bool tooLong;
        if (first < 0) {
          run += data.length;
          tooLong = run > maxBytes;
        } else {
          tooLong = run + first > maxBytes;
          for (
            int i = first + 1, start = first + 1;
            i <= last && !tooLong;
            i++
          ) {
            if (data[i] == 10) {
              tooLong = i - start > maxBytes;
              start = i + 1;
            }
          }
          run = data.length - last - 1;
          tooLong = tooLong || run > maxBytes;
        }
        if (tooLong) {
          closed = true;
          close();
          sink.addError(NemberServerRejectedException("server reply too long"));
          sink.close();
          return;
        }
        sink.add(data);
      },
    ),
  );
}

bool _matches(X509Certificate? cert, List<String> pins) {
  if (cert == null) return false;
  try {
    return pins.contains(nemberSpkiPin(cert.der));
  } on FormatException {
    return false;
  }
}

// --- minimal DER reader: Certificate -> tbsCertificate -> SPKI -------------

class _Der {
  _Der(this.tag, this.start, this.contentStart, this.end);
  final int tag;
  final int start; // first byte of the tag
  final int contentStart;
  final int end; // one past the last content byte
}

_Der _read(Uint8List b, int pos, int limit) {
  if (pos + 2 > limit) throw const FormatException("DER: truncated");
  final tag = b[pos];
  var i = pos + 1;
  var len = b[i++];
  if (len & 0x80 != 0) {
    final n = len & 0x7f;
    if (n == 0 || n > 4 || i + n > limit) {
      throw const FormatException("DER: bad length");
    }
    len = 0;
    for (var k = 0; k < n; k++) {
      len = (len << 8) | b[i++];
    }
  }
  if (i + len > limit) throw const FormatException("DER: truncated");
  return _Der(tag, pos, i, i + len);
}

Uint8List _spkiOf(Uint8List der) {
  final cert = _read(der, 0, der.length);
  if (cert.tag != 0x30) throw const FormatException("DER: not a certificate");
  final tbs = _read(der, cert.contentStart, cert.end);
  if (tbs.tag != 0x30) throw const FormatException("DER: no tbsCertificate");
  var pos = tbs.contentStart;
  var e = _read(der, pos, tbs.end);
  // Optional [0] version.
  if (e.tag == 0xa0) {
    pos = e.end;
    e = _read(der, pos, tbs.end);
  }
  // serialNumber, signature, issuer, validity, subject.
  for (var k = 0; k < 5; k++) {
    pos = e.end;
    e = _read(der, pos, tbs.end);
  }
  // subjectPublicKeyInfo: SEQUENCE { SEQUENCE algorithm, BIT STRING key }.
  if (e.tag != 0x30) throw const FormatException("DER: no public key");
  final alg = _read(der, e.contentStart, e.end);
  final key = _read(der, alg.end, e.end);
  if (alg.tag != 0x30 || key.tag != 0x03) {
    throw const FormatException("DER: bad public key");
  }
  return Uint8List.sublistView(der, e.start, e.end);
}
