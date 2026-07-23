import 'dart:convert';
import 'package:crypto/crypto.dart';

class CryptoService {
  String computeResponse(String nonce, String token) {
    String combined = nonce + token;
    List<int> bytes = utf8.encode(combined);
    Digest digest = sha256.convert(bytes);
    return digest.toString();
  }
}