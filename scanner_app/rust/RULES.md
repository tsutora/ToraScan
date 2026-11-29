# Port rules

Behaviour the port must keep exactly. Learned from a correction, added here so
the next unit cannot make the same mistake.

1. **A mismatch is a bug in the port.** Never edit `rust/app-cases/*.jsonl`, and
   never widen the 1e-9 tolerance to make a case pass (ADR-002).
2. **Dart's `%` is Euclidean.** `-1 % 4 == 3`; Rust's `%` gives `-1`. Use
   `rem_euclid` wherever the original uses `%` on a possibly negative value.
3. **Dart's `\s` is not Unicode `\s`.** It is ECMAScript WhiteSpace +
   LineTerminator, which excludes U+0085 (NEL). `String.trim` uses a wider set
   that *includes* U+0085. Keep the two sets apart (`is_ecma_space`,
   `is_dart_whitespace`).
4. **`String.length` counts UTF-16 code units.** `substring(0, 80)` can split a
   surrogate pair; truncate with `utf16_truncate` and decode lossily (ADR-008).
5. **`num.clamp` asserts `lower <= upper`.** Return `Err` where the original
   would throw, and treat NaN bounds as unordered.
6. **`List.removeAt`/`insert` are index arithmetic on parallel lists.** Any
   reorder of `ScanDocument` must move `pagePaths`, `originalPaths`,
   `pagePresets` and `pageCrops` together.
7. **The codec stays Dart** (ADR-004): `decodeImage`, `bakeOrientation`,
   `copyResize`, `copyRotate`, `encodeJpg` are not port targets. Rust sees RGB8.
8. **`Platform.pathSeparator` is a parameter**, never a compile-time constant
   (ADR-005).
9. **Stored JSON is compared as text, not as a value.** Key order is part of the
   contract, so `serde_json` must keep `preserve_order` on and every map must be
   filled in the original's literal order (ADR-011).
10. **Dart owns the clock.** `touch()` takes the new timestamp as an argument;
    never read a Rust clock for a field that ends up in a file (ADR-011).
