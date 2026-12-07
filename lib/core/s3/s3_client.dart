import 'dart:typed_data';

import 'package:aws_common/aws_common.dart';
import 'package:aws_signature_v4/aws_signature_v4.dart';

import 's3_blob_store.dart';

/// [AWSHttpClient] 默认对 HTTPS 优先协商 HTTP/2；部分国内 S3 兼容网关在 H2 下对 SigV4 返回 401。
/// Cherry / Node 常见为 HTTP/1.1，故对 S3 同步统一走 HTTP/1.1。
final AWSHttpClient _s3AwsHttp1Only = AWSHttpClient()
  ..supportedProtocols = SupportedProtocols.http1;

/// 部分 S3 兼容网关**不校验** region 字面值（任意非空字符串均可），但 SigV4 的 `Credential` 在 region 为**空字符串**时
/// 会出现 `…/YYYYMMDD//s3/aws4_request`（连续斜杠），部分网关解析失败并返回 401。
/// 与常见 @aws-sdk / Cherry 在 UI 中填写任意占位 region 的行为一致：**留空时按 [s3SigningRegionWhenUnset] 参与签名**。
/// rclone 等工具若选「空 region」由其实现保证不生成非法 Credential；本应用走标准 SigV4 字符串，故不以空段写入。
const String s3SigningRegionWhenUnset = 'us-east-1';

String resolveS3SigningRegion(String trimmedUserRegion) =>
    trimmedUserRegion.isEmpty ? s3SigningRegionWhenUnset : trimmedUserRegion;

/// 与 Cherry（Electron + `@aws-sdk/client-s3`）发往 S3 的 **User-Agent** 形态接近。
/// SigV4 的 `SignedHeaders` 通常不含 `User-Agent`，故在**签名之后**覆盖不改变 `Authorization`。
/// 部分兼容网关会拒绝 `aws-sigv4-dart/...` 等标识，导致无正文 401。
const String s3CompatibleWireUserAgent =
    'aws-sdk-js/3.621.0 ua/2.0 api/s3#3.621.0 os/windows lang/js md/nodejs api/s3';

void _applyCompatibleS3UserAgent(AWSSignedRequest signed) {
  signed.headers[AWSHeaders.userAgent] = s3CompatibleWireUserAgent;
}

