part of 'api.dart';

/// Pictures for what's on live TV, and what Home suggests of it.
extension PictureRoutes on Api {
  /// See [answerPictures].
  Future<Response> _pictures(Request r) async {
    final b = await _body(r, maxBytes: 64 * 1024);
    final vod = _titles();
    return _json(await answerPictures(
      b,
      pictures: services.pictures,
      programmes: (id) {
        final ch = catalog.byId[id];
        return ch == null ? const [] : catalog.cachedProgrammes(ch);
      },
      library: vod?.library,
      libraryLoading: vod?.loading ?? false,
      url: _images.token,
    ));
  }

  /// See [answerOnNow].
  Future<Response> _now() async {
    final vod = _titles();
    return _json(answerOnNow(await catalog.onNow(vod?.library),
        more: (vod?.loading ?? false) || catalog.guideLoading));
  }

  /// On-demand titles are a big download: not waited for here.
  VodCatalog? _titles() {
    final vod = services.vod;
    if (vod != null && vod.library == null) unawaited(vod.get());
    return vod;
  }
}
