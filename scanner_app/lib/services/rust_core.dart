/// Whether the native crate answered when the app started.
///
/// The masthead reads this for its build mark: the word goes quiet when the app
/// fell back to the reference Dart pipeline, so the label never claims
/// something the process is not doing. A plain flag, not a stream — the answer
/// cannot change while the process lives.
class RustCore {
  const RustCore._();

  static bool _loaded = false;

  /// True once `RustLib.init()` has succeeded.
  static bool get loaded => _loaded;

  static void markLoaded() => _loaded = true;
}
