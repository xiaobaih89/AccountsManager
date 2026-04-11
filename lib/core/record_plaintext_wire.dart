/// 本地库明文 JSON ↔ 云端 wire 明文 JSON（wire 不含 [imageVaultEncB64]，仅含 [imageMd5]）。
const String kImageMd5Key = 'imageMd5';
const String kImageVaultEncB64Key = 'imageVaultEncB64';

Map<String, Object?> stripVaultImageForWire(Map<String, Object?> plain) {
  final m = Map<String, Object?>.from(plain)..remove(kImageVaultEncB64Key);
  return m;
}

/// 将远端 wire 解密后的明文与本机已有明文合并：保留本机 [imageVaultEncB64] 当 [imageMd5] 未变。
Map<String, Object?> mergeWirePlainWithLocalImageCache({
  required Map<String, Object?> wirePlain,
  Map<String, Object?>? previousLocalPlain,
}) {
  final out = Map<String, Object?>.from(wirePlain);
  final rMd5 = out[kImageMd5Key]?.toString();
  final pMd5 = previousLocalPlain?[kImageMd5Key]?.toString();
  final pVault = previousLocalPlain?[kImageVaultEncB64Key]?.toString();
  if (rMd5 != null &&
      rMd5.isNotEmpty &&
      pMd5 == rMd5 &&
      pVault != null &&
      pVault.isNotEmpty) {
    out[kImageVaultEncB64Key] = pVault;
  }
  return out;
}
