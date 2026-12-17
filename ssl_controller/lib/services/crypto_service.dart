import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as legacy_crypto;
import 'package:cryptography/cryptography.dart';
import 'package:pointycastle/pointycastle.dart' as pc;

class CryptoService {
  static final AesGcm _aesGcm = AesGcm.with256bits();

  static String generatePairingSecret() {
    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return 'ASL-DEV-${base64Url.encode(bytes).replaceAll('=', '')}';
  }

  static Future<String> encryptPairingSecret({
    required String secret,
    required String publicKeyHex,
    required String challenge,
    required String mac,
    required String deviceId,
  }) async {
    if (!RegExp(r'^[0-9a-fA-F]{128}$').hasMatch(publicKeyHex) ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(challenge) ||
        utf8.encode(secret).length != 40) {
      throw const FormatException('Invalid pairing inputs');
    }
    final domain = pc.ECDomainParameters('secp256r1');
    final publicBytes = _hexToBytes(publicKeyHex);
    final peerPoint = domain.curve.decodePoint([4, ...publicBytes]);
    if (peerPoint == null ||
        peerPoint.isInfinity ||
        !(peerPoint * domain.n)!.isInfinity) {
      throw const FormatException('Invalid device public key');
    }
    final random = Random.secure();
    BigInt privateScalar;
    do {
      privateScalar = BigInt.parse(
        _bytesToHex(List<int>.generate(32, (_) => random.nextInt(256))),
        radix: 16,
      );
    } while (privateScalar == BigInt.zero || privateScalar >= domain.n);
    final phonePoint = (domain.G * privateScalar)!;
    final agreement = pc.ECDHBasicAgreement()
      ..init(pc.ECPrivateKey(privateScalar, domain));
    final shared = agreement.calculateAgreement(
      pc.ECPublicKey(peerPoint, domain),
    );
    final sharedBytes = _hexToBytes(shared.toRadixString(16).padLeft(64, '0'));
    final context = utf8.encode('ASL-PAIR-V1|$mac|$deviceId');
    final digest = await Sha256().hash([
      ...sharedBytes,
      ..._hexToBytes(challenge),
      ...context,
    ]);
    final iv = List<int>.generate(12, (_) => random.nextInt(256));
    final box = await _aesGcm.encrypt(
      utf8.encode(secret),
      secretKey: SecretKeyData(digest.bytes),
      nonce: iv,
      aad: context,
    );
    return 'PAIR:${_bytesToHex(phonePoint.getEncoded(false).sublist(1))}:'
        '${_bytesToHex(iv)}:${_bytesToHex(box.cipherText)}:'
        '${_bytesToHex(box.mac.bytes)}';
  }

  static String pairingReceipt(String secret, String challenge) =>
      _hmacSha256(secret, 'ASL-PAIR-OK|$challenge');

  static String generateClientNonce() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return _bytesToHex(bytes);
  }

  static legacy_crypto.Digest _hmacSha256Digest(
    String secret,
    String message,
  ) {
    return legacy_crypto.Hmac(
      legacy_crypto.sha256,
      utf8.encode(secret),
    ).convert(utf8.encode(message));
  }

  static String _hmacSha256(String secret, String message) {
    return _hmacSha256Digest(secret, message).toString();
  }

  static String computeClientProof({
    required String secret,
    required String deviceId,
    required String mac,
    required String serverNonce,
    required String clientNonce,
  }) {
    final message = 'ASL-AUTH-V3|$deviceId|$mac|$serverNonce|$clientNonce';
    return _hmacSha256(secret, message);
  }

  static String computeServerProof({
    required String secret,
    required String deviceId,
    required String mac,
    required String serverNonce,
    required String clientNonce,
  }) {
    final message = 'ASL-SERVER-V3|$deviceId|$mac|$serverNonce|$clientNonce';
    return _hmacSha256(secret, message);
  }

  static Uint8List deriveSessionKey({
    required String secret,
    required String deviceId,
    required String mac,
    required String serverNonce,
    required String clientNonce,
  }) {
    final message = 'ASL-SESSION-V3|$deviceId|$mac|$serverNonce|$clientNonce';
    return Uint8List.fromList(_hmacSha256Digest(secret, message).bytes);
  }

  static Future<String> encryptCommand({
    required String plaintext,
    required Uint8List sessionKey,
    required String deviceId,
    required String mac,
    required int sequence,
  }) async {
    _validateSequence(sequence);
    final sequenceText = sequence.toString();
    final nonce = _makeNonce(1, sequence);
    final aad = utf8.encode('ASL-CMD-V3|$deviceId|$mac|$sequenceText');
    final secretBox = await _aesGcm.encrypt(
      utf8.encode(plaintext),
      secretKey: SecretKeyData(sessionKey),
      nonce: nonce,
      aad: aad,
    );
    return 'SEC:$sequenceText:'
        '${_bytesToHex(secretBox.cipherText)}:'
        '${_bytesToHex(secretBox.mac.bytes)}';
  }

  static Future<String> decryptResponse({
    required String envelope,
    required Uint8List sessionKey,
    required String deviceId,
    required String mac,
    required int expectedSequence,
  }) async {
    final parts = envelope.split(':');
    if (parts.length != 4 || parts[0] != 'SEC') {
      throw const FormatException('Malformed secure response');
    }

    final sequence = int.tryParse(parts[1]);
    if (sequence == null || sequence != expectedSequence) {
      throw const FormatException('Unexpected secure response sequence');
    }
    _validateSequence(sequence);

    final ciphertext = _hexToBytes(parts[2]);
    final tag = _hexToBytes(parts[3]);
    if (tag.length != 16) {
      throw const FormatException('Invalid secure response tag');
    }

    final sequenceText = sequence.toString();
    final nonce = _makeNonce(2, sequence);
    final aad = utf8.encode('ASL-RSP-V3|$deviceId|$mac|$sequenceText');
    final cleartext = await _aesGcm.decrypt(
      SecretBox(
        ciphertext,
        nonce: nonce,
        mac: Mac(tag),
      ),
      secretKey: SecretKeyData(sessionKey),
      aad: aad,
    );
    return utf8.decode(cleartext);
  }

  static Uint8List _makeNonce(int direction, int sequence) {
    _validateSequence(sequence);
    final nonce = Uint8List(12);
    nonce[0] = 0x41; // A
    nonce[1] = 0x53; // S
    nonce[2] = 0x4c; // L
    nonce[3] = direction;
    var remaining = sequence;
    for (var index = 11; index >= 4; index--) {
      nonce[index] = remaining & 0xff;
      remaining = remaining >> 8;
    }
    return nonce;
  }

  static void _validateSequence(int sequence) {
    if (sequence < 1) {
      throw const FormatException('Invalid secure message sequence');
    }
  }

  static String _bytesToHex(List<int> bytes) {
    return bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
  }

  static Uint8List _hexToBytes(String value) {
    if (value.length.isOdd || !RegExp(r'^[0-9A-Fa-f]*$').hasMatch(value)) {
      throw const FormatException('Invalid hexadecimal secure message');
    }
    return Uint8List.fromList([
      for (var index = 0; index < value.length; index += 2)
        int.parse(value.substring(index, index + 2), radix: 16),
    ]);
  }
}
