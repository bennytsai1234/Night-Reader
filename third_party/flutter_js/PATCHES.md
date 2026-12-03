# Night Reader controlled fork

This directory is a controlled fork of [`flutter_js` 0.8.7](https://pub.dev/packages/flutter_js/versions/0.8.7), originally published from [`abner/flutter_js`](https://github.com/abner/flutter_js).

- Upstream package version: `0.8.7`
- Local package version: `0.8.7+nightreader.11`
- Upstream package archive SHA-256: `046428059ac7bef71e305dc35fc24be933b684684a43e83eab7ebd0dc407ad85`
- License: MIT; the upstream [`LICENSE`](LICENSE) is retained unchanged.

## Patch `nightreader.1`

The Android build configuration is migrated for AGP 9 built-in Kotlin and its public DSL:

- Remove the plugin-local AGP 7.3.1 and Kotlin Gradle Plugin 1.7.20 buildscript classpaths.
- Stop applying `kotlin-android`; AGP 9 supplies built-in Kotlin support.
- Remove the explicit legacy Kotlin standard-library dependency supplied by KGP.
- Set `compileSdk` to 37 while retaining `minSdk` 21, namespace, instrumentation runner, and all four ABI filters.
- Register Kotlin sources through `AndroidSourceSet.kotlin` and JNI libraries through the public source-directory API.
- Preserve Java and Kotlin JVM 1.8 bytecode targets through `compileOptions` and `kotlin.compilerOptions`.
- Replace the deprecated `lintOptions` block with the `lint` DSL while retaining the `InvalidPackage` suppression.

The Android migration is build-configuration-only. The Dart API, Java/Kotlin plugin runtime, JavaScript assets, native libraries, and iOS/Linux/macOS/Windows runtime sources are intentionally unchanged from the vendored upstream content, except for the compatibility edit below.

The QuickJS UTF-8 helper also replaces the deprecated Dart FFI
`Pointer.elementAt` calls with the equivalent `Pointer + offset` operator for
Dart 3.13 compatibility. The byte offsets, NUL terminator, UTF-8 decoding, and
public API remain unchanged.

## Reason and tracking

The published 0.8.7 Android script applies the legacy Kotlin Android plugin and pins AGP/KGP versions that are incompatible with AGP 9 built-in Kotlin. No upstream issue or pull request has been submitted for this local patch. The wider Flutter plugin migration is tracked by [flutter/flutter#181383](https://github.com/flutter/flutter/issues/181383).

## Patch `nightreader.2`: Android only

- Removed the iOS, macOS, Linux and Windows implementations, the JavaScriptCore
  runtime, the legacy `QuickJsRuntime` and method-channel `FlutterJs` engines,
  and the QuickJS sync-server bridge. `getJavascriptRuntime()` always returns
  `QuickJsRuntime2`, which loads `libfastdev_quickjs_runtime.so` on Android.
- The Android plugin class is now an empty `FlutterPlugin` whose only job is to
  link the `fastdev-jsruntimes-quickjs` library; its unused `JSEngine`, method
  channel and template stub were removed, as was the unused `CMakeLists.txt`.
- The prebuilt desktop QuickJS bridge libraries moved to
  `test/fixtures/quickjs/` and are used only by the test suite.
- `pubspec.yaml` declares Android only and drops `sync_http`.
- Dart sources follow Night Reader's `flutter_lints` and `dart format` rules;
  the FFI bindings keep the QuickJS C API names.

## Maintenance

Night Reader maintains this package in-tree and no longer tracks upstream.

## Patch `nightreader.3`: JavaScriptCore on iOS

- Restored the upstream JavaScriptCore runtime (`lib/javascriptcore/`) from the
  `nightreader.1` tree. `getJavascriptRuntime()` returns
  `JavascriptCoreRuntime` on iOS and `QuickJsRuntime2` everywhere else.
- No iOS plugin is registered: the runtime opens the system
  `JavaScriptCore.framework` over Dart FFI, so the upstream method-channel
  Swift classes were not restored.
- `analysis_options.yaml` again disables `library_prefixes` for the
  JavaScriptCore bindings, which keep the C API names.
- `JavascriptRuntime.dartValueOf` returns an evaluation result as Dart values
  (string, number, bool, null, List, Map). QuickJS already stores them in
  `rawResult`; `JavascriptCoreRuntime` keeps the native `JSValueRef` there
  (promise handling needs it) and converts on request, objects via JSON.
- `JavascriptCoreRuntime` dispatches the native `sendMessage` callback to the
  runtime that owns the calling global context. Upstream kept one static
  callback that every new runtime overwrote, so with several runtimes in an
  isolate a message went to the last one created, even after it was disposed.
  `dispose()` now unregisters the runtime and its channels.

## Patch `nightreader.4`: fetch polyfill without `rootBundle`

- `extensions/fetch.dart` adds the top-level `fetchPolyfillSource`, exported
  from `flutter_js.dart`. When it is set, `enableFetch()` evaluates that text
  synchronously instead of loading `packages/flutter_js/assets/js/fetch.js`
  through `rootBundle`.
- Reason: Night Reader runs book-source rules in a background isolate, which
  has no `ServicesBinding` and therefore no `rootBundle`. The root isolate
  reads the asset once and hands the text over.

## Patch `nightreader.6`: throwing a value that is not an Error

- `QuickJsRuntime2.evaluate` wraps whatever the script threw in a `JSError`
  with no stack. Upstream assigned the thrown value straight to a `JSError`
  variable, so `throw "message"` (common in book-source rules) failed with
  Dart's "type 'String' is not a subtype of type 'JSError'" instead of
  returning an error result with that message.

## Patch `nightreader.5`: QuickJS dispose releases its channels

- `QuickJsRuntime2.dispose()` removes the runtime's entry from
  `channelFunctionsRegistered`, as `JavascriptCoreRuntime` already does.
  Upstream kept the `onMessage` handlers of every disposed runtime in that
  static map, and with them everything the handlers captured (Night Reader's
  extensions and the Jsoup node table of each rule engine).

## Patch `nightreader.7`: interrupting QuickJS from another isolate

- `JsInterruptFlag` (exported from `quickjs_runtime2.dart`) is an `Int32` in
  native memory that one isolate raises and another isolate's QuickJS reads.
  `QuickJsRuntime2.interruptFlag` installs it on every runtime created
  afterwards in that isolate through QuickJS's own `JS_SetInterruptHandler`,
  replacing the bridge's time-based handler (Night Reader never sets
  `timeout`). When the flag is raised, QuickJS throws an uncatchable error at
  its next check and returns to Dart, so even `while (true) {}` stops. Once
  raised, `evaluate` on that runtime fails at once instead of starting.
- The handler is a Dart callback that only reads the flag; it runs on the
  isolate that is evaluating, like the existing channel callback.
- `JsInterruptFlag.supported` is false on iOS (JavaScriptCore), when the
  library does not export `JS_SetInterruptHandler` (the Windows test bridge),
  and when the library cannot be loaded. The Android
  `fastdev-jsruntimes-quickjs` 0.3.6 library and the Linux test bridge export
  it.
- Reason: Night Reader stops a book-source worker with
  `Isolate.beforeNextEvent`, because `Isolate.immediate` during a QuickJS
  callback crashed the app natively (#358). A rule stuck in a loop never
  reached the next event, so its isolate never exited.

## Patch `nightreader.8`: XHR responses reach JavaScript as data

- The XHR bridge hands the response text and error back to JavaScript as
  JSON-encoded string literals. Upstream pasted the response into a template
  literal and evaluated it, so a response containing `` ` `` or `${...}` ran
  as code in the runtime that made the request, with every bridge installed
  on it (#686).
- The response text is the body as received: the upstream re-encoding of
  JSON bodies (`jsonEncode(json.decode(...))`), which only existed to fit the
  template literal, is gone.

## Patch `nightreader.9`: a QuickJS stack limit the host stack can hold

- `QuickJsRuntime2.defaultStackSize` is 512 KiB and the runtime uses it when
  no `stackSize` is given. Upstream used 1 MiB, the same size as the stack the
  Dart isolate and an Android pthread get; a deeply recursive rule hit the
  operating system's guard page before QuickJS reached its own limit, and a
  native stack overflow takes the whole app down instead of failing the rule.
  At 512 KiB QuickJS stops first and the rule gets
  `InternalError: stack overflow`, which its own `try`/`catch` can catch.
- `getJavascriptRuntime()` takes `stackSize` and `memoryLimit` and hands them
  to `QuickJsRuntime2`, so Night Reader sets these limits in one place
  (`lib/core/engine/js/js_engine.dart`). iOS keeps using JavaScriptCore's own
  limits.

## Patch `nightreader.10`: rule time and memory limits

- `jsSetMemoryLimit` binds QuickJS's own `JS_SetMemoryLimit`. Upstream looked
  up a bridge wrapper named `jsSetMemoryLimit` that neither the Android
  `fastdev-jsruntimes-quickjs` 0.3.6 library nor the Linux test bridge
  exports, so passing `memoryLimit` made every runtime fail to start. The
  binding is optional like `JS_SetInterruptHandler`: the Windows test bridge
  exports neither, and there the limit is not set
  (`JsInterruptFlag.memoryLimitSupported` is false).
- `JsDeadline` (exported from `quickjs_runtime2.dart`) sets a per-isolate
  deadline on a monotonic clock. The interrupt handler from `nightreader.7`
  now stops QuickJS when either the stop flag is raised or the deadline has
  passed, and it is installed on every runtime even without a flag. Once the
  deadline has passed, `evaluate` fails at once instead of starting.
- `QuickJsRuntime2.interruptible` (default true) decides whether runtimes
  created afterwards in that isolate get the interrupt handler. The handler is
  a Dart callback that QuickJS calls while it runs; killing the isolate with
  `Isolate.immediate` while QuickJS is inside it aborts the whole process
  ("Cannot invoke native callback while unwind error propagates", the same
  failure as #358). Isolates that are killed that way set it to false and
  keep the behaviour from before this patch.
- `JsRunWatch` (exported from `quickjs_runtime2.dart`) is two `Int64` cells
  in native memory: until when the JS running in one isolate should stop, and
  which piece of work it belongs to. The isolate running JS writes them;
  another isolate reads them even while the first is stuck inside a script and
  cannot send messages. Night Reader's main isolate uses it to replace a
  book-source worker whose JavaScriptCore script cannot be interrupted (iOS).
- `setTimeout` is gone. Its callbacks ran from a Dart `Timer` after the
  script that scheduled them had returned, outside any time limit, and could
  reach a runtime that had already been disposed. Legado's Rhino has no
  `setTimeout`, and Night Reader's rules never relied on it.

Reason: a book-source rule stuck in a loop or allocating without end held a
book-source worker, or the app's memory, indefinitely (#693). Night Reader sets
the limits in `lib/core/engine/js/js_engine.dart` and
`lib/core/engine/js/rule_js_budget.dart`.

## Patch `nightreader.11`: JavaScriptCore rule time limit

- `JSContextGroupSetExecutionTimeLimit` and
  `JSContextGroupClearExecutionTimeLimit` from the private
  `JSContextRefPrivate.h` are bound in `javascriptcore/binding/js_context_ref.dart`.
  Both are optional, like QuickJS's `JS_SetMemoryLimit`: when the system library
  does not export them, the limit is not set and the book-source worker watchdog
  remains the only protection.
- The terminate callback is always NULL, so JavaScriptCore stops the script
  unconditionally at the limit and never calls into Dart from its watchdog
  thread.
- `JscExecutionTimeLimit` (`javascriptcore/jsc_execution_time_limit.dart`) keeps
  the context group of every live `JavascriptCoreRuntime` in the isolate. Setting
  the deadline applies the remaining time to all of them, clearing it removes the
  limit, and `dispose` unregisters the group before releasing it. A zero
  remaining time becomes 1 ms: JavaScriptCore schedules the watchdog on a
  millisecond clock and a zero second limit is not guaranteed to fire.
- `JavascriptCoreRuntime.evaluate` checks for the NULL result before touching the
  value (passing NULL to `JSValueToStringCopy` crashes natively), clears the time
  limit, and recognises JavaScriptCore's uncatchable `TerminationError` symbol.
  That result is marked with `JsEvalResult.isTimeLimit`; rules that throw a
  normal error keep the limit armed. Night Reader turns the marked result into
  `RuleJsResourceLimitException(RuleJsLimit.time)` and rebuilds the runtime.
- The time limit follows `JsDeadline`: it is set when a rule starts or resumes
  after a wait, and cleared while the rule waits for the network or the user, so
  a wall-clock watchdog does not fire while no script is running.

Reason: on iPhone a rule with `while (true) {}` could not be interrupted
(ADR 0087); the worker watchdog replaced the whole book-source isolate and the
stuck isolate kept burning a CPU core until the app quit (#693).
