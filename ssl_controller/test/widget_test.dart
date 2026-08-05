import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ssl_controller/services/crypto_service.dart';

void main() {
  const inputs = (
    secret: 'ASL-DEV-testsecret1234',
    deviceId: 'ASL-ID-test1234',
    mac: 'AA:BB:CC:DD:EE:FF',
    serverNonce: '00112233445566778899aabbccddeeff',
    clientNonce: '00112233445566778899aabbccddeeff',
  );

  test('protocol-v3 proofs and session key use separate domains', () {
    final clientProof = CryptoService.computeClientProof(
      secret: inputs.secret,
      deviceId: inputs.deviceId,
      mac: inputs.mac,
      serverNonce: inputs.serverNonce,
      clientNonce: inputs.clientNonce,
    );
    final serverProof = CryptoService.computeServerProof(
      secret: inputs.secret,
      deviceId: inputs.deviceId,
      mac: inputs.mac,
      serverNonce: inputs.serverNonce,
      clientNonce: inputs.clientNonce,
    );
    final sessionKey = CryptoService.deriveSessionKey(
      secret: inputs.secret,
      deviceId: inputs.deviceId,
      mac: inputs.mac,
      serverNonce: inputs.serverNonce,
      clientNonce: inputs.clientNonce,
    );

    expect(
      clientProof,
      'd76d6a63b0968d44f00310084397a0df03c5dac06e1481b9b0edba3370183c0f',
    );
    expect(
      serverProof,
      'a7f0eccbdd8eb5b454822162d5d2acd4f0f09b559b212b187cb437792319b2df',
    );
    expect(
      _hex(sessionKey),
      '4de473353b23d3a83e7bbc52f75e3c5f596cda5b05fa10a3c40e3686669cd337',
    );
    expect(clientProof, isNot(serverProof));
  });

  test('secure command hides plaintext and changes with sequence', () async {
    final key = CryptoService.deriveSessionKey(
      secret: inputs.secret,
      deviceId: inputs.deviceId,
      mac: inputs.mac,
      serverNonce: inputs.serverNonce,
      clientNonce: inputs.clientNonce,
    );

    final first = await CryptoService.encryptCommand(
      plaintext: 'status',
      sessionKey: key,
      deviceId: inputs.deviceId,
      mac: inputs.mac,
      sequence: 1,
    );
    final second = await CryptoService.encryptCommand(
      plaintext: 'status',
      sessionKey: key,
      deviceId: inputs.deviceId,
      mac: inputs.mac,
      sequence: 2,
    );

    expect(first, startsWith('SEC:1:'));
    expect(first, isNot(contains('status')));
    expect(second, startsWith('SEC:2:'));
    expect(second, isNot(first));
  });
}

String _hex(Uint8List bytes) {
  return bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
}