/// 规范化 Endpoint：去掉首尾空白与末尾 `/`。
String normalizeS3Endpoint(String raw) {
  var s = raw.trim();
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// 当前 Endpoint 主机名是否适合拼成 `{bucket}.{host}`（IP 地址等只能路径寻址）。
bool s3EndpointAllowsVirtualHostedStyle(String endpoint) {
  final host = Uri.tryParse(normalizeS3Endpoint(endpoint))?.host ?? '';
  if (host.isEmpty) return false;
  if (RegExp(r'^(?:\d{1,3}\.){3}\d{1,3}$').hasMatch(host)) return false;
  if (host.contains(':')) return false;
  return true;
}

/// 已知 `{bucket}.s3.*.cstcloud.cn` 等在本网络无法解析时，连接测试可跳过虚拟主机对比，减少噪音。
bool s3EndpointLikelyNoVirtualHostedDns(String endpoint) {
  final h = Uri.tryParse(normalizeS3Endpoint(endpoint))?.host.toLowerCase() ?? '';
  return h.endsWith('.cstcloud.cn');
}

/// 一次已签名的 GET 的完整结果（用于配置诊断；不含 Secret）。
class S3SignedGetResult {
  S3SignedGetResult._({
    required this.requestUri,
    required this.statusCode,
    this.reasonPhrase,
    required this.requestHeaders,
    required this.responseHeaders,
    required this.responseBody,
    this.throwable,
    this.stackTrace,
  });

  factory S3SignedGetResult.fromAws(
    Uri requestUri,
    AWSBaseHttpResponse resp,
    String bodyText, {
    required Map<String, String> requestHeaders,
  }) {
    final headers = <String, String>{};
    resp.headers.forEach((k, v) => headers[k] = v);
    return S3SignedGetResult._(
      requestUri: requestUri.toString(),
      statusCode: resp.statusCode,
      reasonPhrase: null,
      requestHeaders: Map<String, String>.from(requestHeaders),
      responseHeaders: headers,
      responseBody: bodyText,
    );
  }

  factory S3SignedGetResult.fromError(Uri? requestUri, Object error, StackTrace stack) {
    return S3SignedGetResult._(
      requestUri: requestUri?.toString() ?? '(未知)',
      statusCode: -1,
      requestHeaders: const {},
      responseHeaders: const {},
      responseBody: '',
      throwable: error,
      stackTrace: stack.toString(),
    );
  }

  final String requestUri;
  /// 发送前由 [AWSSignedRequest.headers] 快照（已含与 Cherry 对齐的 Wire User-Agent）。
  final Map<String, String> requestHeaders;
  /// HTTP 状态码；网络/ TLS 等异常时为 -1。
  final int statusCode;
  final String? reasonPhrase;
  final Map<String, String> responseHeaders;
  final String responseBody;
  final Object? throwable;
  final String? stackTrace;

  bool get hadTransportError => throwable != null;
}

class S3Client implements S3BlobStore {
  S3Client({
    required String endpoint,
    required String region,
    required String bucket,
    required String accessKeyId,
    required String secretAccessKey,
    this.usePathStyle = true,
  })  : endpoint = normalizeS3Endpoint(endpoint),
        region = resolveS3SigningRegion(region.trim()),
        bucket = bucket.trim(),
        accessKeyId = accessKeyId.trim(),
        secretAccessKey = secretAccessKey.trim(),
        _signer = AWSSigV4Signer(
          credentialsProvider: AWSCredentialsProvider(
            AWSCredentials(accessKeyId.trim(), secretAccessKey.trim()),
          ),
        );

  /// 路径风格：`https://endpoint/bucket/key`；为 false 且主机非 IP 时：`https://bucket.endpoint/key`。
  final bool usePathStyle;

  final String endpoint;
  final String region;
  final String bucket;
  final String accessKeyId;
  final String secretAccessKey;

  final AWSSigV4Signer _signer;

  AWSCredentialScope get _scope => AWSCredentialScope(
        region: region,
        service: AWSService.s3,
      );

  /// 只允许 https。
  ///
  /// 走 http 时：载荷虽已是密文，但 `Authorization` 头会暴露 AccessKeyId 与签名，
  /// 且中间人可以篡改云端清单（伪造/删除条目）。没有理由支持明文传输。
  void _ensureHttpsEndpoint() {
    if (endpoint.startsWith('https://')) return;
    if (endpoint.startsWith('http://')) {
      throw StateError('S3 Endpoint 必须使用 https://（当前为 http，会明文传输密钥标识与请求签名）');
    }
    throw StateError('S3 Endpoint 须以 https:// 开头');
  }

  /// S3 GET：与 AWS SDK 一致使用 UNSIGNED-PAYLOAD（[S3ServiceConfiguration.signPayload] = false）。
  static final _getServiceCfg = S3ServiceConfiguration(signPayload: false);

  /// HeadBucket：与 Cherry `HeadBucketCommand` / `checkConnection` 一致（HEAD 桶根，无对象键）。
  Uri _uriHeadBucket() {
    _ensureHttpsEndpoint();
    final forcePath = usePathStyle || !s3EndpointAllowsVirtualHostedStyle(endpoint);
    if (forcePath) {
      return Uri.parse('$endpoint/$bucket');
    }
    final baseUri = Uri.parse(endpoint);
    final vhHost = '$bucket.${baseUri.host}';
    final explicitPort = baseUri.hasPort &&
        !(baseUri.scheme == 'https' && baseUri.port == 443) &&
        !(baseUri.scheme == 'http' && baseUri.port == 80);
    final portPart = explicitPort ? ':${baseUri.port}' : '';
    return Uri.parse('${baseUri.scheme}://$vhHost$portPart/');
  }

  Uri _uriForKey(String key) {
    _ensureHttpsEndpoint();
    final normalizedKey = key.startsWith('/') ? key.substring(1) : key;
    final keySegments = normalizedKey.split('/').where((p) => p.isNotEmpty).toList();
    final objectPath = '/${keySegments.map(Uri.encodeComponent).join('/')}';

    final forcePath = usePathStyle || !s3EndpointAllowsVirtualHostedStyle(endpoint);
    if (forcePath) {
      final pathSegments = <String>[bucket, ...keySegments];
      final path = '/${pathSegments.map(Uri.encodeComponent).join('/')}';
      return Uri.parse('$endpoint$path');
    }

    final baseUri = Uri.parse(endpoint);
    final vhHost = '$bucket.${baseUri.host}';
    final explicitPort = baseUri.hasPort &&
        !(baseUri.scheme == 'https' && baseUri.port == 443) &&
        !(baseUri.scheme == 'http' && baseUri.port == 80);
    final portPart = explicitPort ? ':${baseUri.port}' : '';
    return Uri.parse('${baseUri.scheme}://$vhHost$portPart$objectPath');
  }

  /// ListObjectsV2：`GET ?list-type=2&prefix=...&max-keys=...`（路径或虚拟主机与 [_uriForKey] 规则一致）。
  Uri _uriListObjectsV2({required String prefix, int maxKeys = 5}) {
    _ensureHttpsEndpoint();
    final query = <String, String>{
      'list-type': '2',
      'prefix': prefix,
      'max-keys': maxKeys.toString(),
    };
    final forcePath = usePathStyle || !s3EndpointAllowsVirtualHostedStyle(endpoint);
    if (forcePath) {
      return Uri.parse('$endpoint/$bucket').replace(queryParameters: query);
    }
    final baseUri = Uri.parse(endpoint);
    final vhHost = '$bucket.${baseUri.host}';
    final explicitPort = baseUri.hasPort &&
        !(baseUri.scheme == 'https' && baseUri.port == 443) &&
        !(baseUri.scheme == 'http' && baseUri.port == 80);
    final portPart = explicitPort ? ':${baseUri.port}' : '';
    return Uri.parse('${baseUri.scheme}://$vhHost$portPart/').replace(queryParameters: query);
  }

  Future<AWSBaseHttpResponse> _send(AWSSignedRequest signed) async {
    _applyCompatibleS3UserAgent(signed);
    final op = signed.send(client: _s3AwsHttp1Only);
    return op.response;
  }

  Map<String, String> _snapshotRequestHeaders(AWSSignedRequest signed) {
    final out = <String, String>{};
    signed.headers.forEach((k, v) => out[k] = v);
    return out;
  }

  /// 对已签名的 GET 返回完整信息（不抛异常），供连接测试与排错。
  Future<S3SignedGetResult> signedGetDiagnostic(String key) async {
    Uri? uri;
    try {
      uri = _uriForKey(key);
      final req = AWSHttpRequest.get(uri);
      final signed = await _signer.sign(
        req,
        credentialScope: _scope,
        serviceConfiguration: _getServiceCfg,
      );
      _applyCompatibleS3UserAgent(signed);
      final snap = _snapshotRequestHeaders(signed);
      final resp = await _send(signed);
      final text = await resp.decodeBody();
      return S3SignedGetResult.fromAws(uri, resp, text, requestHeaders: snap);
    } catch (e, st) {
      return S3SignedGetResult.fromError(uri, e, st);
    }
  }

  /// ListObjectsV2（用于连接测试：不要求清单文件已存在）。
  Future<S3SignedGetResult> signedListObjectsV2Diagnostic({
    required String prefix,
    int maxKeys = 5,
  }) async {
    Uri? uri;
    try {
      uri = _uriListObjectsV2(prefix: prefix, maxKeys: maxKeys);
      final req = AWSHttpRequest.get(uri);
      final signed = await _signer.sign(
        req,
        credentialScope: _scope,
        serviceConfiguration: _getServiceCfg,
      );
      _applyCompatibleS3UserAgent(signed);
      final snap = _snapshotRequestHeaders(signed);
      final resp = await _send(signed);
      final text = await resp.decodeBody();
      return S3SignedGetResult.fromAws(uri, resp, text, requestHeaders: snap);
    } catch (e, st) {
      return S3SignedGetResult.fromError(uri, e, st);
    }
  }

  /// HEAD 桶根，与 Cherry `S3Storage.checkConnection`（`HeadBucketCommand`）一致。
  Future<S3SignedGetResult> signedHeadBucketDiagnostic() async {
    Uri? uri;
    try {
      uri = _uriHeadBucket();
      final req = AWSHttpRequest.head(uri);
      final signed = await _signer.sign(
        req,
        credentialScope: _scope,
        serviceConfiguration: _getServiceCfg,
      );
      _applyCompatibleS3UserAgent(signed);
      final snap = _snapshotRequestHeaders(signed);
      final resp = await _send(signed);
      final text = await resp.decodeBody();
      return S3SignedGetResult.fromAws(uri, resp, text, requestHeaders: snap);
    } catch (e, st) {
      return S3SignedGetResult.fromError(uri, e, st);
    }
  }

  @override
  Future<Uint8List?> getObject(String key) async {
    final uri = _uriForKey(key);
    final req = AWSHttpRequest.get(uri);
    final signed = await _signer.sign(
      req,
      credentialScope: _scope,
      serviceConfiguration: _getServiceCfg,
    );
    final resp = await _send(signed);
    if (resp.statusCode == 404) return null;
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final body = await resp.decodeBody();
      throw StateError('GET $key 失败: HTTP ${resp.statusCode} $body');
    }
    final bytes = await resp.bodyBytes;
    return Uint8List.fromList(bytes);
  }

  @override
  Future<void> putObject(String key, Uint8List bytes, {String contentType = 'application/octet-stream'}) async {
    final uri = _uriForKey(key);
    final req = AWSHttpRequest.put(
      uri,
      body: bytes,
      headers: {'Content-Type': contentType},
    );
    final signed = await _signer.sign(
      req,
      credentialScope: _scope,
      serviceConfiguration: S3ServiceConfiguration(),
    );
    final resp = await _send(signed);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final body = await resp.decodeBody();
      throw StateError('PUT $key 失败: HTTP ${resp.statusCode} $body');
    }
  }

  /// 条件写：仅当对象不存在时写入（`If-None-Match: *`），用于原子抢占同步租约。
  @override
  Future<bool> putObjectIfAbsent(
    String key,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
  }) async {
    final uri = _uriForKey(key);
    final req = AWSHttpRequest.put(
      uri,
      body: bytes,
      headers: {'Content-Type': contentType, 'If-None-Match': '*'},
    );
    final signed = await _signer.sign(
      req,
      credentialScope: _scope,
      serviceConfiguration: S3ServiceConfiguration(),
    );
    final resp = await _send(signed);
    if (resp.statusCode == 412) return false; // Precondition Failed：对象已存在
    if (resp.statusCode >= 200 && resp.statusCode < 300) return true;
    if (resp.statusCode == 501 || resp.statusCode == 400) {
      final body = await resp.decodeBody();
      throw S3ConditionalWriteUnsupported(
        '当前 S3 网关不支持条件写（HTTP ${resp.statusCode}）：$body',
      );
    }
    final body = await resp.decodeBody();
    throw StateError('PUT(If-None-Match) $key 失败: HTTP ${resp.statusCode} $body');
  }

  @override
  Future<void> deleteObject(String key) async {
    final uri = _uriForKey(key);
    final req = AWSHttpRequest.delete(uri);
    final signed = await _signer.sign(
      req,
      credentialScope: _scope,
      serviceConfiguration: _getServiceCfg,
    );
    final resp = await _send(signed);
    if (resp.statusCode != 204 && resp.statusCode != 200 && resp.statusCode != 404) {
      final body = await resp.decodeBody();
      throw StateError('DELETE $key 失败: HTTP ${resp.statusCode} $body');
    }
  }
}
