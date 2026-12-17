import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/pointycastle.dart' as pc;
import 'package:ssl_controller/services/crypto_service.dart';

List<int> fromHex(String hex) => [
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];

void main() {
  test('encrypted first pairing is readable only with device private key',
      () async {
    final domain = pc.ECDomainParameters('secp256r1');
    final devicePublic = domain.G.getEncoded(false).sublist(1);
    final publicHex = devicePublic
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    const mac = '68:25:dd:31:fa:48';
    const deviceId = 'compilecheck1234567890';
    const challenge = '00112233445566778899aabbccddeeff';
    final secret = CryptoService.generatePairingSecret();
    final packet = await CryptoService.encryptPairingSecret(
      secret: secret,
      publicKeyHex: publicHex,
      challenge: challenge,
      mac: mac,
      deviceId: deviceId,
    );
    expect(packet.length, lessThan(514)); // Fits a 517-byte BLE MTU.
    expect(packet, isNot(contains(secret)));

    final fields = packet.split(':');
    expect(fields.length, 5);
    final phonePoint = domain.curve.decodePoint([4, ...fromHex(fields[1])])!;
    final agreement = pc.ECDHBasicAgreement()
      ..init(pc.ECPrivateKey(BigInt.one, domain));
    final shared = agreement.calculateAgreement(
      pc.ECPublicKey(phonePoint, domain),
    );
    final sharedBytes = fromHex(shared.toRadixString(16).padLeft(64, '0'));
    final context = utf8.encode('ASL-PAIR-V1|$mac|$deviceId');
    final digest = await Sha256().hash([
      ...sharedBytes,
      ...fromHex(challenge),
      ...context,
    ]);
    final cleartext = await AesGcm.with256bits().decrypt(
      SecretBox(
        fromHex(fields[3]),
        nonce: fromHex(fields[2]),
        mac: Mac(fromHex(fields[4])),
      ),
      secretKey: SecretKeyData(digest.bytes),
      aad: context,
    );
    expect(utf8.decode(cleartext), secret);

    final wrongKey = await Sha256().hash([42, ...digest.bytes]);
    await expectLater(
      AesGcm.with256bits().decrypt(
        SecretBox(
          fromHex(fields[3]),
          nonce: fromHex(fields[2]),
          mac: Mac(fromHex(fields[4])),
        ),
        secretKey: SecretKeyData(wrongKey.bytes),
        aad: context,
      ),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
  });
}
