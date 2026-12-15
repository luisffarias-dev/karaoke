class RemoteServer {
  RemoteServer({
    required Object catalog,
    required Object status,
    required Object queue,
    required Object submit,
    required Object remove,
  });
  Future<String?> localUrl() async => null;
  Future<void> start() async {}
  Future<void> close() async {}
}
