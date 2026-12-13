class RemoteServer {
  RemoteServer({
    required Object catalog,
    required Object status,
    required Object queue,
    required Object submit,
  });
  Future<void> start() async {}
  Future<void> close() async {}
}
