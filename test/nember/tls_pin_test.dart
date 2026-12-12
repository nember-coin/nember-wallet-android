// Copyright (c) 2026 Nember developers
// Key pinning for the official servers: the pin is read correctly from the
// real server certificates, and a connection is refused when the key does
// not match. The socket tests use a throwaway CA made with openssl in a
// temporary folder (no private key is kept in the repository).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stackwallet/nember/server_guard.dart';
import 'package:stackwallet/nember/tls_pin.dart';

const _fx = "test/nember/fixtures/tls";

Future<void> _run(String dir, List<String> args) async {
  final r = await Process.run("openssl", args, workingDirectory: dir);
  if (r.exitCode != 0) throw StateError("openssl ${args.first}: ${r.stderr}");
}

void main() {
  test("pins of the real server certificates", () {
    for (final h in kNemberServerPins.keys) {
      final der = File("$_fx/$h.der").readAsBytesSync();
      expect(nemberSpkiPin(der), kNemberServerPins[h]!.single, reason: h);
    }
  });

  test("broken certificate bytes are an error, not a match", () {
    final der = File("$_fx/electrum.nember.org.der").readAsBytesSync();
    expect(() => nemberSpkiPin(der.sublist(0, 200)), throwsFormatException);
    expect(
      () => nemberSpkiPin(Uint8List.fromList([1, 2, 3])),
      throwsFormatException,
    );
  });

  test("only official servers are pinned", () {
    expect(nemberPinsFor("electrum.nember.org"), isNotNull);
    expect(nemberPinsFor("Electrum2.Nember.org."), isNotNull);
    expect(nemberPinsFor("my-own-server.example"), isNull);
    expect(nemberPinsFor("nember.org"), isNull);
    expect(nemberPinsFor("electrum.nember.org", backup: ["spare"]), [
      ...kNemberServerPins["electrum.nember.org"]!,
      "spare",
    ]);
  });

  group("connections", () {
    late Directory dir;
    late SecureServerSocket server;
    late SecurityContext trust;
    late String goodPin;

    setUpAll(() async {
      dir = await Directory.systemTemp.createTemp("nember-tls-");
      final d = dir.path;
      await _run(d, [
        "req",
        "-x509",
        "-newkey",
        "ec",
        "-pkeyopt",
        "ec_paramgen_curve:prime256v1",
        "-nodes",
        "-keyout",
        "ca.key",
        "-out",
        "ca.pem",
        "-days",
        "2",
        "-subj",
        "/CN=test ca",
      ]);
      await _run(d, [
        "req",
        "-newkey",
        "ec",
        "-pkeyopt",
        "ec_paramgen_curve:prime256v1",
        "-nodes",
        "-keyout",
        "srv.key",
        "-out",
        "srv.csr",
        "-subj",
        "/CN=localhost",
      ]);
      File("$d/ext").writeAsStringSync("subjectAltName=DNS:localhost\n");
      await _run(d, [
        "x509",
        "-req",
        "-in",
        "srv.csr",
        "-CA",
        "ca.pem",
        "-CAkey",
        "ca.key",
        "-CAcreateserial",
        "-out",
        "srv.pem",
        "-days",
        "2",
        "-extfile",
        "ext",
      ]);
      await _run(d, [
        "x509",
        "-in",
        "srv.pem",
        "-outform",
        "der",
        "-out",
        "srv.der",
      ]);
      goodPin = nemberSpkiPin(File("$d/srv.der").readAsBytesSync());

      final ctx = SecurityContext()
        ..useCertificateChain("$d/srv.pem")
        ..usePrivateKey("$d/srv.key");
      server = await SecureServerSocket.bind("localhost", 0, ctx);
      server.listen((s) {
        s.listen((data) {
          // Answer every line with a small JSON reply, like ElectrumX.
          for (final _ in utf8.decode(data).split("\n").where((l) => l != "")) {
            s.write('{"jsonrpc":"2.0","result":"ok","id":1}\n');
          }
        }, onError: (_) {});
      }, onError: (_) {});
      trust = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates("$d/ca.pem");
    });

    tearDownAll(() async {
      await server.close();
      await dir.delete(recursive: true);
    });

    Future<dynamic> roundTrip(List<String> pins, {SecurityContext? ctx}) async {
      final ch = await nemberConnect(
        "localhost",
        port: server.port,
        useSSL: true,
        pins: {"localhost": pins},
        backup: const [],
        context: ctx ?? trust,
      );
      ch.sink.add({"jsonrpc": "2.0", "method": "x", "id": 1});
      final reply = await ch.stream.first.timeout(const Duration(seconds: 5));
      await ch.sink.close();
      return reply;
    }

    test("right key: connected", () async {
      expect((await roundTrip([goodPin]))["result"], "ok");
    });

    test("backup key alone is enough", () async {
      final ch = await nemberConnect(
        "localhost",
        port: server.port,
        useSSL: true,
        pins: {
          "localhost": ["AAAA"],
        },
        backup: [goodPin],
        context: trust,
      );
      await ch.sink.close();
    });

    test("wrong key: refused as server identity changed", () async {
      await expectLater(
        roundTrip(["xXOchC/Qzk5gjlB43LJncVERALJ1w7BV9KfG/3JehTk="]),
        throwsA(
          isA<NemberServerIdentityException>().having(
            (e) => e.reason,
            "reason",
            "server identity changed",
          ),
        ),
      );
    });

    test("pin failure lets the failover try the next server", () {
      expect(
        NemberServerIdentityException(),
        isA<NemberServerRejectedException>(),
      );
    });

    test(
      "certificate from an untrusted CA is refused even with the pin",
      () async {
        await expectLater(
          roundTrip([goodPin], ctx: SecurityContext(withTrustedRoots: false)),
          throwsA(isA<HandshakeException>()),
        );
      },
    );

    test("official server without TLS is refused", () async {
      await expectLater(
        nemberConnect("electrum.nember.org", port: 50001, useSSL: false),
        throwsA(isA<NemberServerRejectedException>()),
      );
    });
  });

  test("release has a backup pin that matches the offline spare key", () {
    final spki = File("test/nember/fixtures/tls/electrum-backup-spki.der")
        .readAsBytesSync();
    final pin = base64.encode(sha256.convert(spki).bytes);
    expect(kNemberBackupPins, contains(pin));
    for (final live in kNemberServerPins.values) {
      expect(live, isNot(contains(pin)));
    }
    expect(nemberPinsFor("electrum2.nember.org"), contains(pin));
  });
}
