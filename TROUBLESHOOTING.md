# Troubleshooting

## Approov initialization fails

This package owns its Android/iOS plugin registration and method channels. Make
sure your app depends on `approov_service_flutter_dio_http2` directly and has
run `flutter pub get` after adding it.

## Redirected requests are rejected

The adapter replays request bodies only when they were buffered. For 307/308
redirects with a streaming body, use
`ApproovBodySigningPolicy.bufferUpToLimit` with a large enough limit or avoid
redirecting streaming uploads.

## HTTP/2 is unavailable

The default policy is `protectedHttp1`, which retries through a pinned HTTP/1.1
path. Use `failIfHttp2Unavailable` if your API must fail instead.

## Pinning failures after certificate rotation

The adapter invalidates the host pinning cache and closes HTTP/2 connections on
pinning failure. The next request will ask the core to prepare pinning again.
