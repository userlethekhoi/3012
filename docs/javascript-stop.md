# Stopping local JavaScript (5.11)

The editor's **Run** button becomes **Stop** while local JavaScript is executing. The Output toolbar also has **Stop JavaScript**. The app keeps the run busy until the execution queue confirms that the VM has unwound and been freed. You can then run another script, including after an infinite loop.

Local execution uses a pinned, vendored [QuickJS](https://bellard.org/quickjs/quickjs.html) interpreter with its interrupt handler, rather than returning early while an in-process JavaScriptCore evaluation continues. The application remains Swift/SwiftUI; the interpreter is C and does not require JIT entitlements, a jailbreak or a VPS. JavaScriptCore remains in the syntax checker, which compiles a function without invoking user code. This change applies to the local JS runner and on-device daemons. SSH/cloud execution keeps its existing backend and cancellation controls; the local Stop control does not claim to kill a remote Node process.

Each local script evaluation has a **10-second wall-clock execution limit**, including Promise jobs and module execution. Stop sets a thread-safe flag directly, without queuing behind the blocked script. The VM checks it during execution. Interrupt state stays set, so a `try/catch` loop cannot resume the same VM indefinitely. Dynamic `eval`, `Function`, Promise microtasks and regex execution use the same runtime interrupt path.

For persistent daemons, the initial script and each timer/fetch callback get a separate 10-second execution budget. Idle time waiting for a timer or HTTP response does not end a healthy daemon. Timer callbacks and JS Promise continuations execute on the VM queue, not the main UI thread. Stop cancels native timers/fetch tasks and closes the VM; callbacks belonging to an older handle are discarded. Restart waits for the old VM's close acknowledgment. Explicit Stop and timeout do not auto-restart; ordinary errors retain the existing bounded auto-restart policy. Stop All also cancels daemons waiting to auto-restart.

No user JavaScript cleanup hook is run during Stop: an overridden cleanup function could itself loop forever. Native operations already issued can finish before the VM acknowledges closure, and an HTTP request already received by a server cannot be withdrawn. Blocking filesystem/OS calls are not preemptively killed. “Stopped — VM released” is emitted after the JS execution has returned and its VM has been released. A hung operating system call can therefore delay that acknowledgment. iOS suspension/background scheduling still applies; this does not promise unlimited background execution.

## Bounds and compatibility

- At most four live local VMs across foreground runs and daemons; a slot is released only when its VM is freed.
- 32 MiB JS heap and 128 KiB JS stack per VM. This is not a total-process memory cap; native IO, Swift/UI and HTTP buffers are separate.
- Script and native bridge payload limits: 1 MiB; pending callback queue: 64; non-log native operations: 256 per evaluation; daemon timers: 256; concurrent fetches: 16.
- Native `Atomics.wait` blocking is disabled. BigInt is limited to 32,768 bits to bound arithmetic between interrupt checks. These limits can reject programs that previously ran in an unrestricted JavaScriptCore context.
- Captured JS output is bounded to 128 KiB/2,048 pending lines, with bounded individual lines and a truncation marker. Empty log lines count toward the limit. Daemon UI batches/history are capped separately (8,192 characters per batch, 400 records/256 KiB history). `.env` reads are capped at 64 KiB; scoped daemon filesystem reads/writes at 1 MiB. Append refuses an unreadable/oversized existing file rather than replacing it with a fragment.

CommonJS `.js`/`.cjs`, JSON modules, cache/cycles and installed pure-JS packages use the existing scoped resolver. Local JS is not Node.js: Node built-ins/native npm modules still require Node on an SSH VPS. The ordinary Run path does not add Node timers/fetch; use the persistent daemon APIs for those. Daemon `fs`, `process.env`, `process.deviceStatus`, timer/fetch and TelegramBot helpers retain their scoped bridges. Full browser APIs, Intl/Temporal extensions and arbitrary Node compatibility are not promised by this interpreter.

The vendored upstream commit and per-file hashes are recorded in `Vendor/QuickJS/provenance.json`; the small BigInt-bound patch is recorded there. The MIT notice is bundled as `QuickJS-LICENSE.txt`. No bytecode or native modules are downloaded at runtime.

## Validation

Linux and macOS CI execute the actual C/Swift runtime. Tests cover infinite loops, dynamic code, catch/retry loops, Promise chains, regex backtracking, console/error string coercion, explicit Stop, Swift Task cancellation, 12 Stop/re-run cycles, a persistent callback, heap/stack/BigInt/Atomics bounds, the four-VM limit and CommonJS/JSON/Unicode. Assertions check that the live-VM count is zero before Stop/timeout completion and that a subsequent script executes successfully. A separate process timeout fails CI if an interrupt regression hangs the tests.

The iOS build checks integration with the editor and daemon manager. Signed-iPhone UI responsiveness, long-running Telegram/network flows, energy/RAM profiling and background suspend/resume still need physical-device testing.
