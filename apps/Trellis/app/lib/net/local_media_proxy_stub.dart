/// Web stub for [LocalMediaProxy]: browsers handle transport directly and have
/// no loopback socket server.
library;

class LocalMediaProxy {
  LocalMediaProxy();

  Future<String> rewriteUrl(String url) async => url;

  Future<void> close() async {}
}
